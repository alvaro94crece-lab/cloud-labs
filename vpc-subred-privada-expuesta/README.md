# La subred privada que no era privada: rutas, security groups y NACL en una VPC

Una clínica tiene su base de datos en AWS "en la subred privada" y aun así recibe intentos de conexión desde internet. Hay que averiguar por qué, cerrarlo sin cortar la aplicación y dejar la red de forma que no vuelva a pasar. Se hace entero con un emulador, sin cuenta de AWS.

En AWS una subred no es privada porque se llame `privada`. Lo es porque su tabla de rutas no tiene salida al internet gateway, y ese dato no se ve mirando el nombre ni la subred: hay que ir a buscarlo.

Nivel: básico-intermedio. Conviene saber qué es una máscara de red y una ruta por defecto. Si no has usado aws-cli, haz antes [iam-minimo-privilegio-s3](../iam-minimo-privilegio-s3/README.md).

## El escenario

Clínica Ejemplo (ficticia) tiene una aplicación de citas en una VPC con tres máquinas:

```
                         internet
                            |
                     internet gateway
                            |
  VPC clinica 10.20.0.0/16  |
  +-------------------------+------------------------------+
  |  zona a                      zona b                    |
  |                                                        |
  |  publica-a 10.20.0.0/24      publica-b 10.20.1.0/24    |
  |    web01 10.20.0.10                                    |
  |                                                        |
  |  privada-a 10.20.10.0/24     privada-b 10.20.11.0/24   |
  |    app01 10.20.10.10           bd01 10.20.11.10        |
  +--------------------------------------------------------+
```

`web01` recibe a los pacientes por HTTPS, pasa las peticiones a `app01` (puerto 8080) y esta guarda los datos en `bd01` (PostgreSQL, 5432). La subred `privada-b` se añadió unos meses después que el resto.

Llegan dos avisos el mismo día. En el log de PostgreSQL hay intentos de login desde direcciones de internet, y además `app01` no consigue descargar actualizaciones. Preguntas a responder (en [SOLUCION.md](SOLUCION.md), después de intentarlo):

1. ¿Qué tres cosas tienen que cumplirse a la vez para que se llegue a `bd01` desde fuera? ¿Cuál es el error de origen?
2. ¿Por qué quitar la ruta por defecto de la tabla principal si ya no la usa ninguna subred?
3. ¿Por qué el NAT gateway va en la subred pública, si es para las privadas?
4. En el paso 10 el puerto 5432 está permitido y la conexión no funciona. ¿Por qué con el security group no pasaba?
5. Si fueran datos de pacientes de verdad, ¿basta con cerrar el acceso?

## Requisitos

- Linux o WSL con Bash y Python 3.9 o superior.
- moto (emulador), aws-cli y boto3 (moto ya lo instala):

```bash
python3 -m venv ~/venv-lab && source ~/venv-lab/bin/activate
pip install 'moto[server]' awscli
```

¿Cuenta real? No hace falta. Hay que tener claro qué se prueba y qué no: moto guarda la configuración de red igual que AWS y responde a las mismas llamadas, pero no mueve paquetes. No vas a poder hacer ping a `web01`. Para saber si algo llega o no, el lab trae un script que lee la configuración y sigue el camino del paquete, que es como trabaja VPC Reachability Analyzer en AWS.

## Qué hay en la carpeta

| Fichero | Para qué |
|---|---|
| `scripts/arrancar_emulador.sh` | Arranca moto en el puerto 5001 y crea la VPC con sus fallos. No lo leas hasta el final si quieres investigar sin pistas. |
| `scripts/entorno.sh` | Variables para aws-cli y la función `recurso`, que da el ID de un recurso a partir de su nombre. |
| `scripts/alcance.py` | Dice si un origen llega a un destino y en qué capa se corta. |
| `scripts/parar_emulador.sh` | Para moto y borra `/tmp/lab-vpc`. |
| `plantilla/vpc.yaml` | La red ya corregida en CloudFormation (paso 11). |

## Pasos

Todo se lanza desde la carpeta del lab y en la misma terminal, porque algunos pasos guardan IDs en variables. Los IDs (`vpc-...`, `subnet-...`) son aleatorios: los tuyos serán otros.

### 1. Arrancar y cargar el entorno

```bash
./scripts/arrancar_emulador.sh
source scripts/entorno.sh
recurso subnet privada-b
```

```
emulador listo en http://127.0.0.1:5001 (cuenta 111122223333, region eu-south-2)
VPC clinica (10.20.0.0/16) con web01, app01 y bd01
carga el entorno con: source scripts/entorno.sh
subnet-dd84f7579b0b906c2
```

`AWS_ENDPOINT_URL` es lo que manda las peticiones al emulador en vez de a AWS. Como en AWS casi todo se pide por ID y los ID no hay quien los recuerde, `entorno.sh` define una función `recurso TIPO NOMBRE` que hace un `describe-tags` buscando la etiqueta `Name`. Por dentro es una sola llamada; ábrela y mírala.

### 2. Inventario: qué subredes hay y qué máquinas

```bash
aws ec2 describe-subnets --filters "Name=vpc-id,Values=$(recurso vpc clinica)" \
    --query 'Subnets[].[Tags[0].Value,CidrBlock,AvailabilityZone,MapPublicIpOnLaunch]' --output table
aws ec2 describe-instances \
    --query 'Reservations[].Instances[].[Tags[0].Value,PrivateIpAddress,PublicIpAddress!=`null`,SecurityGroups[0].GroupName]' \
    --output table
```

```
--------------------------------------------------------
|                    DescribeSubnets                   |
+-----------+-----------------+---------------+--------+
|  publica-a|  10.20.0.0/24   |  eu-south-2a  |  True  |
|  privada-a|  10.20.10.0/24  |  eu-south-2a  |  False |
|  publica-b|  10.20.1.0/24   |  eu-south-2b  |  True  |
|  privada-b|  10.20.11.0/24  |  eu-south-2b  |  True  |
+-----------+-----------------+---------------+--------+
---------------------------------------------
|             DescribeInstances             |
+-------+---------------+--------+----------+
|  web01|  10.20.0.10   |  True  |  sg-web  |
|  app01|  10.20.10.10  |  False |  sg-app  |
|  bd01 |  10.20.11.10  |  True  |  sg-bd   |
+-------+---------------+--------+----------+
```

`--filters` filtra en el servidor (solo esta VPC; en cada región hay otra por defecto que aquí estorba) y `--query` elige campos en tu máquina. La última columna de la primera tabla es `MapPublicIpOnLaunch`: si está a `True`, toda máquina que se lance en esa subred recibe una IP pública sin pedirla. En `privada-b` está a `True`, y por eso `bd01` tiene una, que es lo que dice la tercera columna de la segunda tabla (`` PublicIpAddress!=`null` `` devuelve verdadero si el campo existe).

Una base de datos con IP pública ya es motivo para parar y mirar, pero por sí sola no la hace accesible.

### 3. Buscar la tabla de rutas de `privada-b`

```bash
aws ec2 describe-route-tables \
    --filters "Name=association.subnet-id,Values=$(recurso subnet privada-b)" \
    --query 'RouteTables[].RouteTableId'
```

```
[]
```

No devuelve nada, y aquí es donde mucha gente se queda pensando que se ha equivocado en el comando. El resultado es correcto: `privada-b` no está asociada a ninguna tabla. Cuando pasa eso, AWS le aplica la tabla principal (main) de la VPC, sin avisar. Mírala:

```bash
aws ec2 describe-route-tables \
    --filters "Name=vpc-id,Values=$(recurso vpc clinica)" "Name=association.main,Values=true" \
    --query 'RouteTables[].Routes[].[DestinationCidrBlock,GatewayId,State]' --output table
```

```
-----------------------------------------------------
|                DescribeRouteTables                |
+---------------+-------------------------+---------+
|  10.20.0.0/16 |  local                  |  active |
|  0.0.0.0/0    |  igw-7eac1022699dbf8a2  |  active |
+---------------+-------------------------+---------+
```

Ahí está el problema. Quien montó la red puso la ruta a internet en la tabla principal, con lo que las subredes públicas funcionaron sin asociar nada. A `privada-a` sí se le hizo su tabla. Cuando meses después se creó `privada-b`, nadie se acordó, y heredó la salida (y la entrada) a internet. La ruta `local` está siempre, no se puede quitar, y es la que permite que todas las subredes de la VPC se vean entre ellas.

### 4. Seguir el camino del paquete

Falta el security group de la base de datos:

```bash
aws ec2 describe-security-groups --group-ids "$(recurso security-group sg-bd)" \
    --query 'SecurityGroups[].IpPermissions[].[FromPort,ToPort,IpRanges[].CidrIp,UserIdGroupPairs[].GroupId]'
python3 scripts/alcance.py internet bd01 5432
```

```
[
    [
        5432,
        5432,
        [
            "0.0.0.0/0"
        ],
        [
            "sg-45d5d12fe1e99bffe"
        ]
    ]
]
internet -> bd01:5432/tcp
  [pasa]  IP publica   bd01 tiene IP publica
  [pasa]  ruta         rt-principal (por defecto, la subred no tiene ninguna asociada): 0.0.0.0/0 -> igw
  [pasa]  NACL entrada NACL por defecto
  [pasa]  SG entrada   sg-bd permite 0.0.0.0/0
  [pasa]  NACL vuelta  NACL por defecto
resultado: LLEGA
```

El security group tiene dos orígenes: otro grupo (`sg-app`, lo correcto) y `0.0.0.0/0`, la típica regla puesta para una prueba. `alcance.py` junta todo y recorre las capas en orden: IP pública, ruta, NACL, security group y la vuelta. Para que algo no llegue basta con que corte una; aquí no corta ninguna.

Ahora todos los flujos de golpe, comparados con lo que debería pasar:

```bash
python3 scripts/alcance.py --matriz
```

```
internet -> web01      443  LLEGA     (deberia: LLEGA)
internet -> web01       22  LLEGA     (deberia: no llega)  <- mal
oficina  -> web01       22  LLEGA     (deberia: LLEGA)
internet -> app01     8080  no llega  (deberia: no llega)
internet -> bd01      5432  LLEGA     (deberia: no llega)  <- mal
web01    -> app01     8080  LLEGA     (deberia: LLEGA)
web01    -> bd01      5432  LLEGA     (deberia: no llega)  <- mal
app01    -> bd01      5432  LLEGA     (deberia: LLEGA)
app01    -> internet   443  no llega  (deberia: LLEGA)  <- mal
bd01     -> internet   443  LLEGA     (deberia: no llega)  <- mal

flujos que no cuadran: 5
```

Escribir esta matriz antes de tocar nada es la parte más útil del lab. Es la lista de comprobaciones para después de cada cambio, y sirve tanto para ver que has cerrado lo que sobraba como para ver que no has roto lo que funcionaba.

### 5. Contener: quitar la regla abierta

Lo primero es lo que corta el acceso antes y con menos riesgo:

```bash
aws ec2 revoke-security-group-ingress --group-id "$(recurso security-group sg-bd)" \
    --protocol tcp --port 5432 --cidr 0.0.0.0/0
python3 scripts/alcance.py internet bd01 5432
```

```
{
    "Return": true
}
internet -> bd01:5432/tcp
  [pasa]  IP publica   bd01 tiene IP publica
  [pasa]  ruta         rt-principal (por defecto, la subred no tiene ninguna asociada): 0.0.0.0/0 -> igw
  [pasa]  NACL entrada NACL por defecto
  [CORTA] SG entrada   sg-bd, ninguna regla encaja
  [pasa]  NACL vuelta  NACL por defecto
resultado: no llega
```

La aplicación sigue funcionando porque entra por la otra regla, la que apunta a `sg-app`. Ojo: en AWS, quitar una regla no siempre corta las conexiones que ya estaban abiertas. Si hubiera una sesión sospechosa en marcha, habría que cerrarla en PostgreSQL.

Se podría dejar aquí, y es lo que se hace muchas veces. Pero queda una sola capa protegiendo la base de datos, y es una capa que cualquiera vuelve a abrir "un momento" para una prueba.

### 6. Corregir el origen: la tabla de rutas

```bash
aws ec2 associate-route-table --subnet-id "$(recurso subnet privada-b)" \
    --route-table-id "$(recurso route-table rt-privada)" --query AssociationState.State --output text
aws ec2 modify-subnet-attribute --subnet-id "$(recurso subnet privada-b)" --no-map-public-ip-on-launch
python3 scripts/alcance.py internet bd01 5432
```

```
associated
internet -> bd01:5432/tcp
  [pasa]  IP publica   bd01 tiene IP publica
  [CORTA] ruta         rt-privada (asociada): 0.0.0.0/0 -> sin ruta
  [pasa]  NACL entrada NACL por defecto
  [CORTA] SG entrada   sg-bd, ninguna regla encaja
  [pasa]  NACL vuelta  NACL por defecto
resultado: no llega
```

Ahora cortan dos capas. `bd01` conserva su IP pública, porque `MapPublicIpOnLaunch` solo afecta a las máquinas que se lancen a partir de ahora. Sin ruta al internet gateway esa IP no sirve para nada, aunque en una cuenta real se sigue pagando, así que conviene quitarla (en la consola, en la interfaz de red de la instancia, o relanzando la máquina).

### 7. Que la próxima subred olvidada nazca cerrada

El fallo volvería a ocurrir con la siguiente subred que alguien cree. Se arregla dejando la tabla principal sin salida a internet y dando a las públicas una tabla propia:

```bash
rt=$(aws ec2 create-route-table --vpc-id "$(recurso vpc clinica)" \
    --tag-specifications 'ResourceType=route-table,Tags=[{Key=Name,Value=rt-publica}]' \
    --query RouteTable.RouteTableId --output text)
aws ec2 create-route --route-table-id "$rt" --destination-cidr-block 0.0.0.0/0 \
    --gateway-id "$(recurso internet-gateway igw-clinica)"
for s in publica-a publica-b; do
    aws ec2 associate-route-table --route-table-id "$rt" --subnet-id "$(recurso subnet "$s")" \
        --query AssociationState.State --output text
done
aws ec2 delete-route --route-table-id "$(recurso route-table rt-principal)" \
    --destination-cidr-block 0.0.0.0/0
aws ec2 describe-route-tables --filters "Name=vpc-id,Values=$(recurso vpc clinica)" \
    --query 'RouteTables[].[Tags[0].Value,length(Associations[?SubnetId]),Routes[].DestinationCidrBlock|join(`", "`,@)]' \
    --output table
```

```
{
    "Return": true
}
associated
associated
--------------------------------------------------
|               DescribeRouteTables              |
+---------------+----+---------------------------+
|  rt-principal |  0 |  10.20.0.0/16             |
|  rt-privada   |  2 |  10.20.0.0/16             |
|  rt-publica   |  2 |  10.20.0.0/16, 0.0.0.0/0  |
+---------------+----+---------------------------+
```

El orden importa. Si borras la ruta de la tabla principal antes de asociar las subredes públicas a la nueva, la web se cae durante ese rato. La segunda columna es el número de subredes asociadas: la principal se queda a cero, con solo la ruta local. A partir de ahora, hacer pública una subred exige asociarla a propósito a `rt-publica`.

### 8. SSH solo desde la oficina

```bash
aws ec2 revoke-security-group-ingress --group-id "$(recurso security-group sg-web)" \
    --protocol tcp --port 22 --cidr 0.0.0.0/0
aws ec2 authorize-security-group-ingress --group-id "$(recurso security-group sg-web)" \
    --protocol tcp --port 22 --cidr 203.0.113.10/32 --query Return
python3 scripts/alcance.py --matriz
```

```
{
    "Return": true
}
true
internet -> web01      443  LLEGA     (deberia: LLEGA)
internet -> web01       22  no llega  (deberia: no llega)
oficina  -> web01       22  LLEGA     (deberia: LLEGA)
internet -> app01     8080  no llega  (deberia: no llega)
internet -> bd01      5432  no llega  (deberia: no llega)
web01    -> app01     8080  LLEGA     (deberia: LLEGA)
web01    -> bd01      5432  no llega  (deberia: no llega)
app01    -> bd01      5432  LLEGA     (deberia: LLEGA)
app01    -> internet   443  no llega  (deberia: LLEGA)  <- mal
bd01     -> internet   443  no llega  (deberia: no llega)

flujos que no cuadran: 1
```

`/32` es una sola dirección, la de la oficina. Si la sesión por la que haces el cambio es SSH, añade primero la regla nueva y quita después la vieja, o te quedas fuera. En un entorno moderno se usaría Session Manager, que no necesita ningún puerto de entrada abierto.

Queda el segundo aviso, el de las actualizaciones de `app01`.

### 9. Salida a internet para la aplicación con un NAT gateway

`app01` no tiene IP pública ni debe tenerla. Un NAT gateway le deja abrir conexiones hacia fuera sin que nadie pueda abrirlas hacia dentro:

```bash
eip=$(aws ec2 allocate-address --domain vpc --query AllocationId --output text)
nat=$(aws ec2 create-nat-gateway --subnet-id "$(recurso subnet publica-a)" \
    --allocation-id "$eip" --query NatGateway.NatGatewayId --output text)
aws ec2 wait nat-gateway-available --nat-gateway-ids "$nat"
aws ec2 create-route --route-table-id "$(recurso route-table rt-privada)" \
    --destination-cidr-block 0.0.0.0/0 --nat-gateway-id "$nat" --query Return
python3 scripts/alcance.py --matriz | tail -4
```

```
true
app01    -> internet   443  LLEGA     (deberia: LLEGA)
bd01     -> internet   443  LLEGA     (deberia: no llega)  <- mal

flujos que no cuadran: 1
```

El NAT necesita una IP pública fija (Elastic IP) y se coloca en una subred pública, porque es él quien sale por el internet gateway. `wait` se queda esperando hasta que está disponible; en AWS tarda un par de minutos y si creas la ruta antes falla.

`app01` ya sale, pero la matriz avisa de un efecto que es fácil pasar por alto: `bd01` comparte tabla con `app01` y ahora también tiene salida. Nadie puede entrar por ahí, pero una base de datos comprometida podría mandar los datos fuera. Como las rutas van por tabla y no por máquina, la base de datos necesita la suya:

```bash
rtbd=$(aws ec2 create-route-table --vpc-id "$(recurso vpc clinica)" \
    --tag-specifications 'ResourceType=route-table,Tags=[{Key=Name,Value=rt-bd}]' \
    --query RouteTable.RouteTableId --output text)
asoc=$(aws ec2 describe-route-tables \
    --query "RouteTables[].Associations[?SubnetId=='$(recurso subnet privada-b)'][].RouteTableAssociationId" \
    --output text)
aws ec2 replace-route-table-association --association-id "$asoc" --route-table-id "$rtbd" \
    --query AssociationState.State --output text
python3 scripts/alcance.py --matriz | tail -4
```

```
associated
app01    -> internet   443  LLEGA     (deberia: LLEGA)
bd01     -> internet   443  no llega  (deberia: no llega)

flujos que no cuadran: 0
```

Una subred solo puede tener una tabla, así que no se asocia otra, se sustituye la asociación (`replace-route-table-association` pide el ID de la asociación, no el de la subred). Este reparto en tres niveles, pública, aplicación y datos, es el que verás en casi todos los diseños de referencia.

### 10. La NACL que rompe la aplicación

Alguien propone añadir una NACL en la subred de datos que solo deje pasar el 5432 desde la aplicación. La idea es razonable. Se hace así:

```bash
acl=$(aws ec2 create-network-acl --vpc-id "$(recurso vpc clinica)" \
    --tag-specifications 'ResourceType=network-acl,Tags=[{Key=Name,Value=nacl-bd}]' \
    --query NetworkAcl.NetworkAclId --output text)
aws ec2 create-network-acl-entry --network-acl-id "$acl" --ingress --rule-number 100 \
    --protocol tcp --port-range From=5432,To=5432 --cidr-block 10.20.10.0/24 --rule-action allow
asoc=$(aws ec2 describe-network-acls \
    --query "NetworkAcls[].Associations[?SubnetId=='$(recurso subnet privada-b)'][].NetworkAclAssociationId" \
    --output text)
aws ec2 replace-network-acl-association --association-id "$asoc" --network-acl-id "$acl" > /dev/null
python3 scripts/alcance.py app01 bd01 5432
```

```
app01 -> bd01:5432/tcp
  [pasa]  SG salida    sg-app permite 0.0.0.0/0
  [pasa]  NACL salida  NACL por defecto
  [pasa]  NACL entrada nacl-bd
  [pasa]  SG entrada   sg-bd permite a sg-app
  [CORTA] NACL vuelta  nacl-bd, ninguna regla permite el puerto 1024
  [pasa]  NACL vuelta  NACL por defecto
resultado: no llega
```

La petición entra y la respuesta no puede salir. Un security group tiene estado: si dejó entrar la conexión, deja salir la respuesta sin mirar las reglas de salida. Una NACL no recuerda nada y evalúa cada paquete por separado. La respuesta de PostgreSQL sale del 5432 hacia el puerto que haya elegido el cliente, uno alto y al azar, y la NACL nueva no tiene ninguna regla de salida. En la vida real esto se ve como un timeout, no como un "connection refused", y es de las averías que más tiempo hacen perder.

```bash
aws ec2 create-network-acl-entry --network-acl-id "$acl" --egress --rule-number 100 \
    --protocol tcp --port-range From=1024,To=65535 --cidr-block 10.20.10.0/24 --rule-action allow
python3 scripts/alcance.py app01 bd01 5432 | tail -1
python3 scripts/alcance.py --matriz | tail -1
```

```
resultado: LLEGA
flujos que no cuadran: 0
```

Se abre el rango completo 1024-65535 porque cada sistema operativo usa un tramo distinto para los puertos de cliente. Las reglas de una NACL van numeradas, se miran de menor a mayor y manda la primera que encaja; se suelen dejar huecos de 100 en 100 para poder intercalar.

### 11. La misma red, como código

Lo que has hecho a mano son más de una docena de comandos que nadie va a recordar. `plantilla/vpc.yaml` describe la red corregida (con otro rango, 10.30.0.0/16, para que no choque):

```bash
aws cloudformation deploy --stack-name red-clinica --template-file plantilla/vpc.yaml
aws ec2 describe-subnets --filters "Name=vpc-id,Values=$(recurso vpc clinica-codigo)" \
    --query 'Subnets[].[Tags[0].Value,CidrBlock,MapPublicIpOnLaunch]' --output table
```

```
Waiting for changeset to be created..
Waiting for stack create/update to complete
Successfully created/updated stack - red-clinica
------------------------------------------------
|                DescribeSubnets               |
+-------------------+-----------------+--------+
|  codigo-publica-a |  10.30.0.0/24   |  True  |
|  codigo-app-a     |  10.30.10.0/24  |  False |
|  codigo-publica-b |  10.30.1.0/24   |  True  |
|  codigo-bd-b      |  10.30.11.0/24  |  False |
+-------------------+-----------------+--------+
```

Fíjate en tres cosas del fichero. La tabla principal ni se menciona, así que se queda solo con la ruta local. Los security groups apuntan unos a otros (`SourceSecurityGroupId`) en vez de a IPs, con lo que da igual que las máquinas cambien de dirección. Y el NAT depende de un parámetro, `ConNat`, que por defecto está a `no` porque es lo que cuesta dinero.

Con la red en un fichero, un cambio como "añadir la subred privada-b" pasa por una revisión, y ahí alguien puede preguntar dónde está la asociación con su tabla.

## Retos

1. Añade una subred `privada-c` sin asociarla a ninguna tabla, lanza en ella una instancia y añade su flujo a `MATRIZ` en `alcance.py`. Comprueba que ahora sí nace cerrada.
2. Escribe un script que recorra todas las VPC y avise de las subredes sin tabla asociada y de las tablas principales con ruta a un `igw-`.
3. `app01` descarga además ficheros de S3. Busca qué es un gateway endpoint de S3 y por qué ahorra dinero frente a pasar por el NAT. Añádelo a la plantilla.
4. Si cae la zona a, `app01` pierde el NAT (y la propia máquina). Dibuja cómo sería el diseño con dos zonas completas y calcula cuántos NAT necesitas.
5. Traduce la plantilla a Terraform.

## Problemas típicos

| Síntoma | Causa probable |
|---|---|
| `ya hay algo en el puerto 5001` | Quedó un emulador de antes. `./scripts/parar_emulador.sh`, o `ss -ltnp` para ver quién es. |
| `recurso: command not found` o IDs con valor `None` | Falta `source scripts/entorno.sh` en esta terminal, o el nombre está mal escrito. |
| `Unable to locate credentials` o errores de una cuenta que no es la 111122223333 | No has cargado el entorno. Comprueba `echo $AWS_ENDPOINT_URL`. |
| `delete-stack` da `DependencyViolation` | Es una limitación de moto 5.2.7 al borrar la VPC de la plantilla. Para el emulador y listo. |
| En AWS real: timeout al conectar | Ruta, NACL o security group. Un "connection refused" significa que la red llega y es el servicio el que no escucha. |

## Hacerlo en una cuenta real (opcional)

La VPC, las subredes, las tablas de rutas, los security groups, las NACL y el internet gateway no se cobran. Lo que sí:

- El NAT gateway, por hora aunque no se use y además por GB. Cuenta con unos 0,05 USD por hora, unos 35 USD al mes si se te olvida encendido. No entra en la capa gratuita clásica. Mira el precio de tu región antes.
- Las IP públicas IPv4, 0,005 USD por hora cada una, incluidas las de las instancias.
- Las instancias, según el plan de tu cuenta.

Lo razonable es desplegar la plantilla con `ConNat=no`, mirar en la consola el "mapa de recursos" de la VPC, que dibuja qué subred va con qué tabla, y borrar. Activa antes una alerta en AWS Budgets. Con un perfil tuyo y sin cargar `entorno.sh`:

```bash
aws cloudformation deploy --stack-name red-clinica --template-file plantilla/vpc.yaml
aws cloudformation delete-stack --stack-name red-clinica
aws cloudformation wait stack-delete-complete --stack-name red-clinica
aws ec2 describe-nat-gateways --filter Name=state,Values=available --query 'NatGateways[].NatGatewayId'
aws ec2 describe-addresses --query 'Addresses[].AllocationId'
```

Los dos últimos tienen que salir vacíos: un NAT o una Elastic IP olvidados son la sorpresa más habitual en la factura. Estos comandos no se han lanzado contra una cuenta real al preparar el lab; la plantilla se ha validado con cfn-lint y desplegado en moto, con y sin NAT.

## Limpiar

```bash
./scripts/parar_emulador.sh
unset AWS_ENDPOINT_URL AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY AWS_DEFAULT_REGION
```

```
moto parado
borrado /tmp/lab-vpc
```

Todo vivía en la memoria de moto. El `unset` es para que esa terminal no siga apuntando a un emulador que ya no está.
