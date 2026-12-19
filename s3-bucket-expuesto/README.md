# El bucket de las fotos que también servía nóminas: investigar un S3 expuesto

Una inmobiliaria guarda en el mismo bucket las fotos de su web y los documentos de sus clientes, y una clienta encuentra su nómina en un buscador. Hay que averiguar desde cuándo está abierto, quién ha entrado y qué se ha llevado, cerrarlo sin tumbar la web y dejarlo bien montado. Se hace con un emulador y con registros de acceso ya preparados, sin cuenta de AWS.

Cerrar un bucket son dos comandos. Lo que suele quedarse sin hacer es la otra mitad: contestar con datos a "¿y alguien lo ha visto?". Casi todo el lab va de eso.

Nivel: intermedio. Conviene saber leer una política IAM; si no es el caso, haz antes [iam-minimo-privilegio-s3](../iam-minimo-privilegio-s3/README.md).

## El escenario

Inmobiliaria Ejemplo (ficticia) tiene un bucket desde hace años, `inmobiliaria-ejemplo-web`, con cuatro carpetas:

| Carpeta | Contenido | ¿Debe ser pública? |
|---|---|---|
| `fotos/` | Fotos de los pisos, las carga la web | Sí |
| `dosieres/` | PDF de cada piso para descargar, novedad de diciembre | Sí |
| `documentos/` | DNI, nóminas y contratos de arras de clientes | No |
| `copias/` | Volcado semanal de la base de datos de la web | No |

El 15 de diciembre de 2026 por la tarde llama la clienta 0412: ha buscado su nombre y le ha salido su nómina. El bucket tiene activados los registros de acceso (server access logging), así que hay con qué trabajar. Preguntas a responder (en [SOLUCION.md](SOLUCION.md), después de intentarlo):

1. ¿Desde cuándo están expuestos los documentos? ¿Todos desde el mismo momento?
2. ¿Quién hizo el cambio y qué intentaba arreglar?
3. ¿Qué direcciones han accedido a documentos sin credenciales y qué se ha llevado cada una?
4. ¿Se han llevado la base de datos?
5. Con la política corregida sigue habiendo un documento público. ¿Por qué?
6. ¿Qué hay que hacer además de cerrar el bucket?

## Requisitos

- Linux o WSL con Bash, Python 3.9 o superior, `curl` y `jq`.
- moto (emulador), aws-cli y boto3 (moto ya lo instala):

```bash
python3 -m venv ~/venv-lab && source ~/venv-lab/bin/activate
pip install 'moto[server]' awscli
```

¿Cuenta real? No hace falta. Pero hay dos cosas que moto 5.2.7 no hace como AWS y es mejor saberlas antes: deja listar cualquier bucket sin credenciales, diga lo que diga la política, y guarda la configuración de Block Public Access sin aplicarla. La lectura anónima de objetos sí la decide con la política y las ACL. Por eso el lab comprueba con `curl` lo que el emulador hace bien y usa un script, `exposicion.py`, que aplica las reglas documentadas por AWS al resto.

## Qué hay en la carpeta

| Fichero | Para qué |
|---|---|
| `scripts/arrancar_emulador.sh` | Arranca moto en el puerto 5002 y crea el bucket con sus fallos. |
| `scripts/entorno.sh` | Variables para aws-cli y los nombres de los buckets (`$WEB`, `$PRIVADO`, `$URL_WEB`). |
| `scripts/exposicion.py` | Dice qué objetos son públicos y por qué vía: política o ACL. |
| `scripts/analizar_accesos.py` | Resume los registros: cambios, accesos anónimos y descargas. |
| `scripts/parar_emulador.sh` | Para moto y borra `/tmp/lab-s3`. |
| `registros/` | Registros de acceso del bucket del 1 al 15 de diciembre de 2026, en UTC. Son generados para el lab. |
| `politicas/` | La política actual, la corregida y el ciclo de vida. |
| `datos/inventario.csv` | Nombre y tamaño de cada objeto. Lo usa el script de arranque. |
| `plantilla/buckets.yaml` | El bucket privado y el de registros en CloudFormation. |

## Pasos

Todo se lanza desde la carpeta del lab y en la misma terminal.

### 1. Arrancar y cargar el entorno

```bash
./scripts/arrancar_emulador.sh
source scripts/entorno.sh
aws s3 ls "s3://$WEB/"
```

```
emulador listo en http://127.0.0.1:5002 (cuenta 111122223333, region eu-south-2)
bucket inmobiliaria-ejemplo-web con 45 objetos
carga el entorno con: source scripts/entorno.sh
                           PRE copias/
                           PRE documentos/
                           PRE dosieres/
                           PRE fotos/
```

`PRE` significa prefijo. En S3 no existen las carpetas: la clave del objeto es el texto completo, `documentos/2026/cliente-0412/nomina.pdf`, y la barra es un carácter más que las herramientas usan para agrupar. Tiene una consecuencia práctica: no hay "permisos de carpeta", los permisos se escriben sobre patrones de texto.

### 2. Confirmar el aviso desde fuera

Antes de mirar configuración, hay que reproducir lo que cuenta la clienta. Con `curl`, que no manda credenciales:

```bash
curl -s "$URL_WEB/documentos/2026/cliente-0412/nomina.pdf" | head -1
curl -s -o /dev/null -w '%{http_code}\n' "$URL_WEB/copias/bd-web-2026-12-08.sql.gz"
curl -s "$URL_WEB?list-type=2" | grep -o '<Key>documentos[^<]*' | head -4
```

```
FICTICIO - documentos/2026/cliente-0412/nomina.pdf
200
<Key>documentos/2026/cliente-0391/contrato-arras.pdf
<Key>documentos/2026/cliente-0398/contrato-arras.pdf
<Key>documentos/2026/cliente-0398/dni.pdf
<Key>documentos/2026/cliente-0398/nomina.pdf
```

Es cierto, y peor de lo que decía: también está la copia de la base de datos. En la segunda línea `-o /dev/null` tira el contenido y `-w '%{http_code}'` deja solo el código HTTP, que es lo único que interesa. No te descargues los ficheros para comprobar que se pueden descargar, porque cada copia que hagas es una más que controlar.

La tercera orden pide el listado del bucket. Poder listar cambia mucho la gravedad: sin listado, quien ataca tiene que acertar nombres; con él, tiene el índice. (En el emulador este listado sale siempre. El paso 3 confirma que aquí la política también lo permite.)

### 3. Por qué está abierto

```bash
aws s3api get-bucket-policy --bucket "$WEB" --query Policy --output text | jq .
aws s3api get-public-access-block --bucket "$WEB"
python3 scripts/exposicion.py "$WEB"
```

```
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Sid": "WebPublica",
      "Effect": "Allow",
      "Principal": "*",
      "Action": [
        "s3:GetObject",
        "s3:ListBucket"
      ],
      "Resource": [
        "arn:aws:s3:::inmobiliaria-ejemplo-web",
        "arn:aws:s3:::inmobiliaria-ejemplo-web/*"
      ]
    }
  ]
}

An error occurred (NoSuchPublicAccessBlockConfiguration) when calling the GetPublicAccessBlock operation: The public access block configuration was not found
bucket               inmobiliaria-ejemplo-web
Block Public Access  nada activado
ACL de objetos       activas (ObjectWriter)
listar sin claves    SI

prefijo        objetos  publicos  via
copias/              2         2  politica (2)
documentos/         13        13  politica (12), politica+ACL (1)
dosieres/            6         6  politica (6)
fotos/              24        24  politica (24)
```

`Principal: "*"` es cualquiera, con cuenta de AWS o sin ella. Combinado con `Resource: .../*` alcanza a todos los objetos, los de hoy y los que se suban mañana. `get-bucket-policy` devuelve la política como texto dentro de un JSON; `--query Policy --output text | jq .` la deja legible.

El error de la segunda orden no es un fallo: es la forma que tiene S3 de decir que Block Public Access no está configurado. Esa protección es un interruptor que anula políticas y ACL públicas aunque estén puestas. Los buckets creados desde abril de 2023 nacen con ella activada y con las ACL desactivadas; este es más antiguo.

Quédate con el `politica+ACL (1)`. Un objeto de `documentos/` es público por dos motivos distintos, y eso volverá en el paso 8.

### 4. Aprender a leer un registro

```bash
ls registros | wc -l
cat registros/* | wc -l
grep -h 203.0.113.188 registros/* | grep documentos
```

```
28
621
79a59df900b949e55d96a1e698fbacedfd6e09d98eacf8f8d5218e7cd47ef2be inmobiliaria-ejemplo-web [15/Dec/2026:17:20:36 +0000] 203.0.113.188 - 9B7BC16E03BC4022 REST.GET.OBJECT documentos/2026/cliente-0412/nomina.pdf "GET /documentos/2026/cliente-0412/nomina.pdf HTTP/1.1" 200 - 60518 60518 14 10 "https://search.example.net/" "Mozilla/5.0 (Linux; Android 10; K) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/143.0.0.0 Mobile Safari/537.36" - 6dRj5eXfjJe70xCuTFuaPWnYd/dTWQMl4pxfMvfUd+hRimEkWGMwo7qqBuEJZ9Wj9U4lzZf/+o+= - TLS_AES_128_GCM_SHA256 - inmobiliaria-ejemplo-web.s3.eu-south-2.amazonaws.com TLSv1.3 - - -
```

Esa es la visita de la clienta. Los campos van separados por espacios y con `awk` se sacan por posición. Los que se usan aquí:

| Campo en awk | Qué es | En esta línea |
|---|---|---|
| `$3` | Fecha, siempre en UTC | 15 de diciembre, 17:20:36 (18:20 en la península) |
| `$5` | IP de origen | 203.0.113.188 |
| `$6` | Quién pide. Un guion es "sin credenciales" | `-` |
| `$8` | Operación | `REST.GET.OBJECT` |
| `$9` | Clave del objeto | la nómina |
| `$13` | Código HTTP | 200 |
| `$15` y `$16` | Bytes enviados y tamaño del objeto | 60518 de 60518 |
| penúltimo | `aclRequired`: `Yes` si el acceso se concedió por una ACL | `-` |

El referer (`https://search.example.net/`) confirma lo que contó: llegó desde un buscador. Y que los bytes enviados coincidan con el tamaño quiere decir que el fichero salió entero.

Para hacerse una idea del conjunto:

```bash
cat registros/* | awk '{print $8, $13}' | sort | uniq -c | sort -rn
```

```
    493 REST.GET.OBJECT 200
     74 REST.GET.OBJECT 304
     21 REST.PUT.OBJECT 200
     15 REST.HEAD.OBJECT 200
      8 REST.GET.OBJECT 403
      3 REST.GET.OBJECT 206
      3 REST.GET.BUCKET 200
      1 REST.PUT.BUCKETPOLICY 204
      1 REST.GET.OBJECT 404
      1 REST.GET.BUCKETPOLICY 200
      1 REST.GET.BUCKET 403
```

Yo empiezo siempre por el final de una lista así. Los 493 son gente viendo pisos; lo raro, que es lo que se busca, está en las líneas de una, dos o tres apariciones. Aquí ya se ven un cambio de política y tres listados del bucket que salieron bien.

### 5. Cuándo se abrió, y por qué

```bash
python3 scripts/analizar_accesos.py cambios
cat registros/* | awk '$13==403 {print substr($3,2), $5, $9, $8}' | sort
```

```
2026-12-09 10:42:17  REST.PUT.BUCKETPOLICY  204  arn:aws:iam::111122223333:user/soporte-web  203.0.113.45
07/Dec/2026:04:51:20 192.0.2.200 - REST.GET.BUCKET
07/Dec/2026:04:51:22 192.0.2.200 copias/backup.sql REST.GET.OBJECT
08/Dec/2026:11:20:31 203.0.113.141 dosieres/REF-1002.pdf REST.GET.OBJECT
08/Dec/2026:18:03:12 192.0.2.136 dosieres/REF-1005.pdf REST.GET.OBJECT
08/Dec/2026:19:35:40 203.0.113.119 dosieres/REF-1001.pdf REST.GET.OBJECT
08/Dec/2026:19:45:23 192.0.2.109 dosieres/REF-1005.pdf REST.GET.OBJECT
08/Dec/2026:21:14:11 192.0.2.136 dosieres/REF-1004.pdf REST.GET.OBJECT
08/Dec/2026:23:15:52 198.51.100.152 dosieres/REF-1004.pdf REST.GET.OBJECT
09/Dec/2026:09:14:50 198.51.100.177 dosieres/REF-1002.pdf REST.GET.OBJECT
```

La política se cambió una sola vez, el 9 de diciembre a las 10:42:17 UTC, con el usuario `soporte-web`. Los 403 cuentan el motivo. El día 8 se publicaron los dosieres y los visitantes empezaron a recibir "acceso denegado", porque la política de entonces no incluía esa carpeta. Alguien lo arregló a la mañana siguiente abriendo el bucket entero. Desde ese momento no hay ni un 403 más, que visto así parece buena noticia.

Las dos primeras líneas valen mucho. El 7 de diciembre alguien intentó listar el bucket y recibió un 403: es una prueba de que entonces estaba cerrado, independiente de lo que recuerde nadie. Los registros dicen que hubo un cambio pero no guardan el texto de la política. Para ver la antigua habría que ir a CloudTrail, que sí guarda los parámetros de `PutBucketPolicy`.

### 6. Quién ha entrado sin credenciales

```bash
python3 scripts/analizar_accesos.py anonimos
```

```
ip             primera (UTC)     ultima (UTC)      listados  lecturas  403  agente
192.0.2.140    2026-12-02 18:31  2026-12-03 08:12         0         2    0  Mozilla/5.0 (iPhone; CPU iPhone OS 18_6 
192.0.2.200    2026-12-07 04:51  2026-12-13 04:47         1         0    2  curl/8.14.1
198.51.100.23  2026-12-11 02:13  2026-12-11 02:15         1        13    0  python-requests/2.32.5
192.0.2.77     2026-12-12 05:20  2026-12-12 05:21         1         3    0  Mozilla/5.0 (compatible; ExampleBot/2.1;
203.0.113.188  2026-12-15 17:20  2026-12-15 17:20         0         1    0  Mozilla/5.0 (Linux; Android 10; K) Apple
```

El script se queda con las peticiones sin solicitante (`$6` igual a `-`) sobre el bucket o sobre claves que no sean `fotos/` ni `dosieres/`. De 621 líneas pasamos a cinco direcciones, y no son iguales. La última es la clienta. `192.0.2.77` se presenta como un buscador, y explica cómo llegó la nómina a los resultados. `192.0.2.200` es el del día 7, que volvió el 13 y esta vez sí pudo listar. `198.51.100.23` hizo un listado y trece lecturas en poco más de dos minutos, de madrugada y con un script.

El agente lo escribe el cliente y puede mentir, así que sirve como pista y no como prueba.

Y hay una fila que no encaja. `192.0.2.140` leyó un documento el 2 de diciembre, una semana antes de que se abriera el bucket. Apúntalo para el paso 8.

### 7. Qué se han llevado

```bash
python3 scripts/analizar_accesos.py descargas
cat registros/* | awk '$5=="198.51.100.23" {print substr($3,14), $8, $9, $13, $15, $16}' | sort -s -k1,1 | sed -n '1,3p;17,21p'
```

```

192.0.2.140
  12-02 18:31:09  documentos/2026/cliente-0391/contrato-arras.pdf  2 pet.  100%  ACL

198.51.100.23
  12-11 02:13:32  copias/bd-web-2026-12-01.sql.gz                  1 pet.   63%  politica
  12-11 02:14:13  copias/bd-web-2026-12-08.sql.gz                  3 pet.  100%  politica
  12-11 02:14:55  documentos/2026/cliente-0391/contrato-arras.pdf  1 pet.  100%  politica
  12-11 02:14:59  documentos/2026/cliente-0398/dni.pdf             1 pet.  100%  politica
  12-11 02:15:02  documentos/2026/cliente-0398/nomina.pdf          1 pet.  100%  politica
  12-11 02:15:04  documentos/2026/cliente-0405/dni.pdf             1 pet.  100%  politica
  12-11 02:15:09  documentos/2026/cliente-0405/nomina.pdf          1 pet.  100%  politica
  12-11 02:15:13  documentos/2026/cliente-0412/dni.pdf             1 pet.  100%  politica
  12-11 02:15:15  documentos/2026/cliente-0412/nomina.pdf          1 pet.  100%  politica
  12-11 02:15:18  documentos/2026/cliente-0417/dni.pdf             1 pet.  100%  politica
  12-11 02:15:23  documentos/2026/cliente-0417/nomina.pdf          1 pet.  100%  politica

192.0.2.77
  12-12 05:21:03  documentos/2026/cliente-0412/nomina.pdf          1 pet.  100%  politica
  12-12 05:21:23  documentos/2026/cliente-0405/nomina.pdf          1 pet.  100%  politica
  12-12 05:21:43  documentos/2026/cliente-0412/contrato-arras.pdf  1 pet.  100%  politica

203.0.113.188
  12-15 17:20:36  documentos/2026/cliente-0412/nomina.pdf          1 pet.  100%  politica

objetos no publicos descargados enteros por alguien sin claves: 11
02:13:08 REST.GET.BUCKET - 200 11874 -
02:13:09 REST.HEAD.OBJECT copias/bd-web-2026-12-01.sql.gz 200 - 6155224
02:13:10 REST.HEAD.OBJECT copias/bd-web-2026-12-08.sql.gz 200 - 6291456
02:13:32 REST.GET.OBJECT copias/bd-web-2026-12-01.sql.gz 200 3932160 6155224
02:14:13 REST.GET.OBJECT copias/bd-web-2026-12-08.sql.gz 206 2097152 6291456
02:14:27 REST.GET.OBJECT copias/bd-web-2026-12-08.sql.gz 206 2097152 6291456
02:14:41 REST.GET.OBJECT copias/bd-web-2026-12-08.sql.gz 206 2097152 6291456
02:14:55 REST.GET.OBJECT documentos/2026/cliente-0391/contrato-arras.pdf 200 177029 177029
```

Ojo con contar solo los 200. Las dos copias de la base de datos son un buen ejemplo de por qué falla. La del día 1 tiene un 200, pero se enviaron 3,9 MB de 6,2: la descarga se cortó. La del día 8 no tiene ningún 200, tiene tres 206 (respuesta parcial, la que se da cuando el cliente pide un rango de bytes), y entre los tres suman el fichero completo. Quien filtre por `200` dirá que se llevaron la copia que no se llevaron entera y se dejará la que sí.

Los `HEAD` piden los metadatos sin el contenido. `198.51.100.23` hizo quince, uno por cada fichero sensible, y luego eligió. Eso no es descargar, aunque deja claro que había alguien (o algo) seleccionando.

Una limitación que debe ir en el informe: AWS entrega estos registros sin garantía de que estén todos. Lo que aparece ha pasado; lo que no aparece, probablemente no, pero no se puede asegurar.

### 8. Guardar la evidencia, cerrar y volver a medir

Primero una copia de cómo estaba, con su huella:

```bash
mkdir -p /tmp/lab-s3/evidencias
aws s3api get-bucket-policy --bucket "$WEB" --query Policy --output text > /tmp/lab-s3/evidencias/politica-antes.json
tar -czf /tmp/lab-s3/evidencias/registros.tar.gz registros
(cd /tmp/lab-s3/evidencias && sha256sum politica-antes.json registros.tar.gz | tee SHA256SUMS)
```

```
9d8e790d81b4c1f6100a7d27a505d4ab00724827dc5ac8e3bd3a6dc22fde66f8  politica-antes.json
13c0012cf8f4244ac3d0a5fe5617e8cfefc08a28c9e2fa1e9007efb66a0e40d8  registros.tar.gz
```

Tarda segundos y en cuanto cambies la política ya no podrás hacerlo. La segunda huella te saldrá distinta, porque el `tar` guarda las fechas y el dueño de los ficheros.

Ahora la política corregida, que solo permite leer dos carpetas y no permite listar:

```bash
aws s3api put-bucket-policy --bucket "$WEB" --policy file://politicas/web-corregida.json
for c in fotos/REF-1001/1.jpg dosieres/REF-1002.pdf documentos/2026/cliente-0412/nomina.pdf documentos/2026/cliente-0391/contrato-arras.pdf; do
    curl -s -o /dev/null -w "%{http_code}  $c\n" "$URL_WEB/$c"
done
python3 scripts/exposicion.py "$WEB" --permitido fotos/ dosieres/
```

```
200  fotos/REF-1001/1.jpg
200  dosieres/REF-1002.pdf
403  documentos/2026/cliente-0412/nomina.pdf
200  documentos/2026/cliente-0391/contrato-arras.pdf
bucket               inmobiliaria-ejemplo-web
Block Public Access  nada activado
ACL de objetos       activas (ObjectWriter)
listar sin claves    no

prefijo        objetos  publicos  via
copias/              2         0  -
documentos/         13         1  ACL (1)
dosieres/            6         6  politica (6)
fotos/              24        24  politica (24)

publicos que no deberian serlo: 1
  documentos/2026/cliente-0391/contrato-arras.pdf  [ACL]
```

La web funciona y la nómina ya no se ve, pero el contrato del cliente 0391 sigue público. Si hubieras probado solo con el fichero de la clienta, habrías dado el incidente por cerrado.

`--permitido` le dice al script qué prefijos deben ser públicos. Todo lo demás lo lista y sale con código 1, de modo que se puede poner en una tarea programada.

### 9. La otra puerta: las ACL

```bash
aws s3api get-object-acl --bucket "$WEB" --key documentos/2026/cliente-0391/contrato-arras.pdf \
    --query 'Grants[].[Grantee.URI,Permission]'
cat registros/* | awk '$(NF-1)=="Yes" {print substr($3,2), $5, $9}' | sort
```

```
[
    [
        null,
        "FULL_CONTROL"
    ],
    [
        "http://acs.amazonaws.com/groups/global/AllUsers",
        "READ"
    ]
]
02/Dec/2026:18:31:09 192.0.2.140 documentos/2026/cliente-0391/contrato-arras.pdf
03/Dec/2026:08:12:55 192.0.2.140 documentos/2026/cliente-0391/contrato-arras.pdf
```

Las ACL son el sistema de permisos original de S3, anterior a IAM, y van pegadas a cada objeto. `AllUsers` con `READ` es "cualquiera puede leerlo". S3 da acceso si lo permite la política o si lo permite la ACL, y por eso arreglar una no cierra la otra.

Aquí encaja la fila rara del paso 6. `$(NF-1)` es el penúltimo campo, `aclRequired`, y solo vale `Yes` en esos dos accesos: entraron por la ACL cuando la política todavía estaba bien. El contrato se subió el 2 de diciembre a las 16:05, así que para ese documento la exposición empezó ahí y no el día 9.

Se quita la ACL de ese objeto y después se desactiva el mecanismo entero, para que no vuelva a pasar con otro:

```bash
aws s3api put-object-acl --bucket "$WEB" --acl private --key documentos/2026/cliente-0391/contrato-arras.pdf
aws s3api put-bucket-ownership-controls --bucket "$WEB" \
    --ownership-controls 'Rules=[{ObjectOwnership=BucketOwnerEnforced}]'
aws s3api put-public-access-block --bucket "$WEB" --public-access-block-configuration \
    BlockPublicAcls=true,IgnorePublicAcls=true,BlockPublicPolicy=false,RestrictPublicBuckets=false
curl -s -o /dev/null -w '%{http_code}\n' "$URL_WEB/documentos/2026/cliente-0391/contrato-arras.pdf"
python3 scripts/exposicion.py "$WEB" --permitido fotos/ dosieres/; echo "codigo de salida: $?"
```

```
403
bucket               inmobiliaria-ejemplo-web
Block Public Access  BlockPublicAcls, IgnorePublicAcls
ACL de objetos       desactivadas (BucketOwnerEnforced)
listar sin claves    no

prefijo        objetos  publicos  via
copias/              2         0  -
documentos/         13         0  -
dosieres/            6         6  politica (6)
fotos/              24        24  politica (24)

publicos que no deberian serlo: 0
codigo de salida: 0
```

`BucketOwnerEnforced` hace que S3 ignore las ACL de los objetos. El efecto secundario es que una aplicación que suba ficheros con `--acl public-read` empezará a recibir un error 400, así que antes de aplicarlo en producción hay que buscar quién las usa; el campo `aclRequired` de los registros sirve para eso.

De los cuatro interruptores de Block Public Access se activan dos. Los de ACL van a `true`. Los de política se quedan en `false` porque este bucket tiene que servir fotos con una política pública, y `RestrictPublicBuckets=true` tiraría la web. Esa excepción es justo el motivo por el que los documentos no pueden quedarse aquí.

### 10. Sacar los documentos a su propio bucket

```bash
aws s3api create-bucket --bucket "$PRIVADO" --object-ownership BucketOwnerEnforced \
    --create-bucket-configuration LocationConstraint=eu-south-2
aws s3api put-public-access-block --bucket "$PRIVADO" --public-access-block-configuration \
    BlockPublicAcls=true,IgnorePublicAcls=true,BlockPublicPolicy=true,RestrictPublicBuckets=true
aws s3api put-bucket-versioning --bucket "$PRIVADO" --versioning-configuration Status=Enabled
for p in documentos copias; do
    aws s3 sync "s3://$WEB/$p" "s3://$PRIVADO/$p" --only-show-errors
done
listado() {
    aws s3api list-objects-v2 --bucket "$1" --query 'Contents[].[Key,Size]' --output text |
        grep -E '^(documentos|copias)/' | sort
}
diff <(listado "$WEB") <(listado "$PRIVADO") && echo iguales
listado "$PRIVADO" | wc -l
```

```
{
    "Location": "/inmobiliaria-ejemplo-privado"
}
iguales
15
```

Aquí los cuatro interruptores van a `true`. Si dentro de un año alguien intenta abrir este bucket con una política como la del día 9, AWS rechaza el cambio. La diferencia con antes es que ya no depende de que nadie se equivoque.

`sync` entre dos rutas `s3://` copia dentro de S3 sin pasar por tu máquina. `diff` compara clave y tamaño de los dos lados, y solo si dice `iguales` se borra el origen, que no tiene versionado y por tanto no tiene vuelta atrás:

```bash
aws s3 rm "s3://$WEB/documentos/" --recursive --only-show-errors
aws s3 rm "s3://$WEB/copias/" --recursive --only-show-errors
python3 scripts/exposicion.py "$PRIVADO"; echo "codigo de salida: $?"
```

```
bucket               inmobiliaria-ejemplo-privado
Block Public Access  BlockPublicAcls, BlockPublicPolicy, IgnorePublicAcls, RestrictPublicBuckets
ACL de objetos       desactivadas (BucketOwnerEnforced)
listar sin claves    no

prefijo        objetos  publicos  via
copias/              2         0  -
documentos/         13         0  -
codigo de salida: 0
```

Queda resolver por qué el contrato del 0391 se hizo público: alguien de la oficina quería mandárselo al cliente. Si no le das una forma buena de hacerlo, buscará otra mala. La buena es un enlace firmado:

```bash
url=$(aws s3 presign "s3://$PRIVADO/documentos/2026/cliente-0391/contrato-arras.pdf" --expires-in 3600)
curl -s "$url" | head -1
curl -s -o /dev/null -w '%{http_code}\n' "${url%%\?*}"
```

```
FICTICIO - documentos/2026/cliente-0391/contrato-arras.pdf
403
```

El enlace lleva una firma y una caducidad (3600 segundos) en los parámetros. La última orden pide la misma dirección sin ellos, con `${url%%\?*}`, que corta desde el interrogante, y devuelve 403. Durante esa hora, quien tenga el enlace entra, así que se manda a la persona y no a un grupo.

### 11. Ciclo de vida y recuperación

```bash
aws s3api put-bucket-lifecycle-configuration --bucket "$PRIVADO" \
    --lifecycle-configuration file://politicas/ciclo-vida-privado.json
aws s3api get-bucket-lifecycle-configuration --bucket "$PRIVADO" --query 'Rules[].[ID,Status]' --output text
```

```
copias-30-dias	Enabled
versiones-antiguas-de-documentos	Enabled
subidas-a-medias	Enabled
```

Con versionado, borrar o sobrescribir no libera espacio y las versiones viejas se pagan. Las reglas ponen límite: las copias caducan a los 30 días y las versiones antiguas de los documentos a los 90. La tercera limpia subidas por partes que se quedaron a medias, que ocupan y no aparecen en ningún listado normal. También hay un motivo que no es dinero: lo que ya no guardas no te lo pueden robar.

Comprueba que el versionado sirve para algo borrando un documento "por error":

```bash
clave=documentos/2026/cliente-0412/dni.pdf
aws s3 rm "s3://$PRIVADO/$clave"
aws s3 ls "s3://$PRIVADO/$clave"
marca=$(aws s3api list-object-versions --bucket "$PRIVADO" --prefix "$clave" \
    --query 'DeleteMarkers[?IsLatest].VersionId' --output text)
aws s3api delete-object --bucket "$PRIVADO" --key "$clave" --version-id "$marca" > /dev/null
aws s3 ls "s3://$PRIVADO/$clave"
```

```
delete: s3://inmobiliaria-ejemplo-privado/documentos/2026/cliente-0412/dni.pdf
2026-12-19 15:31:27     288219 dni.pdf
```

El primer `ls` no devuelve nada y el segundo sí. Un borrado normal en un bucket versionado solo pone encima una marca de borrado (delete marker). Si quitas la marca, indicando su `--version-id`, reaparece el objeto.

### 12. Dejarlo como código

`plantilla/buckets.yaml` describe el bucket privado y el de registros:

```bash
aws cloudformation deploy --stack-name buckets --template-file plantilla/buckets.yaml \
    --parameter-overrides Prefijo=inmobiliaria-codigo
```

```
Waiting for changeset to be created..
Waiting for stack create/update to complete
Successfully created/updated stack - buckets
```

Ábrela y busca tres cosas. La política del bucket de registros solo deja escribir al servicio `logging.s3.amazonaws.com`, y con `aws:SourceAccount` solo en nombre de esta cuenta. El bucket privado deniega cualquier petición sin HTTPS. Y `DeletionPolicy: Retain` hace que borrar el stack no borre los datos.

Este paso en el emulador solo demuestra que la plantilla es correcta y se despliega: moto crea los buckets pero ignora el versionado, el bloqueo público y el ciclo de vida cuando vienen de CloudFormation. Si ejecutas `aws s3api get-bucket-versioning --bucket inmobiliaria-codigo-privado` verás que no devuelve nada.

## Retos

1. Escribe el informe del incidente en una página, para la dirección y sin jerga: qué pasó, entre qué horas, a quién afecta, qué se ha hecho y qué falta.
2. Haz un script que pase `exposicion.py` por todos los buckets de la cuenta (`aws s3api list-buckets`) y avise de los que salgan con código 1.
3. Da a la oficina un usuario que pueda subir y leer en `documentos/` del bucket privado y nada más. Reutiliza lo del lab de IAM.
4. Investiga CloudFront con Origin Access Control: permite que hasta el bucket de las fotos tenga los cuatro bloqueos activados. ¿Qué `Principal` llevaría entonces la política?
5. Añade al script de descargas un filtro por fechas, y úsalo para separar lo ocurrido antes y después de las 10:42:17 del día 9.

## Problemas típicos

| Síntoma | Causa probable |
|---|---|
| `ya hay algo en el puerto 5002` | Quedó un emulador de antes. `./scripts/parar_emulador.sh`, o `ss -ltnp` para ver quién es. |
| `Unable to locate credentials`, o `$WEB` vacío | Falta `source scripts/entorno.sh` en esta terminal. |
| El listado anónimo sigue funcionando después de cerrar | Es el emulador, que no lo controla. Fíate de la línea `listar sin claves` de `exposicion.py`. |
| En AWS real: `AccessDenied` al poner una política pública | Block Public Access activo en el bucket o en la cuenta. Normalmente es que está haciendo su trabajo. |
| En AWS real: `AccessControlListNotSupported` al subir | La aplicación manda una ACL y el bucket las tiene desactivadas. Hay que quitar la ACL de la subida. |
| En AWS real: 403 al pedir un fichero que no existe | Sin permiso de listar, S3 responde 403 y no 404, para no confirmar qué existe. |

## Hacerlo en una cuenta real (opcional)

Lo que tiene sentido repetir es el paso 12, que crea buckets cerrados. No montes el bucket expuesto: hay gente rastreando buckets abiertos todo el día. S3 se cobra por GB almacenado y por petición, y con unos ficheros de prueba son céntimos como mucho; mira qué incluye el plan de tu cuenta y activa antes una alerta en AWS Budgets. Los nombres de bucket son únicos en todo AWS, así que cambia el prefijo. Con un perfil tuyo, en otra terminal y sin cargar `entorno.sh`:

```bash
aws cloudformation deploy --stack-name buckets --template-file plantilla/buckets.yaml \
    --parameter-overrides Prefijo=un-prefijo-tuyo
aws s3api get-public-access-block --bucket un-prefijo-tuyo-privado
aws s3api get-bucket-versioning --bucket un-prefijo-tuyo-privado
```

Activa también Block Public Access en toda la cuenta (consola de S3, apartado de bloqueo de acceso público de la cuenta). Es gratis y manda sobre lo que diga cada bucket.

Para borrar no basta con eliminar el stack, porque los buckets llevan `Retain`. En la consola, usa "Vaciar" en cada uno, que elimina también las versiones antiguas, y después:

```bash
aws cloudformation delete-stack --stack-name buckets
aws s3 rb s3://un-prefijo-tuyo-privado
aws s3 rb s3://un-prefijo-tuyo-registros
```

Si `rb` dice que el bucket no está vacío, es que han llegado registros nuevos: vacía y repite. Nada de este apartado se ha lanzado contra una cuenta real al preparar el lab. La plantilla se ha validado con cfn-lint y desplegado en moto, con las limitaciones del paso 12.

## Limpiar

```bash
./scripts/parar_emulador.sh
unset AWS_ENDPOINT_URL AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY AWS_DEFAULT_REGION WEB PRIVADO URL_WEB
```

```
moto parado
borrado /tmp/lab-s3
```

Se borra también la carpeta de evidencias. En un caso real es lo último que se toca.
