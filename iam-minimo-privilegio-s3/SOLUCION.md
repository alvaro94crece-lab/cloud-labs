# Solución: IAM con mínimo privilegio

## 1. ¿Qué puede hacer hoy alguien con las claves del NAS?

Lo que se ve en los pasos 5 y 7, y lo que se deduce de `s3:*` sobre `*`:

- Leer y descargar las facturas de los clientes. Es una fuga de datos personales, con lo que eso supone en el RGPD (notificación a la AEPD en 72 horas si hay riesgo para los afectados).
- Borrar las copias, o sobrescribirlas con basura, y después borrar el bucket entero. Justo lo que busca un ransomware: que no haya copia de la que recuperar.
- Cambiar la política del bucket para hacerlo público y descargarse todo sin claves, o dárselo a otra cuenta.
- Con `iam:List*` y `iam:Get*`, ver qué usuarios hay, qué políticas tienen y qué claves están activas. No da acceso a nada nuevo, pero le dice al atacante a por quién ir después (aquí, `admin`).

Lo que no puede hacer, porque no tiene permisos de IAM de escritura, es crearse un usuario nuevo o darse más permisos. Esa diferencia es la que hay entre "un incidente grave en S3" y "perder la cuenta".

## 2. ¿Por qué cada acción lleva un ARN distinto?

Cada acción de S3 actúa sobre un tipo de recurso. `ListBucket` (listar el contenido) es una operación sobre el bucket, cuyo ARN es `arn:aws:s3:::gestoria-copias-nas`. `PutObject`, `GetObject` y `DeleteObject` actúan sobre objetos, cuyo ARN es `arn:aws:s3:::gestoria-copias-nas/clave`.

Si los cruzas, AWS no da error al guardar la política: es JSON válido y la sintaxis es correcta. Simplemente no coincide nada, y el NAS recibe `AccessDenied` al trabajar. Es de los fallos más frecuentes al escribir políticas a mano, y por eso hay que probar siempre después de aplicar.

## 3. El NAS no puede descargar sus copias. ¿Cómo se restaura?

Es intencionado. El NAS es el equipo con más probabilidades de verse comprometido (está en la oficina, expuesto a la red local, con un firmware que se actualiza poco). Si puede leer las copias, un atacante dentro del NAS puede llevárselas. Restaurar es algo que pasa pocas veces y lo hace una persona, así que se hace con otra identidad: un usuario o un rol de administración con MFA, o un rol específico de restauración que solo tenga `s3:GetObject` y `s3:GetObjectVersion` sobre ese bucket.

Es la separación de funciones aplicada a las copias: quien escribe no lee, y quien lee no escribe.

## 4. ¿Puede todavía destruir las copias?

Sí, sobrescribiéndolas, como se ve en el paso 10. Subir y sobrescribir son la misma acción (`PutObject`), así que IAM no puede separar una cosa de la otra. Lo que falta está en el bucket:

- Versionado: la sobrescritura crea una versión nueva y la antigua se conserva. El NAS no tiene `s3:DeleteObjectVersion`, así que no puede borrarla.
- Object Lock (en modo compliance, mejor que governance): las versiones no se pueden borrar ni modificar durante un tiempo, ni siquiera con permisos de administrador. Es la protección de verdad contra quien consiga también las claves de admin. Hay que activarlo al crear el bucket.
- Una regla de ciclo de vida que elimine las versiones antiguas pasados X días, para que el versionado no haga crecer la factura sin límite.

Fuera de AWS, la regla 3-2-1 sigue valiendo: una copia en S3 no debería ser la única copia fuera de la oficina.

## 5. ¿Por qué molesta `iam:Get*` / `iam:List*` si es solo lectura?

Porque en seguridad cloud la información de IAM es el mapa del ataque. Con ella se ve quién es administrador, qué roles existen y quién puede asumirlos, qué claves están activas y qué políticas tienen fallos aprovechables. Las herramientas de pentesting de AWS empiezan justo por ahí.

Además, `iam:Get*` incluye más cosas de las que parece. Un comodín parcial es una lista de acciones que crece cada vez que AWS añade una nueva con ese prefijo, sin que tú cambies nada. El NAS no necesita ninguna de ellas. Si alguien necesitaba diagnosticar permisos, eso se hace con su usuario y no con el del aparato, y el permiso se quita al terminar.

## Respuestas a los retos que se pueden comprobar

Reto 1, condición sobre el prefijo:

```json
{
  "Sid": "ListarCopiasDelNAS",
  "Effect": "Allow",
  "Action": "s3:ListBucket",
  "Resource": "arn:aws:s3:::gestoria-copias-nas",
  "Condition": {
    "StringLike": { "s3:prefix": ["nas01/*", "nas01/"] }
  }
}
```

Con esta condición, `aws s3 ls s3://gestoria-copias-nas/` (sin prefijo) da `AccessDenied` y `aws s3 ls s3://gestoria-copias-nas/nas01/` funciona.

Reto 3, ciclo de vida (fichero `ciclo-vida.json`):

```json
{
  "Rules": [
    {
      "ID": "versiones-antiguas-30-dias",
      "Status": "Enabled",
      "Filter": { "Prefix": "nas01/" },
      "NoncurrentVersionExpiration": { "NoncurrentDays": 30 },
      "Transitions": [ { "Days": 90, "StorageClass": "GLACIER_IR" } ]
    }
  ]
}
```

```bash
aws s3api put-bucket-lifecycle-configuration --bucket gestoria-copias-nas \
    --lifecycle-configuration file://ciclo-vida.json
```

Qué se ha comprobado y qué no: moto acepta la regla de ciclo de vida sin errores, pero no la ejecuta (no pasan días en el emulador). La condición sobre `s3:prefix` moto la ignora: con ella aplicada, el `ls` sin prefijo sigue funcionando en el emulador. Ninguna de las dos se ha probado contra una cuenta real al preparar el lab, así que el comportamiento descrito arriba es el documentado por AWS y hay que verificarlo allí.
