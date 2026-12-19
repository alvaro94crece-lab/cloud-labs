# Solución: el bucket expuesto

Intenta responder antes a las preguntas del README. Todas las horas son UTC.

## Cronología

| Cuándo | Qué | De dónde sale |
|---|---|---|
| 2 dic, 16:05 | La oficina sube el contrato del cliente 0391, que tiene ACL pública | `REST.PUT.OBJECT` de `user/oficina` y la ACL actual |
| 2 dic 18:31 y 3 dic 08:12 | `192.0.2.140` descarga ese contrato sin credenciales | `aclRequired` = `Yes` |
| 7 dic, 04:51 | `192.0.2.200` intenta listar el bucket y leer `copias/backup.sql`. Recibe 403 | Prueba de que estaba cerrado |
| 8 dic, 08:58 | La oficina publica los dosieres. Los visitantes reciben 403 | Siete 403 sobre `dosieres/` hasta el día 9 |
| 9 dic, 10:42:17 | `soporte-web` cambia la política y abre el bucket entero | `REST.PUT.BUCKETPOLICY` |
| 11 dic, 02:13 a 02:15 | `198.51.100.23` lista, consulta los 15 ficheros sensibles y descarga 11 (uno a medias) | `GET.BUCKET`, `HEAD`, `GET` |
| 12 dic, 05:20 | Un buscador lista el bucket e indexa tres documentos | Agente `ExampleBot` |
| 13 dic, 04:47 | `192.0.2.200` vuelve y esta vez consigue el listado. No descarga nada | `GET.BUCKET` 200 |
| 15 dic, 17:20 | La clienta 0412 encuentra su nómina | Referer del buscador |

## 1. ¿Desde cuándo?

Hay dos exposiciones distintas. Doce documentos y las dos copias, desde el 9 de diciembre a las 10:42:17 (o desde que se subieron, los que llegaron después: los del cliente 0412 entraron ese mismo día a las 17:48 y los del 0417 el día 10). El contrato del 0391, desde que se puso su ACL, que como muy tarde fue el 2 de diciembre a las 18:31, cuando se usó por primera vez. Lo más probable es que fuera al subirlo, a las 16:05, pero el registro no dice qué ACL llevaba la subida. Si no distingues lo que sabes de lo que supones, alguien lo hará por ti en la reunión.

## 2. ¿Quién y por qué?

El usuario IAM `soporte-web`, desde `203.0.113.45`. Intentaba que se pudieran descargar los dosieres, que daban 403 desde el día anterior. Bastaba con añadir `dosieres/*` a la política; puso `/*` y de paso `s3:ListBucket`.

El registro identifica unas claves, no a una persona. Antes de señalar a nadie hay que confirmar quién las usaba y que esa IP es la suya. Y la causa de fondo no es esa persona: el error fue posible porque documentos privados y fotos públicas vivían en el mismo bucket, sin bloqueo y sin que nadie revisara el cambio.

## 3. ¿Quién ha accedido y a qué?

| IP | Qué es, con lo que se sabe | Qué se llevó |
|---|---|---|
| `192.0.2.140` | Probablemente el cliente 0391 con el enlace que le mandó la oficina. Hay que preguntarle | Su contrato, dos veces |
| `192.0.2.200` | Alguien que rastrea buckets | El listado, con los nombres de todos los ficheros |
| `198.51.100.23` | Descarga automatizada y selectiva. Es el acceso grave | Contrato del 0391, DNI y nómina de 0398, 0405, 0412 y 0417, copia de la base de datos del día 8 entera y la del día 1 al 63 % |
| `192.0.2.77` | Un buscador, según su agente | Nóminas de 0412 y 0405 y contrato de 0412 |
| `203.0.113.188` | La clienta 0412 | Su nómina |

En total, 11 objetos no públicos salieron enteros. No hay registro de que nadie sin credenciales descargara los contratos de 0398, 0405 y 0417, pero estuvieron accesibles, y eso también se cuenta.

Para confirmar que `192.0.2.77` es el buscador que dice ser habría que hacer una resolución inversa de su IP, que es como publican los buscadores la forma de verificar a sus robots.

## 4. ¿Se han llevado la base de datos?

Sí, la del 8 de diciembre. Tres peticiones 206 de 2097152 bytes suman 6291456, que es el tamaño exacto del fichero. El registro no guarda qué rango pidió cada una, así que en teoría podrían ser tres veces el mismo trozo; con tres tamaños idénticos que suman justo el total, hay que darla por perdida.

La del día 1 salió al 63 %. Un `.gz` cortado se puede descomprimir hasta donde llega, de modo que tampoco se puede tratar como "no se la llevaron".

## 5. ¿Por qué seguía público el contrato del 0391?

Porque S3 concede el acceso si lo permite la política o si lo permite la ACL del objeto. La política nueva dejó de permitirlo, la ACL no se había tocado. Solo una denegación explícita, `IgnorePublicAcls` o desactivar las ACL con `BucketOwnerEnforced` lo corta.

## 6. ¿Qué falta después de cerrar?

- Cambiar todo lo que hubiera dentro del volcado: contraseñas de usuarios de la web, claves de API, tokens. Aunque las contraseñas estén con hash, se fuerza el cambio.
- Pedir al buscador que retire los resultados y la copia en caché. Cerrar el bucket no los borra.
- Protección de datos. Hay DNI y nóminas descargados por un tercero desconocido. El artículo 33 del RGPD obliga a notificar a la autoridad de control, en España la AEPD, en un máximo de 72 horas desde que se tiene constancia, salvo que sea improbable que haya riesgo para las personas. El artículo 34 obliga a avisar a los afectados si el riesgo es alto. Quien decide es el responsable del tratamiento con su delegado de protección de datos o su asesoría; lo que aporta el técnico es la tabla del punto 3, y cuanto antes. Información en la [web de la AEPD](https://www.aepd.es/es/derechos-y-deberes/cumple-tus-deberes/medidas-de-cumplimiento/brechas-de-datos-personales).
- Buscar el mismo fallo en el resto de buckets (reto 2) y activar Block Public Access a nivel de cuenta. Con la web servida por CloudFront no haría falta ninguna excepción.
- Revisar los permisos de `soporte-web`: si su trabajo es subir contenido, no necesita `s3:PutBucketPolicy`.
- Guardar los registros más tiempo y activar los eventos de datos de CloudTrail para S3 en el bucket privado. Cuestan dinero, pero su entrega es más fiable que la de los registros de acceso.

## Pistas para los retos

Reto 2:

```bash
for b in $(aws s3api list-buckets --query 'Buckets[].Name' --output text); do
    python3 scripts/exposicion.py "$b" > /dev/null || echo "revisar: $b"
done
```

El bucket de la web saldrá siempre, porque sin `--permitido` todo lo público cuenta. Hace falta una lista de excepciones, y que esa lista sea corta y esté a la vista es parte de la solución.

Reto 4: con Origin Access Control la política deja de tener `"Principal": "*"`. Permite `s3:GetObject` al servicio `cloudfront.amazonaws.com`, con una condición `AWS:SourceArn` que apunta a tu distribución. Como ya no es una política pública, los cuatro bloqueos pueden estar activados.
