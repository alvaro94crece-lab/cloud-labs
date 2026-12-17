# IAM con mínimo privilegio: la política del NAS que podía con todo

Primer lab de cloud. Una gestoría sube cada noche las copias de su NAS a S3 con un usuario IAM que tiene permisos de sobra, y hay que dejarle exactamente los que necesita. Se trabaja con un emulador de AWS en local, así que no hace falta cuenta ni tarjeta.

La idea de fondo es la que más sale en cualquier conversación de seguridad cloud: en AWS casi nunca te atacan "el servidor", te roban unas claves, y el daño que se puede hacer con ellas es exactamente lo que diga la política IAM que tengan pegada.

Nivel: básico-intermedio. Hace falta soltura con la terminal y saber leer un JSON. No hace falta haber tocado AWS antes.

## El escenario

Gestoría Ejemplo (ficticia, ocho personas) tiene un NAS en la oficina que hace una copia cada noche y la sube a un bucket de S3, `gestoria-copias-nas`, dentro de la carpeta `nas01/`. En la misma cuenta hay otro bucket, `gestoria-facturas`, con las facturas escaneadas de los clientes.

El NAS se autentica con el usuario IAM `nas-backup` y unas claves de acceso guardadas en su configuración. Quien lo montó copió una política de un foro "para que no diera errores" y luego le añadió permisos de lectura de IAM para averiguar por qué fallaba algo. Funciona, así que nadie la ha vuelto a mirar.

La dirección ha leído una noticia sobre un ransomware que entró por un NAS y pregunta qué pasaría si les pasara a ellos. Te toca revisar la política y dejarla bien. Preguntas que te van a hacer (respuestas en [SOLUCION.md](SOLUCION.md), intenta contestarlas antes):

1. Si alguien saca las claves del NAS, ¿qué puede hacer hoy con ellas? Sé concreto.
2. ¿Por qué `s3:ListBucket` va sobre el ARN del bucket y `s3:PutObject` sobre el ARN con `/nas01/*`? ¿Qué pasa si lo pones al revés?
3. La política mínima no deja al NAS descargar sus propias copias. ¿No es un problema? ¿Cómo se restaura entonces?
4. Con la política mínima, ¿puede todavía un atacante con las claves del NAS destruir las copias? ¿Qué falta?
5. `iam:Get*` y `iam:List*` "solo son de lectura". ¿Por qué molestan igualmente?

## Requisitos

- Linux (o WSL) con Python 3.9 o superior, `curl` y Bash.
- moto (emulador de servicios de AWS) y aws-cli:

```bash
pip install 'moto[server]' awscli
```

En Debian 12 o Ubuntu 24.04 pip se queja de que el entorno está gestionado por el sistema. Lo limpio es un entorno virtual (`python3 -m venv ~/venv-lab && source ~/venv-lab/bin/activate`) y luego el `pip install` de arriba.

¿Cuenta real de AWS? No para el lab. Al final hay un apartado para repetirlo en una cuenta real si quieres verlo en la consola, con lo que cuesta y cómo borrarlo todo.

Todo lo que crea el lab vive en la memoria de moto y en `/tmp/lab-iam`. Tu `~/.aws` no se toca.

## Qué hay en la carpeta

| Fichero | Para qué |
|---|---|
| `scripts/arrancar_emulador.sh` | Arranca moto con el control de permisos activado y monta el escenario: buckets, ficheros, usuario `nas-backup` con la política actual y sus claves. |
| `scripts/entorno.sh` | Variables para que aws-cli hable con el emulador. Se carga con `source`. |
| `scripts/comprobar_permisos.sh` | Prueba nueve operaciones con las claves del NAS y dice cuáles sobran o faltan. |
| `scripts/revisar_politica.py` | Revisión estática de una política JSON: comodines, recursos abiertos, acciones peligrosas. |
| `scripts/parar_emulador.sh` | Para moto y borra `/tmp/lab-iam`. |
| `politicas/nas-backup-actual.json` | La política que tiene ahora el NAS. |
| `politicas/nas-backup-minima.json` | La política corregida. No la abras hasta el paso 8. |

## Pasos

Todos los comandos se lanzan desde la carpeta del lab.

### 1. Comprobar las herramientas

```bash
python3 -c "import moto; print('moto', moto.__version__)"
aws --version
```

```
moto 5.2.7
aws-cli/1.46.3 Python/3.13.18 Linux/6.18.44-fc-v2771 botocore/1.43.62
```

Aquí se ha probado con aws-cli 1. Con la versión 2 funciona igual; lo único que importa es que botocore sea reciente (1.31 o más), porque el lab usa la variable `AWS_ENDPOINT_URL` para mandar todas las peticiones al emulador, y las versiones viejas la ignoran.

### 2. Arrancar el emulador y montar el escenario

```bash
./scripts/arrancar_emulador.sh
```

```
emulador listo en http://127.0.0.1:5000 (cuenta 111122223333, region eu-south-2)
perfiles: admin (todo) y nas (usuario nas-backup)
carga el entorno con: source scripts/entorno.sh
```

Merece la pena abrir el script, porque tiene un detalle que no es obvio. Por defecto moto acepta cualquier petición de cualquiera: no comprueba claves ni políticas. Para este lab eso no sirve, así que se arranca con `INITIAL_NO_AUTH_ACTION_COUNT=3`: las tres primeras peticiones pasan sin control y a partir de la cuarta moto se comporta como AWS, comprueba que la clave existe y evalúa las políticas IAM del usuario. Esas tres peticiones se gastan en crear un usuario `admin` con todos los permisos y sus claves. Todo lo demás (buckets, ficheros, el usuario del NAS) ya se crea como `admin`.

`MOTO_ACCOUNT_ID=111122223333` cambia el número de cuenta por el que usa AWS en su documentación, y la región es `eu-south-2` (la de España).

Las claves que genera moto son aleatorias y empiezan por `AKIA` como las de verdad. Solo valen contra el emulador, pero no las copies en ningún sitio: es un buen hábito tratar cualquier cosa con esa pinta como si fuera real.

### 3. Cargar el entorno y ver quién eres

```bash
source scripts/entorno.sh
aws sts get-caller-identity
AWS_PROFILE=nas aws sts get-caller-identity --query Arn --output text
```

```
{
    "UserId": "iqggc409ahgc7a46pwv0",
    "Account": "111122223333",
    "Arn": "arn:aws:iam::111122223333:user/admin"
}
arn:aws:iam::111122223333:user/nas-backup
```

`sts get-caller-identity` es el `whoami` de AWS y lo primero que hay que lanzar cuando algo da `AccessDenied`: la mitad de las veces el problema es que no eres quien crees. El lab tiene dos perfiles en `/tmp/lab-iam/credentials` y se cambia de uno a otro con `AWS_PROFILE`.

Ojo con una trampa que pasa mucho: si en tu shell hay `AWS_ACCESS_KEY_ID` y `AWS_SECRET_ACCESS_KEY` exportadas, aws-cli las usa antes que cualquier perfil. Por eso `entorno.sh` hace `unset` de esas variables. Es un fallo muy habitual, y el síntoma es un `InvalidAccessKeyId` que no tiene sentido mirando el fichero de credenciales.

`--query` usa JMESPath para quedarse con un campo de la respuesta, y `--output text` quita las comillas. Se usan en todo el lab.

### 4. Leer la política actual

```bash
aws iam get-user-policy --user-name nas-backup --policy-name CopiasNAS --query PolicyDocument
```

```
{
    "Version": "2012-10-17",
    "Statement": [
        {
            "Sid": "CopiasNAS",
            "Effect": "Allow",
            "Action": "s3:*",
            "Resource": "*"
        },
        {
            "Sid": "DiagnosticoPermisos",
            "Effect": "Allow",
            "Action": [
                "iam:Get*",
                "iam:List*"
            ],
            "Resource": "*"
        }
    ]
}
```

Una política es una lista de sentencias. Cada una dice si permite o deniega (`Effect`), qué llamadas a la API (`Action`) y sobre qué recursos (`Resource`, en formato ARN). `Sid` es solo una etiqueta. `Version` siempre es `2012-10-17`: no es una fecha que haya que actualizar, es la versión del lenguaje de políticas.

Como regla de evaluación: todo está denegado salvo que algo lo permita, y un `Deny` explícito gana siempre a cualquier `Allow`.

Leída en voz alta, la primera sentencia dice "cualquier acción de S3 sobre cualquier recurso de la cuenta". Es una política inline (va pegada al usuario). En la vida real te la encontrarás igual de a menudo como política gestionada adjunta; para revisarla da igual.

### 5. Ponerse en el lugar de quien roba las claves

```bash
export AWS_PROFILE=nas
aws s3 ls
aws s3 cp s3://gestoria-facturas/2026/F-2026-0412.pdf -
aws iam list-users --query "Users[].UserName" --output text
aws iam list-access-keys --user-name admin --query "AccessKeyMetadata[].[UserName,Status]" --output text
export AWS_PROFILE=admin
```

```
2026-12-17 15:56:32 gestoria-copias-nas
2026-12-17 15:56:32 gestoria-facturas
Factura F-2026-0412 - Cliente Ejemplo S.L. - 1.250,00 EUR (dato ficticio)
admin	nas-backup
admin	Active
```

Con las claves de un aparato que solo debería subir copias se pueden listar todos los buckets, leer las facturas de los clientes (la `-` del final de `s3 cp` saca el fichero por pantalla) y hacer un mapa de la cuenta: qué usuarios hay y que `admin` tiene claves activas, o sea, el siguiente objetivo. Esto último es lo que dan `iam:List*` y `iam:Get*`.

Esto es lo que hay que contar a dirección, y conviene enseñarlo así, con los comandos, en vez de decir "la política es demasiado permisiva".

### 6. Revisión estática de la política

Antes de probar nada contra la cuenta se puede revisar el JSON:

```bash
python3 scripts/revisar_politica.py politicas/nas-backup-actual.json
```

```
[CRITICO] CopiasNAS: "s3:*": todas las acciones del servicio
[ALTO   ] CopiasNAS: Resource "*": vale para todos los recursos de la cuenta
[ALTO   ] DiagnosticoPermisos: Resource "*": vale para todos los recursos de la cuenta
[MEDIO  ] DiagnosticoPermisos: "iam:get*": comodin parcial, revisa que acciones incluye
[MEDIO  ] DiagnosticoPermisos: "iam:list*": comodin parcial, revisa que acciones incluye

5 hallazgos, 3 de nivel ALTO o CRITICO
```

El script busca lo de siempre: `"*"` en acciones o recursos, `NotAction` y `NotResource` (que permiten "todo menos" y casi nunca hacen lo que su autor cree), y una lista corta de acciones que por sí solas dan para escalar privilegios o destruir datos, como `iam:PassRole` o `s3:PutBucketPolicy`. Sale con código 1 si hay algo ALTO o CRITICO, así que se puede meter en un pipeline para que no se aplique una política así sin que alguien lo mire.

En una cuenta real la herramienta oficial para esto es IAM Access Analyzer (`aws accessanalyzer validate-policy`), que hace bastante más. moto no la emula, por eso aquí va un script propio.

### 7. Probar qué puede hacer el NAS

```bash
./scripts/comprobar_permisos.sh
```

```
Identidad: arn:aws:iam::111122223333:user/nas-backup

subir copia a nas01/                           PERMITIDO  (esperado PERMITIDO)
listar copias del NAS                          PERMITIDO  (esperado PERMITIDO)
subir fuera de nas01/                          PERMITIDO  (esperado DENEGADO)  <- sobra
descargar una copia                            PERMITIDO  (esperado DENEGADO)  <- sobra
borrar una copia                               PERMITIDO  (esperado DENEGADO)  <- sobra
listar todos los buckets                       PERMITIDO  (esperado DENEGADO)  <- sobra
leer facturas                                  PERMITIDO  (esperado DENEGADO)  <- sobra
cambiar la politica del bucket                 PERMITIDO  (esperado DENEGADO)  <- sobra
listar usuarios IAM                            PERMITIDO  (esperado DENEGADO)  <- sobra

permisos que sobran: 7   permisos que faltan: 0
```

La columna "esperado" es lo que debería salir con la política que vas a escribir. Antes de escribir una política, apunta qué tiene que poder hacer y qué no, y pruébalo las dos veces: si solo compruebas que lo legítimo funciona, una política con `s3:*` pasa la prueba.

Ojo: el script ha hecho las operaciones de verdad. La de "cambiar la política del bucket" ha dejado `gestoria-copias-nas` abierto a internet:

```bash
aws s3api get-bucket-policy --bucket gestoria-copias-nas --query Policy --output text
aws s3api delete-bucket-policy --bucket gestoria-copias-nas
```

```
{"Version":"2012-10-17","Statement":[{"Effect":"Allow","Principal":"*","Action":"s3:GetObject","Resource":"arn:aws:s3:::gestoria-copias-nas/*"}]}
```

`"Principal": "*"` con `s3:GetObject` significa que cualquiera puede descargar las copias sin autenticarse. Es exactamente lo que haría un atacante para sacar los datos sin dejar más rastro que una llamada. Bórrala con el segundo comando, que no devuelve nada si va bien. En una cuenta real, Block Public Access a nivel de cuenta habría frenado esto; es lo primero que se activa en una cuenta nueva.

### 8. Escribir la política mínima

Lo que el NAS necesita de verdad es subir ficheros a `nas01/` y, para que el software de copias pueda ver qué hay subido y no repetir, listar el bucket. Nada más:

```json
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Sid": "ListarCopiasDelNAS",
      "Effect": "Allow",
      "Action": "s3:ListBucket",
      "Resource": "arn:aws:s3:::gestoria-copias-nas"
    },
    {
      "Sid": "SubirCopiasDelNAS",
      "Effect": "Allow",
      "Action": "s3:PutObject",
      "Resource": "arn:aws:s3:::gestoria-copias-nas/nas01/*"
    }
  ]
}
```

Está en `politicas/nas-backup-minima.json`. Cada acción de S3 se aplica a un tipo de recurso concreto, y aquí es donde se equivoca casi todo el mundo la primera vez. `ListBucket` es una operación sobre el bucket, así que su recurso es el ARN del bucket a secas. `PutObject` es una operación sobre un objeto, así que su recurso es `bucket/clave`, y con `nas01/*` se limita a esa carpeta. Si los cruzas, la política es válida y se aplica sin error, pero no permite nada: el `AccessDenied` aparece después, cuando el NAS intenta subir.

Lo que no está es tan importante como lo que está: ni `GetObject` (el NAS no lee sus copias), ni `DeleteObject`, ni nada de IAM, ni `ListAllMyBuckets`.

Antes de aplicarla, la revisión estática:

```bash
python3 scripts/revisar_politica.py politicas/nas-backup-minima.json
```

```
sin hallazgos

0 hallazgos, 0 de nivel ALTO o CRITICO
```

### 9. Aplicarla y volver a probar

```bash
aws iam put-user-policy --user-name nas-backup --policy-name CopiasNAS \
    --policy-document file://politicas/nas-backup-minima.json
./scripts/comprobar_permisos.sh
```

```
Identidad: arn:aws:iam::111122223333:user/nas-backup

subir copia a nas01/                           PERMITIDO  (esperado PERMITIDO)
listar copias del NAS                          PERMITIDO  (esperado PERMITIDO)
subir fuera de nas01/                          DENEGADO   (esperado DENEGADO)
descargar una copia                            DENEGADO   (esperado DENEGADO)
borrar una copia                               DENEGADO   (esperado DENEGADO)
listar todos los buckets                       DENEGADO   (esperado DENEGADO)
leer facturas                                  DENEGADO   (esperado DENEGADO)
cambiar la politica del bucket                 DENEGADO   (esperado DENEGADO)
listar usuarios IAM                            DENEGADO   (esperado DENEGADO)

permisos que sobran: 0   permisos que faltan: 0
```

`put-user-policy` con el mismo nombre de política sustituye la anterior, no la suma. `file://` le dice a aws-cli que lea el JSON de un fichero; sin el prefijo intentaría interpretar la ruta como si fuera el JSON.

En AWS de verdad un cambio de IAM puede tardar unos segundos en aplicarse en todas partes (es consistencia eventual). Si una prueba justo después del cambio da un resultado raro, espera un poco antes de ponerte a buscar el fallo. En moto el cambio es inmediato.

### 10. El hueco que queda: sobrescribir

La política mínima no deja borrar, pero sí subir, y subir un fichero con el mismo nombre que otro lo sustituye. Un ransomware que controle el NAS puede cifrar las copias "subiéndolas de nuevo":

```bash
echo "CIFRADO-POR-RANSOMWARE (simulado)" > /tmp/falsa.bin
AWS_PROFILE=nas aws s3 cp --only-show-errors /tmp/falsa.bin s3://gestoria-copias-nas/nas01/2026-12-14/copia.tar.zst
aws s3 cp s3://gestoria-copias-nas/nas01/2026-12-14/copia.tar.zst -
```

```
CIFRADO-POR-RANSOMWARE (simulado)
```

La copia del día 14 se ha perdido, y no hay manera de evitarlo con IAM: subir y sobrescribir son la misma acción. La defensa está en el bucket, con el versionado activado. Con versionado, cada subida crea una versión nueva y la anterior se queda:

```bash
aws s3api put-bucket-versioning --bucket gestoria-copias-nas --versioning-configuration Status=Enabled
aws s3api get-bucket-versioning --bucket gestoria-copias-nas
AWS_PROFILE=nas aws s3 cp --only-show-errors /tmp/falsa.bin s3://gestoria-copias-nas/nas01/2026-12-15/copia.tar.zst
aws s3api list-object-versions --bucket gestoria-copias-nas --prefix nas01/2026-12-15/ \
    --query 'Versions[].[VersionId,IsLatest,Size]' --output table
```

```
{
    "Status": "Enabled"
}
---------------------------------------------------------
|                  ListObjectVersions                   |
+---------------------------------------+--------+------+
|  2e2bdf5c-7362-4fb1-87f5-61b905e81b0b |  True  |  34  |
|  null                                 |  False |  61  |
+---------------------------------------+--------+------+
```

La versión buena sigue ahí (61 bytes). Su identificador es `null` porque el fichero se subió antes de activar el versionado; las versiones nuevas sí tienen un ID. ¿Y si el atacante intenta borrar esa versión?

```bash
AWS_PROFILE=nas aws s3api delete-object --bucket gestoria-copias-nas \
    --key nas01/2026-12-15/copia.tar.zst --version-id null
```

```
An error occurred (AccessDenied) when calling the DeleteObject operation: Access Denied
```

Borrar una versión concreta necesita `s3:DeleteObjectVersion`, y el NAS no lo tiene. Recuperarla es cosa del administrador:

```bash
aws s3api get-object --bucket gestoria-copias-nas --key nas01/2026-12-15/copia.tar.zst \
    --version-id null /tmp/recuperada.tar.zst --query ContentLength
aws s3 cp --only-show-errors /tmp/recuperada.tar.zst s3://gestoria-copias-nas/nas01/2026-12-15/copia.tar.zst
aws s3 cp s3://gestoria-copias-nas/nas01/2026-12-15/copia.tar.zst -
```

```
61
copia nocturna del NAS del 2026-12-15 (contenido de ejemplo)
```

Al volver a subirla pasa a ser la versión actual y la cifrada queda como una versión antigua más. El versionado tiene un coste: guardas todas las versiones y pagas por todas. Por eso se combina con una regla de ciclo de vida que borra las versiones antiguas pasados unos días (más en los retos).

## Retos

1. `ListBucket` permite listar todo el bucket, no solo `nas01/`. Añade a esa sentencia una condición `StringLike` sobre `s3:prefix` con `nas01/*`. Ojo: moto no evalúa todas las condiciones de IAM igual que AWS. Si en el emulador no ves diferencia, compruébalo en una cuenta real.
2. La gestoría tiene IP fija (pongamos `203.0.113.10`). Añade a las dos sentencias una condición `IpAddress` sobre `aws:SourceIp` para que las claves solo funcionen desde la oficina. Piensa qué pasa el día que cambie la IP.
3. Escribe la regla de ciclo de vida (`put-bucket-lifecycle-configuration`) que borre las versiones antiguas a los 30 días y pase las copias de más de 90 días a una clase de almacenamiento más barata.
4. Busca qué es S3 Object Lock en modo compliance y por qué protege incluso contra alguien con las claves de administrador.
5. Mete `revisar_politica.py` en un workflow de GitHub Actions que revise todos los `.json` de `politicas/` en cada push.

## Problemas típicos

| Síntoma | Causa probable |
|---|---|
| `InvalidAccessKeyId` o `InvalidClientTokenId` con todos los comandos | Hay claves en variables de entorno que pisan el perfil. Vuelve a hacer `source scripts/entorno.sh`. |
| `InvalidAccessKeyId` justo al arrancar, en `CreateBucket` | Algo hizo una petición al emulador antes que el script y se gastó una de las tres peticiones sin control. Para el emulador y vuelve a arrancarlo. |
| `ya hay algo escuchando en el puerto 5000` | Un emulador de antes, u otro programa (en macOS, AirPlay usa el 5000). Para el emulador, o cambia `PUERTO` en los scripts. |
| Los comandos van a AWS de verdad y piden región o credenciales | botocore antiguo que no conoce `AWS_ENDPOINT_URL`. Actualiza aws-cli. |
| `AccessDenied` con la política mínima al subir | Comprueba que el destino está dentro de `nas01/` y que no has cruzado los ARN del bucket y del objeto. |

## Hacerlo en una cuenta real de AWS (opcional)

IAM no se cobra. S3 cobra por almacenamiento y por peticiones, pero con unos pocos ficheros de texto el coste es de céntimos o nulo. Desde julio de 2025 las cuentas nuevas funcionan con créditos en lugar de la antigua capa gratuita de 12 meses; mira en la consola de facturación qué plan tiene la tuya antes de empezar y activa una alerta de presupuesto (AWS Budgets) de 1 USD, que no cuesta nada.

Los pasos son los mismos quitando `source scripts/entorno.sh` y usando un perfil tuyo de administración. Cambia el nombre de los buckets (en S3 son únicos en todo el mundo, añádeles un sufijo). En una cuenta real tienes además dos herramientas que el emulador no tiene: `aws iam simulate-principal-policy`, que te dice si una acción estaría permitida sin ejecutarla, y `aws accessanalyzer validate-policy`.

Al terminar, borra todo. Lo único que puede costar dinero son los buckets:

```bash
aws s3 rb s3://TU-BUCKET-copias --force     # con versionado, borra antes todas las versiones
aws s3 rb s3://TU-BUCKET-facturas --force
aws iam delete-access-key --user-name nas-backup --access-key-id LA_CLAVE
aws iam delete-user-policy --user-name nas-backup --policy-name CopiasNAS
aws iam delete-user --user-name nas-backup
```

Con el versionado activado, `rb --force` no borra las versiones antiguas y el bucket no se elimina. Lo más rápido es vaciarlo desde la consola, con el botón "Vaciar", que sí borra todas las versiones. (Salida orientativa: estos comandos no se han lanzado contra una cuenta real al preparar el lab.)

## Limpiar

```bash
./scripts/parar_emulador.sh
```

```
moto parado
borrado /tmp/lab-iam
```

Al parar moto desaparece todo, porque lo guarda en memoria. Si abriste una shell nueva con `source scripts/entorno.sh`, ciérrala o haz `unset AWS_ENDPOINT_URL AWS_PROFILE AWS_SHARED_CREDENTIALS_FILE AWS_CONFIG_FILE` para que tus siguientes comandos de aws-cli no intenten hablar con un emulador que ya no existe.
