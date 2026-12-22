# Unas claves de AWS pegadas en un foro: investigar el incidente con CloudTrail

Una gestoría recibe una alerta de presupuesto de AWS un jueves por la mañana y encuentra dos servidores que nadie ha creado. Hay que reconstruir qué ha pasado con los registros de CloudTrail, incluido el rato en el que el atacante los apagó, contener el acceso sin destruir pruebas y dejar la cuenta vigilada. Todo se hace con un emulador y con registros preparados, sin cuenta de AWS.

La parte técnica de la contención es corta. Lo que lleva tiempo, y lo que se suele hacer mal con prisas, es saber qué tiene el atacante antes de tocar nada: si se desactiva una clave y se deja otra, el incidente sigue abierto.

Nivel: intermedio. Conviene haber hecho [iam-minimo-privilegio-s3](../iam-minimo-privilegio-s3/README.md) (políticas IAM) y, aunque no es imprescindible, [s3-bucket-expuesto](../s3-bucket-expuesto/README.md), que trabaja otro tipo de registro.

## El escenario

Asesoría Ejemplo (ficticia) es una gestoría de doce personas. En AWS tiene poca cosa: la web en S3 con CloudFront, un bucket `asesoria-ejemplo-copias` donde un NAS deja cada noche las copias de los expedientes de clientes, y un trail de CloudTrail multirregión que alguien configuró bien hace años. Todo en Madrid (`eu-south-2`). Usuarios IAM:

| Usuario | Para qué |
|---|---|
| `ana.ruiz` | Administradora. Entra por consola con MFA desde la oficina (`192.0.2.10`). |
| `deploy-web` | Lo usa el técnico externo de la web para publicar desde su script. Clave de acceso de larga duración. |
| `backup-nas` | El NAS. Solo puede subir a `asesoria-ejemplo-copias`. |

El 18 de diciembre de 2026 a las 08:12 UTC (09:12 en España) salta la alerta de AWS Budgets: la previsión del mes se ha disparado. Ana entra a las 08:31 y ve en `us-east-1`, una región que no usan, dos instancias `c5.4xlarge`. Mientras tanto, el técnico de la web reconoce que el día 16 a las 17:02 UTC pegó su script de despliegue en un foro público pidiendo ayuda con un error, y que el script llevaba la clave de `deploy-web` dentro.

Ana exportó el historial de eventos de `us-east-1` y `eu-south-2` a las 09:05, antes de llamar. Preguntas a responder (en [SOLUCION.md](SOLUCION.md), después de intentarlo):

1. ¿Qué clave se ha usado, desde dónde y desde cuándo? ¿Cuánto tardó en usarse después de publicarse?
2. ¿Qué intentó hacer el atacante con ella y qué no pudo?
3. ¿Cómo pasó de un usuario de despliegue a administrador? ¿Qué accesos se ha dejado preparados?
4. Los registros del trail se acaban el día 17 a las 03:41. ¿Por qué, y cómo se sabe lo que pasó después?
5. ¿Qué recursos ha creado y cuánto cuestan? ¿Por qué solo dos instancias?
6. ¿Se ha llevado las copias de los clientes?
7. ¿En qué orden hay que cerrar, y qué hay que hacer para que no se repita?

## Requisitos

- Linux o WSL con Bash, Python 3.9 o superior y `jq`.
- moto (emulador), aws-cli y cfn-lint:

```bash
python3 -m venv ~/venv-lab && source ~/venv-lab/bin/activate
pip install 'moto[server]' awscli cfn-lint
```

¿Cuenta real? No hace falta y no se debe montar el ataque en una. Moto 5.2.7, que es la versión con la que se ha preparado, tiene dos huecos que afectan al lab: no implementa `lookup-events` (el historial de eventos), por eso viene ya exportado en `registros/historial-eventos/`, y al desplegar CloudFormation ignora el trail y las políticas de bucket y de SNS (paso 12). Al final hay un apartado para probar la plantilla de vigilancia en una cuenta propia, que es lo único que tiene sentido llevar a AWS.

## Qué hay en la carpeta

| Fichero | Para qué |
|---|---|
| `registros/trail/` | Lo que el trail dejó en S3 del 14 al 17 de diciembre: ficheros `.json.gz` por región y cada cinco minutos, con la misma estructura de carpetas que en AWS. Generados para el lab. |
| `registros/historial-eventos/` | Exportación del historial de eventos de `us-east-1` y `eu-south-2` (salida de `aws cloudtrail lookup-events`), del día 17 a las 03:00 al 18 a las 09:05. |
| `scripts/arrancar_emulador.sh` | Arranca moto en el puerto 5003 y deja la cuenta como estaba el día 18 a las 08:40. |
| `scripts/entorno.sh` | Variables para aws-cli y la función `clave_emu`. |
| `scripts/linea_temporal.py` | Junta trail e historial, quita duplicados y filtra por clave, IP, usuario o fechas. |
| `scripts/estado_cuenta.sh` | Foto de usuarios, claves, trail, instancias y SSH abierto. Para antes y después. |
| `scripts/parar_emulador.sh` | Para moto y borra `/tmp/lab-cloudtrail`. |
| `politicas/` | La política de `deploy-web` actual y corregida, la de revocar sesiones y la de cuarentena. |
| `plantilla/vigilancia-cloudtrail.yaml` | Trail bien montado y avisos por correo, en CloudFormation. |
| `datos/srv-mantenimiento.pub` | Clave pública SSH generada para el lab. El arranque la usa para recrear el par de claves del atacante. |

## Pasos

Todo se lanza desde la carpeta del lab y en la misma terminal. Las horas de los registros son UTC; en diciembre, en la península, súmale una.

### 1. Arrancar y hacer la primera foto

```bash
./scripts/arrancar_emulador.sh
source scripts/entorno.sh
./scripts/estado_cuenta.sh
```

```
emulador listo en http://127.0.0.1:5003 (cuenta 111122223333)
cuenta preparada como el 18 de diciembre a las 08:40 UTC
carga el entorno con: source scripts/entorno.sh
== Usuarios IAM
ana.ruiz     gestionadas: AdministratorAccess | en linea: -
deploy-web   gestionadas: deploy-web-politica | en linea: -
               clave AKIAIOSFODNN7EXAMPLE       Active
               clave AKIAEXAMPLE2DEPLOYWB       Active
backup-nas   gestionadas: - | en linea: subir-copias
               clave sin-actividad-en-registros Active
soporte-aws  gestionadas: AdministratorAccess | en linea: -
               clave AKIAI44QH8DHBEXAMPLE       Active

== CloudTrail
trail-asesoria registrando: False

== EC2 en us-east-1
instancias: 2 c5.4xlarge	srv-mantenimiento	running
SSH abierto a internet: default-ssh

== EC2 en eu-south-2
instancias: ninguna
SSH abierto a internet: ninguno
```

Sin abrir un solo registro ya hay cuatro cosas raras: un usuario `soporte-aws` que nadie recuerda y que es administrador, dos claves en `deploy-web` cuando el técnico dice usar una, el trail parado y las dos instancias.

Lo primero que da ganas de hacer es borrar al usuario y las instancias. No todavía. Si se borra `soporte-aws` antes de saber qué más tiene el atacante, se le avisa de que le han visto y se pierde la foto de cómo estaba la cuenta. Lo que sí se hace ya es guardar las evidencias (paso 2) y, si el investigador va a tardar, desactivar la clave filtrada. Aquí se deja todo para el paso 10, para que se vea el razonamiento completo.

Una nota sobre las claves: moto genera sus propios IDs, distintos de los que salen en los registros. `estado_cuenta.sh` los traduce para que se puedan cruzar, y la función `clave_emu` hace lo contrario cuando hay que pasarle un ID a aws-cli.

### 2. Guardar las evidencias antes de tocar nada

El trail escribe en el bucket `asesoria-ejemplo-cloudtrail`. Quien tiene permisos de administrador puede borrar ese bucket, así que lo primero es sacar una copia y anotar su huella:

```bash
aws s3 sync s3://asesoria-ejemplo-cloudtrail/AWSLogs "$DIR_LAB/evidencias/AWSLogs" --only-show-errors
find "$DIR_LAB/evidencias" -name '*.json.gz' | wc -l
(cd "$DIR_LAB/evidencias" && find . -type f -name '*.json.gz' -print0 | sort -z | xargs -0 sha256sum > ../evidencias.sha256)
head -2 "$DIR_LAB/evidencias.sha256"
```

```
40
447d5171e482186b0bdcfb587f6a88f8ed8bdbee67262aa3a9089c16506230a9  ./AWSLogs/111122223333/CloudTrail/eu-central-1/2026/12/17/111122223333_CloudTrail_eu-central-1_20261217T0305Z_dWRUAVjxLIavIZsz.json.gz
d1e765c61e88f9af0616d8adc0e84278804ab7123a48fcf5dbe8b3b7fb5e341e  ./AWSLogs/111122223333/CloudTrail/eu-south-2/2026/12/14/111122223333_CloudTrail_eu-south-2_20261214T0815Z_rVHr8VfLrFOFp0fw.json.gz
```

El fichero de hashes sirve para demostrar más adelante que lo que se analizó es lo que se descargó. `-print0` y `sort -z` evitan problemas con nombres raros y dejan siempre el mismo orden.

Fíjate en la ruta: `AWSLogs/<cuenta>/CloudTrail/<región>/<año>/<mes>/<día>/`. Cada fichero lleva los eventos de una región en un intervalo de unos cinco minutos, y si en ese intervalo no pasa nada, no hay fichero. Los eventos de servicios globales, como IAM o el endpoint global de STS, se guardan en `us-east-1`.

En una cuenta real el trail tiene activada la validación de ficheros (`LogFileValidationEnabled`), que deja cada hora un fichero de resumen firmado. Con `aws cloudtrail validate-logs --trail-arn ... --start-time ...` se comprueba que no falta ni se ha cambiado ningún fichero. Moto no genera esos resúmenes, así que aquí no se puede hacer.

Los ficheros descargados son idénticos a los de `registros/trail/`. El resto del lab usa los de `registros/` para no depender del emulador.

### 3. Leer un evento a mano

Antes de usar scripts conviene ver un evento entero. Este es un despliegue normal de la web, la tarde del 16, poco antes de la filtración:

```bash
zcat registros/trail/AWSLogs/111122223333/CloudTrail/us-east-1/2026/12/16/*T1700Z*.json.gz | jq '.Records[0]'
```

```
{
  "eventVersion": "1.09",
  "userIdentity": {
    "type": "IAMUser",
    "principalId": "AIDAEXAMPLEDEPLOYWEB1",
    "arn": "arn:aws:iam::111122223333:user/deploy-web",
    "accountId": "111122223333",
    "accessKeyId": "AKIAIOSFODNN7EXAMPLE",
    "userName": "deploy-web"
  },
  "eventTime": "2026-12-16T16:55:12Z",
  "eventSource": "cloudfront.amazonaws.com",
  "eventName": "CreateInvalidation",
  "awsRegion": "us-east-1",
  "sourceIPAddress": "192.0.2.10",
  "userAgent": "aws-cli/2.15.30 Python/3.11.8 Windows/10 exe/AMD64 prompt/off command/cloudfront.create-invalidation",
  "requestParameters": {
    "distributionId": "E2EXAMPLE1WEB0",
    "invalidationBatch": {
      "paths": {
        "quantity": 1,
        "items": [
          "/servicios/*"
        ]
      },
      "callerReference": "deploy-20261216165512"
    }
  },
  "responseElements": {
    "location": "https://cloudfront.amazonaws.com/2020-05-31/distribution/E2EXAMPLE1WEB0/invalidation/I2EXAMPLEINV1616",
    "invalidation": {
      "id": "I2EXAMPLEINV1616",
      "status": "InProgress",
      "createTime": "Dec 16, 2026, 04:55:12 PM"
    }
  },
  "requestID": "e50d637e-70ec-45ea-b0aa-be1f0a4074c0",
  "eventID": "9741cac5-e645-407d-8dc7-910e4abb5c15",
  "readOnly": false,
  "eventType": "AwsApiCall",
  "managementEvent": true,
  "recipientAccountId": "111122223333",
  "eventCategory": "Management",
  "tlsDetails": {
    "tlsVersion": "TLSv1.3",
    "cipherSuite": "TLS_AES_128_GCM_SHA256",
    "clientProvidedHostHeader": "cloudfront.amazonaws.com"
  }
}
```

Los campos que se miran siempre:

- `userIdentity`: quién. `type` dice si es un usuario IAM, un rol asumido, root o un servicio de AWS. `accessKeyId` es la clave concreta: las que empiezan por `AKIA` son de larga duración y las `ASIA` son temporales (consola, roles, `GetSessionToken`).
- `eventSource` y `eventName`: el servicio y la llamada a la API.
- `sourceIPAddress` y `userAgent`: desde dónde y con qué herramienta. El agente se puede falsificar, pero casi nadie se molesta.
- `errorCode`: si existe, la llamada falló. Un atacante que tantea deja muchos `AccessDenied`.
- `requestParameters` y `responseElements`: qué se pidió y qué devolvió AWS. Los secretos (la clave secreta de una `CreateAccessKey`, el `userData` de una instancia) no aparecen.
- `eventID`: identificador único. Sirve para quitar duplicados al juntar fuentes.

Este evento es la referencia de uso normal de `deploy-web`: desde la oficina, con aws-cli en Windows y para invalidar la caché de CloudFront. Todo lo que no se parezca a esto merece una mirada.

### 4. Seguir la clave filtrada con jq

Con `jq` se puede buscar sin herramientas extra. Primero, todo lo que hizo la clave de `deploy-web`, en orden:

```bash
find registros/trail -name '*.json.gz' -exec zcat {} + |
  jq -r '.Records[] | select(.userIdentity.accessKeyId == "AKIAIOSFODNN7EXAMPLE")
         | [.eventTime, .sourceIPAddress, .eventName, (.errorCode // "ok")] | @tsv' |
  sort | head -6
```

```
2026-12-15T11:20:37Z	192.0.2.10	CreateInvalidation	ok
2026-12-16T16:55:12Z	192.0.2.10	CreateInvalidation	ok
2026-12-16T17:09:41Z	203.0.113.9	GetCallerIdentity	ok
2026-12-17T02:58:13Z	198.51.100.77	GetCallerIdentity	ok
2026-12-17T02:58:40Z	198.51.100.77	ListUsers	ok
2026-12-17T02:58:52Z	198.51.100.77	GetUser	ok
```

`find -exec zcat {} +` descomprime todos los ficheros y los encadena; `jq` recorre `Records` de cada uno. `(.errorCode // "ok")` pone "ok" cuando el campo no existe. Hace falta `sort` porque los ficheros salen en orden de carpeta, no de hora.

Siete minutos después de pegar el script en el foro, alguien desde `203.0.113.9` comprueba la clave con `GetCallerIdentity` y no hace nada más. Es lo típico de los programas que rastrean sitios públicos buscando claves: verifican que funciona y la apuntan. El uso de verdad empieza nueve horas más tarde desde otra IP.

Ahora agrupado por IP, con la herramienta que usó cada una:

```bash
find registros/trail -name '*.json.gz' -exec zcat {} + |
  jq -s -r '[.[].Records[] | select(.userIdentity.accessKeyId == "AKIAIOSFODNN7EXAMPLE")]
            | group_by(.sourceIPAddress)[]
            | [.[0].sourceIPAddress, length, (map(.userAgent | split(" ")[0:3] | join(" ")) | unique | join(", "))]
            | @tsv'
```

```
192.0.2.10	2	aws-cli/2.15.30 Python/3.11.8 Windows/10
198.51.100.77	23	aws-cli/2.13.25 Python/3.11.5 Linux/6.5.0-kali3-amd64
203.0.113.9	1	Boto3/1.34.69 md/Botocore#1.34.69 ua/2.0
```

`-s` (slurp) junta todos los ficheros en un único array para poder agrupar. El agente de la segunda línea dice Kali Linux, una distribución pensada para pruebas de intrusión. Que una clave de despliegue se use desde Kali a las tres de la mañana no tiene explicación inocente.

Para no escribir esto cada vez está `linea_temporal.py`, que además lee el historial de eventos y quita los duplicados. Su resumen da una línea por clave:

```bash
python3 scripts/linea_temporal.py resumen
```

```
usuario        clave                 primero           ultimo            llam err  IP
trustedadvisor -                     12-14 05:14:43   12-18 05:19:51      5   0  (servicio AWS)
ana.ruiz       -                     12-14 08:09:42   12-18 08:31:04      4   0  192.0.2.10
ana.ruiz       ASIAIOSFODNN7EXAMPLE  12-14 08:13:33   12-18 08:51:51     28   0  192.0.2.10
deploy-web     AKIAIOSFODNN7EXAMPLE  12-15 11:20:37   12-17 03:08:02     26   6  192.0.2.10 198.51.100.77 203.0.113.9
soporte-aws    AKIAI44QH8DHBEXAMPLE  12-17 03:39:47   12-17 03:54:05     14   2  198.51.100.80
deploy-web     ASIAEXAMPLESESION001  12-17 04:10:12   12-17 04:11:05      3   1  198.51.100.77
deploy-web     AKIAEXAMPLE2DEPLOYWB  12-18 07:55:31   12-18 07:55:31      1   0  198.51.100.81
```

Las dos primeras líneas son ruido normal: un servicio de AWS que revisa la cuenta cada madrugada y los inicios de sesión de Ana por consola. Las cuatro de abajo son el incidente: tres claves más aparte de la filtrada, desde tres IP del mismo rango `198.51.100.0/24`.

### 5. Qué buscaba el atacante

```bash
python3 scripts/linea_temporal.py eventos --clave AKIAIOSFODNN7EXAMPLE --hasta 2026-12-17T03:03:00Z
```

```
12-15 11:20:37 T   us-east-1    deploy-web     192.0.2.10      CreateInvalidation             ok                           E2EXAMPLE1WEB0
12-16 16:55:12 T   us-east-1    deploy-web     192.0.2.10      CreateInvalidation             ok                           E2EXAMPLE1WEB0
12-16 17:09:41 T   us-east-1    deploy-web     203.0.113.9     GetCallerIdentity              ok                           
12-17 02:58:13 T   us-east-1    deploy-web     198.51.100.77   GetCallerIdentity              ok                           
12-17 02:58:40 T   us-east-1    deploy-web     198.51.100.77   ListUsers                      ok                           
12-17 02:58:52 T   us-east-1    deploy-web     198.51.100.77   GetUser                        ok                           
12-17 02:59:05 T   us-east-1    deploy-web     198.51.100.77   ListAttachedUserPolicies       ok                           deploy-web
12-17 02:59:21 T   us-east-1    deploy-web     198.51.100.77   GetPolicyVersion               AccessDenied                 
12-17 02:59:44 T   us-east-1    deploy-web     198.51.100.77   GetAccountAuthorizationDetails AccessDenied                 
12-17 03:00:10 T+H us-east-1    deploy-web     198.51.100.77   ListRoles                      AccessDenied                 
12-17 03:00:31 T+H us-east-1    deploy-web     198.51.100.77   ListBuckets                    ok                           
12-17 03:00:58 T+H eu-south-2   deploy-web     198.51.100.77   GetBucketPolicy                AccessDenied                 asesoria-ejemplo-copias
12-17 03:01:15 T+H eu-south-2   deploy-web     198.51.100.77   ListSecrets                    AccessDenied                 
12-17 03:01:40 T+H us-east-1    deploy-web     198.51.100.77   DescribeRegions                ok                           
12-17 03:01:52 T+H us-east-1    deploy-web     198.51.100.77   DescribeInstances              ok                           
12-17 03:01:56 T   us-east-2    deploy-web     198.51.100.77   DescribeInstances              ok                           
12-17 03:02:05 T   us-west-2    deploy-web     198.51.100.77   DescribeInstances              ok                           
12-17 03:02:10 T   eu-west-1    deploy-web     198.51.100.77   DescribeInstances              ok                           
12-17 03:02:17 T   eu-central-1 deploy-web     198.51.100.77   DescribeInstances              ok                           
12-17 03:02:21 T+H eu-south-2   deploy-web     198.51.100.77   DescribeInstances              ok                           
-- 20 eventos
```

La segunda columna dice de dónde sale cada evento: `T` del trail, `H` del historial, `T+H` de los dos. Se ve más claro en el paso 7.

En cinco minutos el atacante hace el reconocimiento de manual. Pregunta quién es (`GetCallerIdentity`), qué usuarios hay, qué política tiene él mismo e intenta leerla; como no puede, prueba a lo bruto lo que suele dar más información: el volcado completo de IAM, los roles, los secretos y la política del bucket de copias. Todo eso falla. Luego mira si hay instancias en seis regiones, que suele ser para ver qué se usa y dónde se puede crear algo sin que se note.

Que haya muchos `AccessDenied` seguidos de la misma clave es de las señales más fiables de una clave robada: el dueño legítimo sabe lo que puede hacer y no prueba.

### 6. Cómo pasó a administrador

Lo que hizo la misma clave a partir de las 03:03, y el trozo de su política que lo permitió:

```bash
python3 scripts/linea_temporal.py eventos --clave AKIAIOSFODNN7EXAMPLE --desde 2026-12-17T03:03:00Z
jq '.Statement[] | select(.Sid == "UsuariosPorEntorno")' politicas/deploy-web-actual.json
```

```
12-17 03:04:12 T+H us-east-1    deploy-web     198.51.100.77   GetSessionToken                ok                           129600 s -> ASIAEXAMPLESESION001
12-17 03:06:30 T+H us-east-1    deploy-web     198.51.100.77   CreateUser                     ok                           soporte-aws
12-17 03:06:51 T+H us-east-1    deploy-web     198.51.100.77   AttachUserPolicy               ok                           soporte-aws <- AdministratorAccess
12-17 03:07:05 T+H us-east-1    deploy-web     198.51.100.77   CreateLoginProfile             AccessDenied                 
12-17 03:07:20 T+H us-east-1    deploy-web     198.51.100.77   CreateAccessKey                ok                           soporte-aws -> AKIAI44QH8DHBEXAMPLE
12-17 03:08:02 T+H us-east-1    deploy-web     198.51.100.77   CreateAccessKey                ok                           deploy-web -> AKIAEXAMPLE2DEPLOYWB
-- 6 eventos
{
  "Sid": "UsuariosPorEntorno",
  "Effect": "Allow",
  "Action": [
    "iam:ListUsers",
    "iam:GetUser",
    "iam:ListAttachedUserPolicies",
    "iam:CreateUser",
    "iam:AttachUserPolicy",
    "iam:CreateAccessKey"
  ],
  "Resource": "*"
}
```

Aquí está la escalada de privilegios. En algún momento alguien añadió a `deploy-web` permisos para crear usuarios "por entorno". Con `iam:CreateUser` más `iam:AttachUserPolicy` sobre `*` se puede crear un usuario y colgarle `AdministratorAccess`; con `iam:CreateAccessKey`, sacarle una clave. Es decir, `deploy-web` ya era administrador en la práctica, solo que en dos pasos. Cuando revises una política, cualquier permiso que deje crear o cambiar identidades o permisos (`iam:Attach*`, `iam:Put*Policy`, `iam:CreateAccessKey`, `iam:PassRole`) se trata como si fuera administrador.

Además, el atacante se deja tres puertas abiertas, y conviene apuntarlas una a una porque cada una se cierra de forma distinta:

1. El usuario `soporte-aws`, administrador, con la clave `AKIAI44QH8DHBEXAMPLE`. El nombre está elegido para que parezca legítimo.
2. Una segunda clave en el propio `deploy-web`, `AKIAEXAMPLE2DEPLOYWB`. Si solo se desactiva la clave filtrada, esta sigue funcionando. Un usuario IAM puede tener dos claves, y hay que mirar siempre las dos.
3. Credenciales temporales con `GetSessionToken`, pidiendo `129600` segundos: 36 horas, el máximo para un usuario IAM. Caducan el 18 a las 15:04:12 UTC. Desactivar la clave de la que salieron no las invalida.

El `CreateLoginProfile` denegado era un intento de darle contraseña a `soporte-aws` para entrar por consola. No lo consiguió con esta clave, pero con la de `soporte-aws`, que es administradora, podría haberlo hecho después.

### 7. El hueco en los registros

```bash
python3 scripts/linea_temporal.py cobertura
```

```
historial  eu-south-2    12-17 03:00:58 -> 12-18 08:51:51   14 eventos
historial  us-east-1     12-17 03:00:10 -> 12-18 08:42:35   24 eventos
trail      eu-central-1  12-17 03:02:17 -> 12-17 03:02:17    1 eventos
trail      eu-south-2    12-14 08:13:33 -> 12-17 03:41:09   24 eventos
trail      eu-west-1     12-17 03:02:10 -> 12-17 03:02:10    1 eventos
trail      us-east-1     12-14 05:14:43 -> 12-17 03:39:47   32 eventos
trail      us-east-2     12-17 03:01:56 -> 12-17 03:01:56    1 eventos
trail      us-west-2     12-17 03:02:05 -> 12-17 03:02:05    1 eventos
```

El trail deja de escribir en todas las regiones el día 17 entre las 03:39 y las 03:41. El último evento que guardó en `eu-south-2` es este:

```bash
python3 scripts/linea_temporal.py eventos --usuario soporte-aws --hasta 2026-12-17T03:42:00Z
```

```
12-17 03:39:47 T+H us-east-1    soporte-aws    198.51.100.80   GetCallerIdentity              ok                           
12-17 03:40:22 T+H eu-south-2   soporte-aws    198.51.100.80   DescribeTrails                 ok                           
12-17 03:40:51 T+H eu-south-2   soporte-aws    198.51.100.80   GetTrailStatus                 ok                           trail-asesoria
12-17 03:41:09 T+H eu-south-2   soporte-aws    198.51.100.80   StopLogging                    ok                           trail-asesoria
-- 4 eventos
```

Lo primero que hace con su usuario de administrador es buscar el trail y pararlo. `StopLogging` no borra nada, solo deja de grabar, y la propia llamada sí queda registrada. Por eso en cualquier sistema de alertas es de lo primero que se vigila.

Lo que salva la investigación es el historial de eventos (Event history) de CloudTrail. Es independiente de los trails: AWS guarda 90 días de eventos de gestión en cada región, gratis, siempre activo, y no se puede desactivar ni borrar. Tiene limitaciones: solo eventos de gestión, se consulta región a región y con pocas peticiones por segundo. En una cuenta real se exporta así, una vez por región:

```bash
# Solo en una cuenta real: moto no implementa lookup-events
aws cloudtrail lookup-events --region us-east-1 \
    --start-time 2026-12-17T03:00:00Z --end-time 2026-12-18T09:05:00Z \
    --output json > us-east-1.json
```

En la exportación, cada evento completo viene como texto dentro de `CloudTrailEvent`, así que con `jq` hay que decodificarlo otra vez con `fromjson`:

```bash
jq -r '.Events[] | .CloudTrailEvent | fromjson
       | select(.userIdentity.userName == "soporte-aws")
       | [.eventTime, .eventName, (.errorCode // "ok")] | @tsv' registros/historial-eventos/us-east-1.json | sort
```

```
2026-12-17T03:39:47Z	GetCallerIdentity	ok
2026-12-17T03:43:30Z	ListBuckets	ok
2026-12-17T03:52:10Z	ImportKeyPair	ok
2026-12-17T03:52:40Z	CreateSecurityGroup	ok
2026-12-17T03:52:58Z	AuthorizeSecurityGroupIngress	ok
2026-12-17T03:53:20Z	RunInstances	Client.VcpuLimitExceeded
2026-12-17T03:54:05Z	RunInstances	ok
```

Ojo con un detalle que cuesta caro si se olvida: Ana solo exportó dos regiones. Si el atacante hizo algo en Frankfurt o en Ohio después de parar el trail, no está en estas evidencias. Hay que exportar todas las regiones habilitadas.

### 8. Lo que pasó con el trail apagado

```bash
python3 scripts/linea_temporal.py eventos --desde 2026-12-17T03:42:00Z --hasta 2026-12-18T08:00:00Z
```

```
12-17 03:43:30 H   us-east-1    soporte-aws    198.51.100.80   ListBuckets                    ok                           
12-17 03:43:58 H   eu-south-2   soporte-aws    198.51.100.80   GetBucketLocation              ok                           asesoria-ejemplo-copias
12-17 03:44:20 H   eu-south-2   soporte-aws    198.51.100.80   GetBucketPolicy                NoSuchBucketPolicy           asesoria-ejemplo-copias
12-17 03:44:41 H   eu-south-2   soporte-aws    198.51.100.80   GetBucketAcl                   ok                           asesoria-ejemplo-copias
12-17 03:47:02 H   eu-south-2   soporte-aws    198.51.100.80   GetBucketVersioning            ok                           asesoria-ejemplo-copias
12-17 03:52:10 H   us-east-1    soporte-aws    198.51.100.80   ImportKeyPair                  ok                           srv-mantenimiento
12-17 03:52:40 H   us-east-1    soporte-aws    198.51.100.80   CreateSecurityGroup            ok                           default-ssh
12-17 03:52:58 H   us-east-1    soporte-aws    198.51.100.80   AuthorizeSecurityGroupIngress  ok                           sg-0aexample00000001 tcp/22 desde 0.0.0.0/0
12-17 03:53:20 H   us-east-1    soporte-aws    198.51.100.80   RunInstances                   Client.VcpuLimitExceeded     8 x c5.4xlarge
12-17 03:54:05 H   us-east-1    soporte-aws    198.51.100.80   RunInstances                   ok                           2 x c5.4xlarge -> i-0a1b2c3d4e5f60001 i-0a1b2c3d4e5f60002
12-17 04:10:12 H   eu-south-2   deploy-web     198.51.100.77   DescribeInstances              ok                           
12-17 04:10:40 H   eu-south-2   deploy-web     198.51.100.77   RunInstances                   Client.UnauthorizedOperation 4 x c6i.4xlarge
12-17 04:11:05 H   us-east-1    deploy-web     198.51.100.77   GetCallerIdentity              ok                           
12-17 05:11:04 H   us-east-1    trustedadvisor (servicio AWS)  AssumeRole                     ok                           
12-18 05:19:51 H   us-east-1    trustedadvisor (servicio AWS)  AssumeRole                     ok                           
12-18 07:55:31 H   us-east-1    deploy-web     198.51.100.81   GetCallerIdentity              ok                           
-- 16 eventos
```

Se leen tres historias:

- Mira el bucket de copias con calma: dónde está, si tiene política, quién tiene acceso, si guarda versiones. Con permisos de administrador ya no le hace falta ninguna política para leerlo.
- Monta su sitio en `us-east-1`: importa una clave SSH, abre el puerto 22 a todo internet y pide ocho `c5.4xlarge`. AWS se lo niega por el límite de vCPU de la cuenta (32; cada `c5.4xlarge` tiene 16), y vuelve a pedir dos, que caben justas. Instancias grandes de cómputo en una región que la empresa no usa es el patrón típico del minado de criptomonedas. Lo que ejecutan no se sabe: el `userData` sale como `<sensitiveDataRemoved>`.
- Prueba las credenciales temporales de `deploy-web` en Madrid (`--clave ASIAEXAMPLESESION001` las aísla) y le deniegan `RunInstances`, porque tienen los mismos permisos que el usuario. Al día siguiente a las 07:55, desde otra IP, comprueba que la segunda clave de `deploy-web` sigue viva.

Esa última comprobación importa: el atacante pensaba volver.

### 9. Lo que CloudTrail no cuenta

La pregunta que hará la dirección es si se han llevado los expedientes. Mira qué graba el trail:

```bash
aws cloudtrail get-event-selectors --trail-name "$TRAIL" --query 'EventSelectors'
python3 scripts/linea_temporal.py eventos --usuario soporte-aws 2>/dev/null | grep -c -E 'GetObject|ListObjects'
```

```
[
    {
        "ReadWriteType": "All",
        "IncludeManagementEvents": true,
        "DataResources": []
    }
]
0
```

Solo eventos de gestión. Las operaciones sobre objetos de S3 (`GetObject`, `PutObject`, `ListObjects`...) son eventos de datos: no se graban salvo que se activen, se cobran aparte y tampoco salen en el historial de eventos. El bucket de copias tampoco tiene registros de acceso de servidor.

Así que la respuesta honesta es que no se puede saber. El atacante tuvo permisos para leer y listar el bucket durante unas 29 horas, miró su configuración justo después de parar el trail y no hay ningún registro que diga si descargó algo. A efectos prácticos, eso se trata como que sí. Con datos de clientes de una gestoría, toca valorar con quien lleve protección de datos la notificación a la AEPD, que tiene un plazo de 72 horas desde que se conoce la brecha.

Tampoco se sabe qué ha pasado dentro de las instancias. Para eso están los snapshots del paso 11.

### 10. Contener: cerrar todas las puertas a la vez

El orden importa. Se cierra todo en pocos minutos y sin borrar nada, para no avisar al atacante a medias ni perder evidencias:

```bash
# 1. Que se vuelva a grabar todo lo que pase a partir de ahora
aws cloudtrail start-logging --name "$TRAIL"

# 2. Las tres claves de larga duración del atacante
for k in AKIAIOSFODNN7EXAMPLE AKIAEXAMPLE2DEPLOYWB; do
    aws iam update-access-key --user-name deploy-web --access-key-id "$(clave_emu $k)" --status Inactive
done
aws iam update-access-key --user-name soporte-aws --access-key-id "$(clave_emu AKIAI44QH8DHBEXAMPLE)" --status Inactive

# 3. Las credenciales temporales que salieron de deploy-web
CORTE=$(date -u +%Y-%m-%dT%H:%M:%SZ)
sed "s/FECHA_CORTE/$CORTE/" politicas/revocar-sesiones.json > "$DIR_LAB/revocar.json"
aws iam put-user-policy --user-name deploy-web --policy-name revocar-sesiones \
    --policy-document "file://$DIR_LAB/revocar.json"

# 4. Cuarentena del usuario del atacante, sin borrarlo todavía
aws iam put-user-policy --user-name soporte-aws --policy-name cuarentena \
    --policy-document file://politicas/denegar-todo.json

./scripts/estado_cuenta.sh
```

```
== Usuarios IAM
ana.ruiz     gestionadas: AdministratorAccess | en linea: -
deploy-web   gestionadas: deploy-web-politica | en linea: revocar-sesiones
               clave AKIAIOSFODNN7EXAMPLE       Inactive
               clave AKIAEXAMPLE2DEPLOYWB       Inactive
backup-nas   gestionadas: - | en linea: subir-copias
               clave sin-actividad-en-registros Active
soporte-aws  gestionadas: AdministratorAccess | en linea: cuarentena
               clave AKIAI44QH8DHBEXAMPLE       Inactive

== CloudTrail
trail-asesoria registrando: True

== EC2 en us-east-1
instancias: 2 c5.4xlarge	srv-mantenimiento	running
SSH abierto a internet: default-ssh

== EC2 en eu-south-2
instancias: ninguna
SSH abierto a internet: ninguno
```

`update-access-key --status Inactive` desactiva sin borrar: se puede revertir si resulta que alguna era legítima, y la clave sigue apareciendo en el inventario. Avisa antes al técnico de la web de que su despliegue va a dejar de funcionar.

El punto 3 es el que más se olvida. La política de `revocar-sesiones.json` deniega todo a cualquier credencial temporal emitida antes de `FECHA_CORTE`, gracias a la condición `aws:TokenIssueTime`. Las claves `AKIA` no tienen esa clave de contexto, así que la condición no les afecta. Es lo mismo que hace el botón "Revocar sesiones activas" de los roles en la consola, aplicado a un usuario a mano. En el lab la fecha será la de cuando lo ejecutes; en el caso real sería la hora de la contención.

La cuarentena de `soporte-aws` funciona porque en IAM un `Deny` explícito gana siempre a cualquier `Allow`, incluido el de `AdministratorAccess`. Se deja así un rato para poder revisar qué tenía antes de borrarlo.

Moto no evalúa políticas en las peticiones, así que aquí solo se comprueba que quedan puestas. En AWS, la clave desactivada y la cuarentena tienen efecto en segundos, aunque IAM es de consistencia eventual y conviene esperar un minuto antes de dar nada por cerrado.

### 11. Erradicar: instancias, red y usuario

Antes de terminar las instancias se guardan sus discos. Un snapshot es la única forma de saber después qué hacían:

```bash
R=us-east-1
aws ec2 describe-instances --region $R \
    --filters Name=key-name,Values=srv-mantenimiento Name=instance-state-name,Values=running \
    --query 'Reservations[].Instances[].[InstanceType,KeyName,LaunchTime,SecurityGroups[0].GroupName]' --output text
IDS=$(aws ec2 describe-instances --region $R \
    --filters Name=key-name,Values=srv-mantenimiento Name=instance-state-name,Values=running \
    --query 'Reservations[].Instances[].InstanceId' --output text | tr '\t' ' ')

for v in $(aws ec2 describe-volumes --region $R --filters "Name=attachment.instance-id,Values=${IDS// /,}" \
           --query 'Volumes[].VolumeId' --output text); do
    aws ec2 create-snapshot --region $R --volume-id "$v" --description "evidencia incidente 2026-12-17" \
        --tag-specifications 'ResourceType=snapshot,Tags=[{Key=incidente,Value=2026-12-17}]' \
        --query State --output text
done

aws ec2 terminate-instances --region $R --instance-ids $IDS --query 'TerminatingInstances[].CurrentState.Name' --output text
aws ec2 wait instance-terminated --region $R --instance-ids $IDS && echo terminadas
aws ec2 delete-security-group --region $R --group-name default-ssh && echo sg-borrado
aws ec2 delete-key-pair --region $R --key-name srv-mantenimiento --query Return --output text
```

```
c5.4xlarge	srv-mantenimiento	2026-12-22T14:38:46.000Z	default-ssh
c5.4xlarge	srv-mantenimiento	2026-12-22T14:38:46.000Z	default-ssh
completed
completed
shutting-down	shutting-down
terminadas
sg-borrado
True
```

En el emulador la fecha de arranque es la del momento en que lo lanzas, no la del día 17, y los IDs de instancia son otros; por eso se buscan por par de claves y no por ID. `$IDS` va sin comillas a propósito, para que cada ID sea un argumento. `wait instance-terminated` es necesario porque AWS no deja borrar un security group mientras alguna instancia lo usa.

Ahora sí se borra `soporte-aws`. IAM no deja borrar un usuario que tenga políticas o claves, así que va por partes:

```bash
aws iam delete-user-policy --user-name soporte-aws --policy-name cuarentena
aws iam detach-user-policy --user-name soporte-aws --policy-arn arn:aws:iam::aws:policy/AdministratorAccess
aws iam delete-access-key --user-name soporte-aws --access-key-id "$(clave_emu AKIAI44QH8DHBEXAMPLE)"
aws iam delete-user --user-name soporte-aws && echo usuario-borrado
```

```
usuario-borrado
```

Y se arregla `deploy-web`: política nueva sin permisos de IAM y limitada a la IP de la oficina, se borra la versión antigua y se eliminan las dos claves:

```bash
P=arn:aws:iam::111122223333:policy/deploy-web-politica
aws iam create-policy-version --policy-arn $P --policy-document file://politicas/deploy-web-corregida.json \
    --set-as-default --query 'PolicyVersion.[VersionId,IsDefaultVersion]' --output text
aws iam delete-policy-version --policy-arn $P --version-id v1 && echo v1-borrada
for k in AKIAIOSFODNN7EXAMPLE AKIAEXAMPLE2DEPLOYWB; do
    aws iam delete-access-key --user-name deploy-web --access-key-id "$(clave_emu $k)"
done
aws iam list-access-keys --user-name deploy-web --query 'length(AccessKeyMetadata)'
```

```
v2	True
v1-borrada
0
```

Se borra la versión antigua porque cualquiera con `iam:SetDefaultPolicyVersion` podría volver a activarla. La política nueva tiene un `Deny` para todo lo que no venga de `192.0.2.10`, con la excepción de las llamadas que hace un servicio de AWS en nombre del usuario (`aws:ViaAWSService`). La política de revocar sesiones se puede quitar cuando pasen las 36 horas.

Si el técnico necesita seguir publicando, se le crea una clave nueva y se le entrega por un canal seguro. Mejor todavía es quitar las claves de larga duración: si despliega desde GitHub Actions, con OIDC y un rol; si es una persona, con IAM Identity Center y credenciales temporales.

### 12. Que no vuelva a pasar

Primero, el cambio inmediato en el trail que ya existe: grabar los eventos de datos del bucket de copias, para que la próxima vez la pregunta del paso 9 tenga respuesta.

```bash
aws cloudtrail put-event-selectors --trail-name "$TRAIL" --event-selectors \
  '[{"ReadWriteType":"All","IncludeManagementEvents":true,"DataResources":[{"Type":"AWS::S3::Object","Values":["arn:aws:s3:::asesoria-ejemplo-copias/"]}]}]' \
  --query 'EventSelectors[0].DataResources[0]'
```

```
{
    "Type": "AWS::S3::Object",
    "Values": [
        "arn:aws:s3:::asesoria-ejemplo-copias/"
    ]
}
```

La barra final del ARN significa "todos los objetos del bucket". Se activa solo para ese bucket porque los eventos de datos se cobran por evento, y la web genera muchas lecturas que no interesan.

Después, la plantilla `plantilla/vigilancia-cloudtrail.yaml`, que monta desde cero lo que debería haber:

- Un bucket para los registros con versionado, bloqueo de acceso público, cifrado y una política que solo deja escribir a CloudTrail, y solo para este trail (`aws:SourceArn`).
- Un trail multirregión con validación de ficheros y eventos de datos del bucket sensible.
- Un tema de SNS que manda correos y dos reglas de EventBridge: una avisa si alguien para, borra o reconfigura un trail; la otra, si se crean usuarios, claves o se adjuntan políticas. La segunda solo se crea si el stack va en `us-east-1`, porque es ahí donde EventBridge recibe los eventos de IAM.

```bash
cfn-lint plantilla/vigilancia-cloudtrail.yaml && echo "cfn-lint sin avisos"
aws cloudformation deploy --stack-name vigilancia --template-file plantilla/vigilancia-cloudtrail.yaml
aws cloudformation describe-stack-resources --stack-name vigilancia \
    --query 'StackResources[].[LogicalResourceId,ResourceStatus]' --output text
```

```
cfn-lint sin avisos

Waiting for changeset to be created..
Waiting for stack create/update to complete
Successfully created/updated stack - vigilancia
BucketRegistros	CREATE_COMPLETE
None	CREATE_COMPLETE
None	CREATE_COMPLETE
TemaAvisos	CREATE_COMPLETE
None	CREATE_COMPLETE
ReglaTocanElTrail	CREATE_COMPLETE
None	CREATE_COMPLETE
```

Las líneas con `None` son los recursos que moto 5.2.7 no sabe crear desde CloudFormation: la política del bucket, el trail y la política del tema. Así que aquí la plantilla queda validada por cfn-lint y desplegada a medias; el trail en sí ya se ha practicado por CLI. Lo bueno es que en AWS real sí funciona entera (apartado opcional de abajo).

Una cosa de la regla de EventBridge que conviene saber: los eventos "AWS API Call via CloudTrail" solo llegan si hay un trail grabando. Si alguien lo para, llega el aviso del `StopLogging` y después silencio. Por eso es la primera alerta que se configura.

Lo que la plantilla no hace y también toca: activar GuardDuty (tiene hallazgos específicos para este caso, como `Stealth:IAMUser/CloudTrailLoggingDisabled` o llamadas desde Kali Linux), pasar gitleaks o similar antes de compartir código y desactivar las regiones que no se usan.

## Retos

1. Escribe el informe para la dirección en una página: qué pasó, entre qué horas (en hora española), qué se sabe, qué no se sabe y qué se ha hecho.
2. Añade a `linea_temporal.py` una orden `regiones` que liste las regiones con actividad de claves que no sean de la oficina. ¿Cuántas salen en el trail? ¿Y en el historial?
3. Escribe una regla de EventBridge que avise de cualquier `ConsoleLogin` sin MFA. Pista: el campo está en `additionalEventData`.
4. Calcula el coste de las instancias hasta las 08:40 del día 18 con el precio bajo demanda de `c5.4xlarge` en `us-east-1` que veas en la calculadora de AWS. ¿Cuánto habría costado si no hubiera existido el límite de 32 vCPU?
5. Piensa cómo habría cambiado el incidente si `deploy-web` hubiera tenido la política corregida desde el principio. ¿Hasta dónde habría llegado el atacante?

## Problemas típicos

| Síntoma | Causa probable |
|---|---|
| `ya hay algo en el puerto 5003` | Quedó un emulador de antes. `./scripts/parar_emulador.sh`, o `ss -ltnp` para ver quién es. |
| `Unable to locate credentials`, o `$TRAIL` vacío | Falta `source scripts/entorno.sh` en esta terminal. |
| `clave_emu` no devuelve nada | El emulador se ha reiniciado sin pasar por `arrancar_emulador.sh`, o se borró `/tmp/lab-cloudtrail`. |
| `NoSuchEntity` al adjuntar `AdministratorAccess` | moto arrancado a mano sin `MOTO_IAM_LOAD_MANAGED_POLICIES=true`. |
| `DependencyViolation` al borrar el security group | Las instancias aún no han terminado. Falta el `wait instance-terminated`. |
| `DeleteConflict` al borrar un usuario | Le quedan políticas, claves, contraseña o grupos. En AWS real, mira también `list-mfa-devices` y `list-signing-certificates`. |
| En AWS real: `lookup-events` devuelve pocos eventos | Va por región y pagina de 50 en 50. aws-cli pagina solo, pero cada región es una llamada aparte. |

## Probar la plantilla en una cuenta real (opcional)

No montes el incidente en una cuenta real: ni claves en sitios públicos ni instancias grandes. Lo que sí merece la pena es desplegar la plantilla y ver llegar el aviso.

Costes: la primera copia de los eventos de gestión de un trail es gratis; los eventos de datos se cobran por cada 100.000, y con un bucket de pruebas sin tráfico son céntimos; S3 cobra por lo almacenado, que serán unos pocos KB; las reglas de EventBridge sobre eventos de AWS y los correos de SNS de una prueba entran en la capa gratuita. Si en tu cuenta ya tienes un trail, este sería el segundo y sus eventos de gestión sí se cobran. Activa antes una alerta en AWS Budgets.

Con un perfil tuyo, en otra terminal sin cargar `entorno.sh`, en `us-east-1` para que se creen las dos reglas:

```bash
aws cloudformation deploy --region us-east-1 --stack-name vigilancia \
    --template-file plantilla/vigilancia-cloudtrail.yaml \
    --parameter-overrides Prefijo=un-prefijo-tuyo CorreoAvisos=tu-correo BucketSensible=un-bucket-tuyo
```

Confirma la suscripción en el correo que llega de SNS y después provoca el aviso:

```bash
aws cloudtrail stop-logging --region us-east-1 --name trail-principal
aws cloudtrail start-logging --region us-east-1 --name trail-principal
```

En uno o dos minutos debería llegar un correo con el evento `StopLogging` en JSON.

Para borrarlo todo: el bucket lleva `Retain` y versionado, así que borrar el stack no lo elimina. Borra el stack, vacía el bucket desde la consola con "Vaciar" (elimina también las versiones antiguas) y bórralo:

```bash
aws cloudformation delete-stack --region us-east-1 --stack-name vigilancia
aws s3 rb s3://un-prefijo-tuyo-cloudtrail-us-east-1
```

Si `rb` dice que no está vacío, es que el trail aún escribió algo antes de borrarse: vacía y repite. Nada de este apartado se ha lanzado contra una cuenta real al preparar el lab.

## Limpiar

```bash
./scripts/parar_emulador.sh
unset AWS_ENDPOINT_URL AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY AWS_DEFAULT_REGION DIR_LAB TRAIL
unset -f clave_emu
```

```
moto parado
borrado /tmp/lab-cloudtrail
```

Se borra también la copia de evidencias de `/tmp/lab-cloudtrail`. En un caso real, las evidencias y los snapshots se guardan hasta que el incidente esté cerrado del todo, y algo más.
