# La red de la asesoría, en código: VPC con OpenTofu, drift, import y estado remoto

Una asesoría quiere dejar de montar su red de AWS a mano desde la consola. En este lab se escribe la VPC con OpenTofu (la versión libre de Terraform), se despliega, se cambia, se descubre lo que alguien ha tocado a mano, se adopta un recurso que ya existía y se lleva el estado a S3 con bloqueo. Se hace entero con un emulador, sin cuenta de AWS.

Lo que se aprende aquí sirve igual para Terraform: los comandos cambian de `tofu` a `terraform` y el código es el mismo.

Nivel: intermedio. Conviene haber hecho [vpc-subred-privada-expuesta](../vpc-subred-privada-expuesta/README.md), porque la red es la misma idea (pública, aplicación y datos) y aquí no se vuelve a explicar qué hace cada tabla de rutas. Su reto 5 era justamente pasarla a Terraform.

## El escenario

Asesoría Ejemplo (ficticia, 14 personas) tiene una aplicación de gestión de clientes en AWS. La red la montó hace dos años un proveedor externo desde la consola, y nadie sabe ya por qué está como está. Ahora hay que montar una igual en otra región para pruebas, y la dirección ha pedido que a partir de ahora cualquier cambio en la red quede escrito y revisado antes de aplicarse.

Te toca escribir la red con OpenTofu. Por el camino aparecen tres situaciones que pasan en cualquier empresa:

- Un compañero toca la red desde la consola "para una prueba" cuando ya está gestionada por código.
- Hay un bucket de flow logs que creó el proveedor a mano, con logs dentro, y no se puede borrar ni recrear.
- El estado de OpenTofu tiene que dejar de estar en el portátil de quien lanza los comandos.

Preguntas a responder (en [SOLUCION.md](SOLUCION.md), después de intentarlo):

1. En el plan del paso 4 casi todo aparece como `(known after apply)`. ¿Por qué? ¿Qué es exactamente lo que guarda el estado?
2. En el paso 6 añadir una subred no toca las demás, pero cambiar el CIDR de una destruye la subred. ¿Por qué? ¿Qué habría pasado con `count` en vez de `for_each` al quitar la primera subred de la lista?
3. Después del cambio manual del paso 7, OpenTofu deshace uno de los dos cambios y el otro ni lo ve. ¿Por qué?
4. ¿Por qué importar el bucket de flow logs y no dejar que OpenTofu lo cree? ¿Qué pasa con la etiqueta que tenía?
5. ¿Por qué el estado no se sube a git? ¿Qué evita el fichero `.tflock`?

## Requisitos

- Linux o WSL con Bash y Python 3.9 o superior.
- OpenTofu 1.10 o superior (aquí se ha usado la 1.11.2). Se instala con el script oficial o con el gestor de paquetes de tu distribución; mira <https://opentofu.org/docs/intro/install/>. Con Terraform 1.10 o superior funciona igual.
- moto (emulador) y aws-cli. checkov para el paso 10:

```bash
python3 -m venv ~/venv-lab && source ~/venv-lab/bin/activate
pip install 'moto[server]' awscli checkov
```

- Que el nombre `111122223333.localhost` resuelva a 127.0.0.1. Explico por qué en el paso 8; de momento compruébalo:

```bash
getent hosts 111122223333.localhost || echo '127.0.0.1 111122223333.localhost' | sudo tee -a /etc/hosts
```

¿Cuenta real? No hace falta. moto responde a las mismas llamadas que AWS, así que OpenTofu crea, lee, cambia y borra recursos igual que contra una cuenta de verdad. Lo que no hace es mover tráfico: los flow logs quedan "activos", pero no se escribe ningún log. Al final hay un apartado para repetirlo en una cuenta real sin gastar.

## Qué hay en la carpeta

| Fichero | Para qué |
|---|---|
| `infra/` | El código de la red. Es lo que se ejecuta. |
| `infra/modulos/red/` | Módulo con la VPC, subredes, tablas de rutas, internet gateway y NAT opcional. |
| `infra/seguridad.tf` | Grupos de seguridad de web, aplicación y base de datos. |
| `infra/terraform.tfvars` | Los datos concretos de la asesoría: rangos, subredes, IP de la oficina. |
| `extra/emulador_override.tf` | Un ajuste del proveedor que solo hace falta con moto (paso 1). |
| `extra/flowlogs.tf` | Flow logs y el `import` del bucket que ya existía (paso 8). |
| `extra/backend.tf` y `extra/emulador.s3.tfbackend` | Estado remoto en S3 con bloqueo (paso 9). |
| `scripts/arrancar_emulador.sh` | Arranca moto en el puerto 5003 y crea los dos buckets que ya existían. |
| `scripts/entorno.sh` | Variables para que aws-cli y OpenTofu hablen con moto. |
| `scripts/cambio_consola.sh` | Simula a alguien tocando la red a mano (paso 7). |
| `scripts/parar_emulador.sh` | Para moto y borra `/tmp/lab-tofu`. |

Los IDs (`vpc-...`, `subnet-...`, `sgr-...`), las horas y algún tamaño de fichero cambian en cada ejecución; las salidas de este README salen de varias pasadas completas del lab, así que no siempre coinciden entre pasos.

## Pasos

Todo se lanza en la misma terminal. Los pasos 1 y 7 desde la carpeta del lab; el resto desde `infra/`.

### 1. Arrancar el emulador y preparar el entorno

```bash
./scripts/arrancar_emulador.sh
source scripts/entorno.sh
cp extra/emulador_override.tf infra/
cd infra
```

```
emulador listo en http://localhost:5003 (cuenta 111122223333, region eu-south-2)
buckets: asesoria-tfstate-111122223333, asesoria-flowlogs-111122223333
carga el entorno con: source scripts/entorno.sh
```

`entorno.sh` exporta `AWS_ENDPOINT_URL`. El proveedor de AWS de OpenTofu lee esa variable igual que aws-cli, así que el código de `infra/` no tiene ninguna dirección de emulador escrita. Lo mismo con las claves: salen de `AWS_ACCESS_KEY_ID` y `AWS_SECRET_ACCESS_KEY`, nunca del código. Si algún día ves un `access_key = "AKIA..."` dentro de un `.tf`, eso es un problema de seguridad aunque sea un repo privado.

El único ajuste que el emulador sí necesita es `s3_use_path_style`, y va en `emulador_override.tf`. Todo fichero que acabe en `_override.tf` se mezcla con el resto y sus argumentos se añaden o sustituyen a los del bloque con el mismo nombre. Así `proveedor.tf` vale tal cual para una cuenta real, y la copia en `infra/` está en el `.gitignore` para que no acabe en el repositorio.

### 2. Leer el código antes de ejecutar nada

```bash
find . -name '*.tf*' | sort
```

```
./emulador_override.tf
./main.tf
./modulos/red/main.tf
./modulos/red/outputs.tf
./modulos/red/variables.tf
./outputs.tf
./proveedor.tf
./seguridad.tf
./terraform.tfvars
./variables.tf
./versions.tf
```

OpenTofu lee todos los `.tf` de la carpeta como si fueran uno solo; el reparto en ficheros es solo para las personas. Lo que sí importa es la separación entre raíz y módulo. `modulos/red` no tiene ningún dato de la asesoría: recibe un nombre, un rango y un mapa de subredes, y devuelve IDs. La raíz (`main.tf`) lo llama con los valores de `terraform.tfvars`. Para la red de pruebas de otra región basta con otro `tfvars`.

Tres cosas del módulo que merece la pena mirar con calma:

- Las subredes se crean con `for_each` sobre un mapa, y cada una lleva un `tipo`: `publica` (sale por el internet gateway), `privada` (sale por el NAT, si existe) o `aislada` (solo la ruta local). Hay una tabla de rutas por tipo y la asociación sale sola del tipo. Las bases de datos van en `aislada`.
- `aws_default_route_table` y `aws_default_security_group` toman el control de la tabla principal y del grupo por defecto de la VPC y los dejan vacíos. Es la lección del lab anterior puesta en código: una subred creada a mano y sin asociar nace sin salida a internet.
- El NAT gateway y su IP llevan `count = var.crear_nat ? 1 : 0`. Con `false` no existen, y en una cuenta real eso es dinero.

Las variables llevan `validation`. Si en `tfvars` pones un tipo `publico` en vez de `publica`, o una IP de oficina sin `/32`, el error sale en el plan, antes de tocar nada en AWS.

### 3. `init`, formato y validación

```bash
tofu init
tofu fmt -check -recursive && echo fmt-ok
tofu validate
```

```
Initializing the backend...
Initializing modules...
- red in modulos/red

Initializing provider plugins...
- Finding hashicorp/aws versions matching "~> 6.0"...
- Installing hashicorp/aws v6.27.0...
- Installed hashicorp/aws v6.27.0 (signed, key ID 0C0AF313E5FD9F80)
...
OpenTofu has been successfully initialized!
fmt-ok
Success! The configuration is valid.
```

`init` descarga el proveedor que pide `versions.tf` (`~> 6.0` es "cualquier 6.x") y deja en `.terraform.lock.hcl` la versión exacta y sus hashes. Ese fichero sí se sube al repositorio, para que todo el equipo use la misma versión del proveedor; lo que no se sube es la carpeta `.terraform/`. La línea `Installed ... (signed, ...)` es orientativa: al preparar el lab el registro no era accesible y el proveedor se instaló desde una copia local, así que aquí salió `(unauthenticated)` y un aviso sobre el lock file que a ti no te va a aparecer.

`fmt -check` no cambia nada, solo falla si algún fichero no está formateado; es lo que se pone en un pipeline de CI. `validate` comprueba sintaxis, tipos y referencias sin hablar con AWS.

### 4. El plan: leerlo entero antes de aplicar

```bash
tofu plan -out=red.tfplan | grep -E '^  # |^Plan:'
```

```
  # aws_security_group.app will be created
  # aws_security_group.bd will be created
  # aws_security_group.web will be created
  # aws_vpc_security_group_egress_rule.salida["app"] will be created
  # aws_vpc_security_group_egress_rule.salida["bd"] will be created
  # aws_vpc_security_group_egress_rule.salida["web"] will be created
  # aws_vpc_security_group_ingress_rule.app_desde_web will be created
  # aws_vpc_security_group_ingress_rule.bd_desde_app will be created
  # aws_vpc_security_group_ingress_rule.web_https will be created
  # aws_vpc_security_group_ingress_rule.web_ssh_oficina will be created
  # module.red.aws_default_route_table.this will be created
  # module.red.aws_default_security_group.this will be created
  # module.red.aws_internet_gateway.this will be created
  # module.red.aws_route.publica_internet will be created
  # module.red.aws_route_table.this["aislada"] will be created
  # module.red.aws_route_table.this["privada"] will be created
  # module.red.aws_route_table.this["publica"] will be created
  # module.red.aws_route_table_association.this["app-a"] will be created
  # module.red.aws_route_table_association.this["datos-a"] will be created
  # module.red.aws_route_table_association.this["publica-a"] will be created
  # module.red.aws_route_table_association.this["publica-b"] will be created
  # module.red.aws_subnet.this["app-a"] will be created
  # module.red.aws_subnet.this["datos-a"] will be created
  # module.red.aws_subnet.this["publica-a"] will be created
  # module.red.aws_subnet.this["publica-b"] will be created
  # module.red.aws_vpc.this will be created
Plan: 26 to add, 0 to change, 0 to destroy.
```

El `grep` es para que quepa aquí; tú lánzalo sin él y léelo. Cada recurso tiene una dirección (`module.red.aws_subnet.this["app-a"]`): módulo, tipo, nombre y, con `for_each`, la clave entre corchetes. Esa dirección es la que vas a usar en `state show`, `state rm` o `import`.

Dentro de cada bloque verás muchos `(known after apply)`. Son los valores que decide AWS al crear el recurso, como el ID de la VPC. Por eso la subred no puede llevar el `vpc_id` escrito: lo recibe de `aws_vpc.this.id`, y de esas referencias sale también el orden de creación.

El `-out=red.tfplan` guarda el plan. Al aplicar ese fichero se hace exactamente lo que acabas de leer, aunque entre medias alguien haya cambiado el código. Lo primero que miro siempre es la última línea: si esperaba "26 to add" y pone algún "to destroy", paro.

### 5. Aplicar y comprobar

```bash
tofu apply red.tfplan
tofu state list | wc -l
tofu plan | grep -E 'No changes|^Plan:'
```

```
module.red.aws_route_table_association.this["publica-b"]: Creation complete after 0s [id=rtbassoc-16f2d11a3055236a9]

Apply complete! Resources: 26 added, 0 changed, 0 destroyed.

Outputs:

grupos_seguridad = {
  "app" = "sg-574e00ad86351e729"
  "bd" = "sg-335118edf6fdc1929"
  "web" = "sg-5d6bcec0f67f0dafa"
}
subredes = {
  "app-a" = "subnet-c4595af38a264fb6c"
  "datos-a" = "subnet-004bdb08ce10b6770"
  "publica-a" = "subnet-e5605f6dc65fe9b18"
  "publica-b" = "subnet-745ef990f58b3fe77"
}
vpc_id = "vpc-a122b03b700cb6536"
26
No changes. Your infrastructure matches the configuration.
```

Con un plan guardado, `apply` no pregunta. Al terminar escribe `terraform.tfstate` en esta carpeta: es la relación entre cada dirección del código y el ID real en AWS, más todos los atributos que leyó. Sin ese fichero OpenTofu no sabe que `vpc-a122b03b700cb6536` es suya e intentaría crear otra VPC.

Volver a lanzar `plan` justo después y que salga "No changes" es la comprobación de que el código es idempotente. Si sale algún cambio sin haber tocado nada, hay un atributo que AWS guarda distinto de como lo escribiste y conviene arreglarlo ahora, porque si no aparecerá en cada plan y la gente se acostumbrará a ignorarlos.

Ahora la red vista desde AWS, sin pasar por OpenTofu:

```bash
aws ec2 describe-route-tables --filters "Name=vpc-id,Values=$(tofu output -raw vpc_id)" \
    --query 'RouteTables[].[Tags[?Key==`Name`]|[0].Value,length(Associations[?SubnetId]),join(`, `,Routes[].DestinationCidrBlock)]' \
    --output table
```

```
-----------------------------------------------------------
|                   DescribeRouteTables                   |
+------------------------+----+---------------------------+
|  rt-principal-asesoria |  0 |  10.30.0.0/16             |
|  rt-publica-asesoria   |  2 |  10.30.0.0/16, 0.0.0.0/0  |
|  rt-aislada-asesoria   |  1 |  10.30.0.0/16             |
|  rt-privada-asesoria   |  1 |  10.30.0.0/16             |
+------------------------+----+---------------------------+
```

La principal sin subredes y solo con la ruta local, la pública con salida y la privada todavía sin ella, porque el NAT está apagado. `tofu output -raw` devuelve el valor sin comillas, que es lo que necesitas para meterlo en otro comando.

### 6. Cambiar la red: lo que se añade y lo que se destruye

Se piden dos cosas: una segunda subred de datos en la zona b y salida a internet para la aplicación. Edita `terraform.tfvars`: añade la línea de `datos-b` y pon `crear_nat = true`.

```
subredes = {
  "publica-a" = { cidr = "10.30.0.0/24", zona = "a", tipo = "publica" }
  "publica-b" = { cidr = "10.30.1.0/24", zona = "b", tipo = "publica" }
  "app-a"     = { cidr = "10.30.10.0/24", zona = "a", tipo = "privada" }
  "datos-a"   = { cidr = "10.30.20.0/24", zona = "a", tipo = "aislada" }
  "datos-b"   = { cidr = "10.30.21.0/24", zona = "b", tipo = "aislada" }
}
crear_nat = true
```

```bash
tofu plan -out=red.tfplan | grep -E '^  # |^Plan:'
tofu apply red.tfplan
```

```
  # module.red.aws_eip.nat[0] will be created
  # module.red.aws_nat_gateway.this[0] will be created
  # module.red.aws_route.privada_nat[0] will be created
  # module.red.aws_route_table_association.this["datos-b"] will be created
  # module.red.aws_subnet.this["datos-b"] will be created
Plan: 5 to add, 0 to change, 0 to destroy.
...
Apply complete! Resources: 5 added, 0 changed, 0 destroyed.
...
nat_ip = "127.104.182.119"
```

Cinco recursos nuevos y ninguno de los existentes tocado. La IP del NAT es una que se inventa moto; en AWS sería una IP pública real.

Ahora un cambio que parece igual de inocente. Cambia en `tfvars` el CIDR de `app-a` de `10.30.10.0/24` a `10.30.11.0/24` y lanza solo el plan:

```bash
tofu plan | grep -E '^  # |forces replacement|^Plan:'
```

```
  # module.red.aws_route_table_association.this["app-a"] must be replaced
      ~ subnet_id      = "subnet-c4595af38a264fb6c" # forces replacement -> (known after apply) # forces replacement
  # module.red.aws_subnet.this["app-a"] must be replaced
      ~ cidr_block                                     = "10.30.10.0/24" -> "10.30.11.0/24" # forces replacement
Plan: 2 to add, 0 to change, 2 to destroy.
```

AWS no deja cambiar el rango de una subred que ya existe, así que la única forma es borrarla y crearla de nuevo (`-/+` en el plan completo, `must be replaced` aquí). Con máquinas dentro, el borrado fallaría o, peor, se llevaría por delante lo que hubiera. `# forces replacement` señala el atributo culpable. Deshaz el cambio y comprueba que vuelve a salir "No changes" antes de seguir.

Aquí se ve también por qué las subredes van en un mapa con `for_each` y no en una lista con `count`. Con `count` cada subred se identifica por su posición (`aws_subnet.this[0]`, `[1]`...). Si quitas la primera de la lista, todas las demás bajan un puesto, y OpenTofu entiende que la `[0]` ahora tiene otro CIDR, la `[1]` otro... y las reemplaza todas. Con `for_each` la clave es el nombre y solo desaparece la que has quitado.

### 7. Alguien ha tocado la red desde la consola

Vuelve a la carpeta del lab y lanza el script que simula el cambio manual:

```bash
cd .. && ./scripts/cambio_consola.sh && cd infra
```

```
cambiado a mano: datos-a reparte IP publica y asesoria-web tiene SSH abierto a 0.0.0.0/0
```

Primero, ver qué ha cambiado fuera sin proponer nada:

```bash
tofu plan -refresh-only | grep -E '^  # |map_public_ip|"0.0.0.0/0"|"prueba"'
```

```
  # aws_security_group.web has changed
                  + "0.0.0.0/0",
              + description      = "prueba"
  # module.red.aws_eip.nat[0] has changed
  # module.red.aws_route_table.this["privada"] has changed
              + cidr_block                 = "0.0.0.0/0"
  # module.red.aws_subnet.this["datos-a"] has changed
      ~ map_public_ip_on_launch                        = false -> true
```

`-refresh-only` compara el estado con lo que hay en AWS y enseña las diferencias, sin plantear ninguna acción. Salen cuatro cosas, y dos son ruido normal: la Elastic IP ahora aparece asociada al NAT y la tabla privada tiene una ruta que se creó como recurso aparte (`aws_route`). Las otras dos son los cambios manuales. Ahora el plan normal:

```bash
tofu plan | sed -n '/will perform/,/^Plan:/p'
```

```
OpenTofu will perform the following actions:

  # module.red.aws_subnet.this["datos-a"] will be updated in-place
  ~ resource "aws_subnet" "this" {
        id                                             = "subnet-004bdb08ce10b6770"
      ~ map_public_ip_on_launch                        = true -> false
        tags                                           = {
            "Name" = "datos-a"
            "Tipo" = "aislada"
        }
        # (16 unchanged attributes hidden)
    }

Plan: 0 to add, 1 to change, 0 to destroy.
```

Devuelve la subred a como dice el código, pero de la regla de SSH abierta a todo internet no dice nada. Las reglas están escritas como recursos sueltos (`aws_vpc_security_group_ingress_rule`), y OpenTofu vigila las reglas que creó, no el grupo entero. Una regla que alguien añade a mano no tiene dirección en el estado, así que para el plan no existe. El refresh sí la ve, porque lee el grupo completo, pero no hace nada con ella. Ojo con esto: "el plan sale limpio" no significa "nadie ha abierto nada".

Aplica para arreglar la subred y busca la regla extra comparando lo que hay en AWS con lo que hay en el estado:

```bash
tofu apply -auto-approve | grep '^Apply'
sg=$(tofu output -json grupos_seguridad | python3 -c 'import sys,json; print(json.load(sys.stdin)["web"])')
aws ec2 describe-security-group-rules --filters "Name=group-id,Values=$sg" \
    --query 'SecurityGroupRules[?!IsEgress].[SecurityGroupRuleId,FromPort,CidrIpv4,Description]' --output table
tofu state show aws_vpc_security_group_ingress_rule.web_ssh_oficina | grep security_group_rule_id
tofu state show aws_vpc_security_group_ingress_rule.web_https | grep security_group_rule_id
```

```
Apply complete! Resources: 0 added, 1 changed, 0 destroyed.
----------------------------------------------------------------------------------
|                           DescribeSecurityGroupRules                           |
+------------------------+------+------------------+-----------------------------+
|  sgr-5d437674aab365ba3 |  443 |  0.0.0.0/0       |  HTTPS desde internet       |
|  sgr-608241b4139c4394a |  22  |  203.0.113.25/32 |  SSH solo desde la oficina  |
|  sgr-938b267cb4b5e33e7 |  22  |  0.0.0.0/0       |  prueba                     |
+------------------------+------+------------------+-----------------------------+
    security_group_rule_id = "sgr-608241b4139c4394a"
    security_group_rule_id = "sgr-5d437674aab365ba3"
```

Tres reglas en AWS, dos en el estado. La que sobra se quita a mano, usando su ID:

```bash
aws ec2 revoke-security-group-ingress --group-id "$sg" --security-group-rule-ids sgr-938b267cb4b5e33e7 --query Return
```

```
true
```

Usa el ID que te haya salido a ti. Si la regla hiciera falta de verdad, lo correcto sería escribirla en `seguridad.tf` y aplicarla, no dejarla viva fuera del código. Para enterarte de estas cosas sin esperar a mirar, en una cuenta real se usan reglas de AWS Config (`restricted-ssh`, por ejemplo) o un `plan -refresh-only` programado en el pipeline que avise si cambia algo.

### 8. Adoptar un recurso que ya existía: `import`

El proveedor anterior creó un bucket para flow logs desde la consola, y ya tiene ficheros dentro:

```bash
aws s3 ls s3://asesoria-flowlogs-111122223333 --recursive
```

```
2026-12-25 15:45:08        115 antiguos/leeme.txt
```

Queremos que los flow logs de la nueva VPC vayan ahí y que el bucket pase a estar gestionado por código. Si se escribe el `aws_s3_bucket` sin más, OpenTofu intentará crearlo y AWS responderá que ese nombre ya está cogido. Lo que hay que hacer es importarlo. Copia el fichero y mira la parte de arriba:

```bash
cp ../extra/flowlogs.tf .
grep -A5 '^import' flowlogs.tf
tofu plan -out=red.tfplan | grep -E '^  # |imported from|"Creado"|^Plan:'
```

```
import {
  to = aws_s3_bucket.flowlogs
  id = "asesoria-flowlogs-111122223333"
}

resource "aws_s3_bucket" "flowlogs" {
  # aws_flow_log.vpc will be created
  # aws_s3_bucket.flowlogs will be updated in-place
  # (imported from "asesoria-flowlogs-111122223333")
          - "Creado" = "consola" -> null
          - "Creado"     = "consola" -> null
  # aws_s3_bucket_lifecycle_configuration.flowlogs will be created
  # aws_s3_bucket_public_access_block.flowlogs will be created
Plan: 1 to import, 3 to add, 1 to change, 0 to destroy.
```

El bloque `import` dice "el recurso `aws_s3_bucket.flowlogs` del código es este bucket que ya existe". Al ir dentro del código, el import se revisa en el plan como cualquier otro cambio, que es la ventaja frente al comando antiguo `tofu import`, que tocaba el estado directamente. El `id` depende del tipo de recurso: para un bucket es el nombre, para una subred sería `subnet-...`; viene en la documentación de cada recurso, al final.

Fíjate en la línea de `"Creado" = "consola" -> null`. El bucket tenía una etiqueta que no está en el código, y una vez importado el código manda, así que la quita. Aquí da igual, pero si fuera algo que importa (una política, una regla de cifrado), habría que escribirlo en el `.tf` antes de aplicar. Al importar, el primer plan se lee con más cuidado que ningún otro.

```bash
tofu apply red.tfplan | grep -E 'Import|^Apply'
aws ec2 describe-flow-logs --query 'FlowLogs[].[FlowLogId,LogDestination,FlowLogStatus]' --output table
```

```
aws_s3_bucket.flowlogs: Importing... [id=asesoria-flowlogs-111122223333]
aws_s3_bucket.flowlogs: Import complete [id=asesoria-flowlogs-111122223333]
Apply complete! Resources: 1 imported, 3 added, 1 changed, 0 destroyed.
-----------------------------------------------------------------------------------
|                                DescribeFlowLogs                                 |
+-----------------------+-----------------------------------------------+---------+
|  fl-70d848bd1cab9e908 |  arn:aws:s3:::asesoria-flowlogs-111122223333  |  ACTIVE |
+-----------------------+-----------------------------------------------+---------+
```

La creación del ciclo de vida puede tardar casi un minuto con moto: el proveedor espera a que la configuración se lea igual varias veces seguidas. No está colgado.

Sobre el requisito de `111122223333.localhost`: desde la versión 6 del proveedor, las etiquetas de un bucket se leen a través de S3 Control, que pone el ID de cuenta delante del nombre del servidor. Con el emulador eso se convierte en `111122223333.localhost:5003`, y si ese nombre no resuelve este paso falla con `no such host`.

### 9. El estado fuera del portátil: S3 con bloqueo

Hasta ahora el estado está en `infra/terraform.tfstate`. Mira un trozo:

```bash
grep -o '"serial":[0-9]*,"lineage":"[^"]*"' terraform.tfstate
```

```
"serial":5,"lineage":"f7306b74-fa62-e965-abb1-36c455c9eaa5"
```

`serial` sube en cada cambio y `lineage` identifica este estado concreto. El resto del fichero es un JSON con todos los atributos de los 35 recursos. Aquí no hay nada secreto, pero si mañana se añade una base de datos RDS, su contraseña acaba en este fichero en texto plano. Por eso el estado no se sube a git, y por eso tenerlo en un portátil es mala idea: si se pierde, OpenTofu deja de saber qué es suyo, y si dos personas tienen cada una su copia, cada una aplicará sobre una foto distinta de la red.

`extra/backend.tf` lo lleva al bucket `asesoria-tfstate-111122223333`, que el script de arranque creó con versionado y sin acceso público. `emulador.s3.tfbackend` es una configuración parcial con lo que solo necesita moto, para que `backend.tf` sea el mismo con una cuenta real:

```bash
cp ../extra/backend.tf .
tofu init -migrate-state -backend-config=../extra/emulador.s3.tfbackend
```

```
Initializing the backend...
Do you want to copy existing state to the new backend?
  Pre-existing state was found while migrating the previous "local" backend to the
  newly configured "s3" backend. No existing state was found in the newly
  configured "s3" backend. Do you want to copy this state to the new "s3"
  backend? Enter "yes" to copy and "no" to start with an empty state.

  Enter a value: yes

Successfully configured the backend "s3"! OpenTofu will automatically
use this backend unless the backend configuration changes.
```

Contesta `yes`. Comprueba que está en el bucket, borra la copia local, que se ha quedado vacía, y verifica que todo sigue cuadrando:

```bash
aws s3 ls s3://asesoria-tfstate-111122223333/red/
wc -c terraform.tfstate && rm terraform.tfstate terraform.tfstate.backup
tofu plan | grep -E 'No changes|^Plan:'
```

```
2026-12-25 15:39:28      34545 terraform.tfstate
0 terraform.tfstate
No changes. Your infrastructure matches the configuration.
```

Ahora el bloqueo. Abre una segunda terminal, carga el entorno (`source scripts/entorno.sh` desde la carpeta del lab), entra en `infra/` y lanza un apply con un cambio cualquiera, sin contestar a la pregunta:

```bash
tofu apply -var entorno=pruebas
```

```
Plan: 0 to add, 26 to change, 0 to destroy.
...
  Enter a value:
```

Mientras espera, en la primera terminal:

```bash
aws s3 ls s3://asesoria-tfstate-111122223333/red/
tofu plan -lock-timeout=5s
```

```
2026-12-25 15:46:39      34538 terraform.tfstate
2026-12-25 15:46:41        227 terraform.tfstate.tflock
│ Error: Error acquiring the state lock
│
│ Error message: operation error S3: PutObject, https response error
│ StatusCode: 412, RequestID:
│ W4D2m23VLtRkeKyH4pZnBnx4VmkpVdPVvqGnHWZJNAseE8Cf1ZhP, HostID:
│ 9Gjjt1m+cjU4OPvX9O9/8RuvnG41MRb/18Oux2o5H5MY7ISNTlXN+Dz9IG62/ILVxhAGI0qyPfg=,
│ api error PreconditionFailed: At least one of the pre-conditions you
│ specified did not hold
│ Lock Info:
│   ID:        94460c32-6637-b256-c66f-c38ee6587f31
│   Path:      asesoria-tfstate-111122223333/red/terraform.tfstate
│   Operation: OperationTypeApply
│   Who:       root@vm
│   Version:   1.11.2
│   Created:   2026-12-25 14:46:41.592103525 +0000 UTC
```

El primer apply creó `terraform.tfstate.tflock` con una escritura condicional: "créalo solo si no existe" (en HTTP, la cabecera `If-None-Match`). El segundo intenta lo mismo, S3 le contesta 412 y OpenTofu se niega a seguir. `Lock Info` dice quién lo tiene y desde cuándo, que es lo que necesitas para ir a preguntarle. Contesta `no` en la segunda terminal y el bloqueo desaparece.

Hasta la versión 1.10 esto necesitaba una tabla de DynamoDB aparte. Si te encuentras `dynamodb_table` en un backend antiguo, es lo mismo con otra pieza. Existe `tofu force-unlock ID` para cuando un proceso muere y deja el bloqueo puesto, pero antes de usarlo hay que estar seguro de que nadie está aplicando de verdad.

Como el bucket tiene versionado, cada escritura del estado deja la anterior:

```bash
aws s3api list-object-versions --bucket asesoria-tfstate-111122223333 --prefix red/terraform.tfstate \
    --query 'Versions[?Key==`red/terraform.tfstate`].[VersionId,Size,IsLatest,LastModified]' --output table
```

```
----------------------------------------------------------------------------------------
|                                  ListObjectVersions                                  |
+---------------------------------------+--------+--------+----------------------------+
|  26dd5dbf-a007-46ed-b5fb-3afa44b2e268 |  34810 |  True  |  2026-12-25T14:39:38.000Z  |
|  e505822b-4bda-4461-a503-eb345d9806f8 |  34545 |  False |  2026-12-25T14:39:28.000Z  |
+---------------------------------------+--------+--------+----------------------------+
```

Si un día alguien corrompe el estado, se recupera la versión anterior. Sin versionado no hay vuelta atrás.

### 10. Revisar el código con checkov

checkov lee los `.tf` y los compara con cientos de buenas prácticas de seguridad, sin desplegar nada. Es lo que se mete en el pipeline para que una regla abierta no llegue ni a la revisión. Desde la carpeta del lab:

```bash
cd ..
checkov -d infra --framework terraform --compact --quiet | grep -E 'Passed checks|Check: CKV|FAILED for'
```

```
Passed checks: 72, Failed checks: 11, Skipped checks: 0
Check: CKV_AWS_300: "Ensure S3 lifecycle configuration sets period for aborting failed uploads"
	FAILED for resource: aws_s3_bucket_lifecycle_configuration.flowlogs
Check: CKV_AWS_23: "Ensure every security group and rule has a description"
	FAILED for resource: aws_vpc_security_group_ingress_rule.app_desde_web
Check: CKV_AWS_23: "Ensure every security group and rule has a description"
	FAILED for resource: aws_vpc_security_group_ingress_rule.bd_desde_app
Check: CKV2_AWS_62: "Ensure S3 buckets should have event notifications enabled"
	FAILED for resource: aws_s3_bucket.flowlogs
Check: CKV_AWS_18: "Ensure the S3 bucket has access logging enabled"
	FAILED for resource: aws_s3_bucket.flowlogs
Check: CKV2_AWS_5: "Ensure that Security Groups are attached to another resource"
	FAILED for resource: aws_security_group.web
Check: CKV2_AWS_5: "Ensure that Security Groups are attached to another resource"
	FAILED for resource: aws_security_group.app
Check: CKV2_AWS_5: "Ensure that Security Groups are attached to another resource"
	FAILED for resource: aws_security_group.bd
Check: CKV_AWS_144: "Ensure that S3 bucket has cross-region replication enabled"
	FAILED for resource: aws_s3_bucket.flowlogs
Check: CKV_AWS_21: "Ensure all data stored in the S3 bucket have versioning enabled"
	FAILED for resource: aws_s3_bucket.flowlogs
Check: CKV_AWS_145: "Ensure that S3 buckets are encrypted with KMS by default"
	FAILED for resource: aws_s3_bucket.flowlogs
```

Once fallos no son once problemas. El trabajo es decidir uno a uno, y dejar escrito el motivo de lo que se acepta:

- `CKV_AWS_300`, subidas a medias sin borrar: se arregla, cuesta una línea y las partes de una subida fallida se cobran.
- `CKV_AWS_18`, `CKV_AWS_144`, `CKV2_AWS_62`, `CKV_AWS_145` y `CKV_AWS_21` sobre el bucket de logs: registrar accesos al propio bucket de logs, replicarlo a otra región, notificaciones, KMS propio y versionado. Para flow logs de una pyme, ninguno compensa lo que cuesta. Se aceptan con motivo.
- `CKV2_AWS_5`, grupos sin usar: es verdad, aún no hay máquinas. Desaparece cuando se lancen.
- `CKV_AWS_23`, reglas sin descripción: se quitaron porque moto no las guarda en las reglas que apuntan a otro grupo (en AWS sí). En un proyecto real se ponen.

En `infra/flowlogs.tf`, añade la regla de abortar dentro del bloque `rule` del ciclo de vida, debajo de `expiration`:

```hcl
    abort_incomplete_multipart_upload {
      days_after_initiation = 7
    }
```

Y los motivos, justo debajo de la línea `resource "aws_s3_bucket" "flowlogs" {`:

```hcl
  #checkov:skip=CKV_AWS_18:es el propio bucket de logs
  #checkov:skip=CKV_AWS_144:replicar flow logs a otra region no compensa en una pyme
  #checkov:skip=CKV2_AWS_62:nadie consume eventos de este bucket
  #checkov:skip=CKV_AWS_145:SSE-S3, el cifrado por defecto, basta para flow logs
  #checkov:skip=CKV_AWS_21:los logs no se modifican y el ciclo de vida los borra a los 90 dias
```

```bash
checkov -d infra --framework terraform --compact --quiet | grep -E 'Passed checks'
cd infra && tofu plan -out=red.tfplan | grep -E '^  # |^Plan:' && tofu apply red.tfplan | grep '^Apply'
```

```
Passed checks: 73, Failed checks: 5, Skipped checks: 5
  # aws_s3_bucket_lifecycle_configuration.flowlogs will be updated in-place
Plan: 0 to add, 1 to change, 0 to destroy.
Apply complete! Resources: 0 added, 1 changed, 0 destroyed.
```

Los cinco saltos quedan en el código con su motivo, y quien revise el cambio puede no estar de acuerdo y decirlo. Es mucho mejor que desactivar comprobaciones en la configuración de checkov sin que nadie se entere. Al ejecutarlo verás además algún aviso de que no puede conectar con `prismacloud.io`; es la parte de pago y no hace falta.

### 11. Desmontar sin llevarse lo que no es tuyo

`tofu destroy` borra todo lo que está en el estado, y el bucket de flow logs ahora lo está. Pero ese bucket existía antes y tiene logs que no son de esta red, así que se saca del estado antes de destruir:

```bash
tofu state rm aws_s3_bucket.flowlogs
tofu destroy
```

```
Removed aws_s3_bucket.flowlogs
Successfully removed 1 resource instance(s).
...
Plan: 0 to add, 0 to change, 34 to destroy.
...
Destroy complete! Resources: 34 destroyed.
```

`state rm` no borra nada en AWS: solo hace que OpenTofu se olvide del recurso. `destroy` enseña el plan y pide `yes`; léelo, sobre todo la cifra. Los 34 son los 26 iniciales, los 5 del paso 6 y 3 del paso 8 (flow log, bloqueo de acceso público y ciclo de vida). La configuración de acceso público y el ciclo de vida sí se quitan del bucket, porque eran recursos de este código.

Comprobación final:

```bash
aws s3 ls
aws ec2 describe-vpcs --query 'Vpcs[].[VpcId,CidrBlock,IsDefault]' --output text
```

```
2026-12-25 15:37:11 asesoria-tfstate-111122223333
2026-12-25 15:37:13 asesoria-flowlogs-111122223333
vpc-d99b6f68b328c64cb	172.31.0.0/16	True
```

Los dos buckets siguen y la única VPC que queda es la que trae por defecto cada región. El estado en S3 se queda casi vacío (unos 400 bytes), como debe ser después de un destroy.

## Retos

1. Crea `pruebas.tfvars` con otro rango (`10.40.0.0/16`) y otra región, y despliega la red de pruebas con `tofu plan -var-file=pruebas.tfvars`. ¿Qué pasa con el estado si usas la misma `key` en el backend? Busca qué son los workspaces y compáralo con tener una `key` por entorno.
2. Cambia las reglas de `asesoria-web` a bloques `ingress` dentro del propio `aws_security_group` y repite el paso 7. Ahora la regla manual sí sale en el plan. ¿Qué inconveniente tiene esa forma de escribirlas?
3. El NAT va en una sola zona. Haz que el módulo cree uno por zona con subred pública cuando una variable `nat_por_zona` sea `true`, con una tabla privada por zona.
4. Escribe un workflow de GitHub Actions (dentro de la carpeta, no en `.github/`) que ejecute `tofu fmt -check`, `tofu validate` y checkov en cada pull request.
5. Añade un gateway endpoint de S3 a la VPC y asócialo a las tablas privada y aislada. ¿Qué cambia para el tráfico hacia el bucket de flow logs?

## Problemas típicos

| Síntoma | Causa probable |
|---|---|
| `ya hay algo en el puerto 5003` | Quedó un emulador de antes. `./scripts/parar_emulador.sh`, o `ss -ltnp` para ver quién es. |
| `No valid credential sources found` o el plan intenta ir a AWS de verdad | No has cargado `entorno.sh` en esta terminal. Comprueba `echo $AWS_ENDPOINT_URL`. |
| `invalid value for name (cannot begin with sg-)` | AWS no deja que el nombre de un grupo de seguridad empiece por `sg-`. Por eso aquí se llaman `asesoria-web` y no `sg-web`. |
| Paso 8: `lookup 111122223333.localhost ... no such host` | Falta la línea en `/etc/hosts` de los requisitos. |
| Paso 8: `Cannot import non-existent remote object` | No has copiado `emulador_override.tf` a `infra/` (paso 1) y el proveedor busca el bucket como `bucket.localhost`. |
| Después de un apply, el siguiente plan quiere cambiar algo sin haber tocado nada | AWS (o moto) guarda un atributo distinto de como está escrito. Aquí pasaba con la descripción de las reglas que apuntan a otro grupo. Arréglalo en el código, no lo ignores. |
| `Error acquiring the state lock` sin nadie más trabajando | Un proceso anterior murió con el bloqueo puesto. Comprueba que de verdad no hay nadie y usa `tofu force-unlock ID`. |
| `Backend configuration changed` | Has tocado `backend.tf` o no has pasado el `-backend-config`. Vuelve a lanzar `init` con las mismas opciones. |
| Has parado moto y el `init` siguiente falla buscando el bucket del estado | El estado vivía en el emulador. Borra `infra/.terraform` e `infra/backend.tf` y empieza desde el paso 1. |

## Hacerlo en una cuenta real (opcional)

La VPC, las subredes, las tablas de rutas, los grupos de seguridad y el internet gateway no se cobran. Un bucket con unos pocos KB de estado cuesta céntimos al mes. Lo que sí cuesta:

- El NAT gateway: por hora aunque no pase tráfico (unos 0,05 USD/h, unos 35 USD al mes si se olvida encendido) y además por GB. No entra en la capa gratuita. Déjalo con `crear_nat = false`.
- Su IP pública: 0,005 USD por hora.
- Los flow logs a S3: poco, pero se cobra la entrega por GB.

Antes de empezar, activa una alerta en AWS Budgets. Usa un perfil tuyo con permisos sobre EC2 y S3, no cargues `entorno.sh` y no copies los ficheros de `extra/` que llevan `emulador` en el nombre. Crea tú el bucket del estado y el de flow logs con nombres que sean tuyos (los nombres de bucket son únicos en todo AWS, los de este lab no te van a servir) y cámbialos en `backend.tf` y `flowlogs.tf`. Después, los mismos pasos desde el 3, con `-var crear_nat=false` en cada plan.

Al terminar, `tofu destroy` y comprueba que no queda nada que se cobre:

```bash
aws ec2 describe-nat-gateways --filter Name=state,Values=available --query 'NatGateways[].NatGatewayId'
aws ec2 describe-addresses --query 'Addresses[].AllocationId'
```

Los dos tienen que salir vacíos. Estos comandos no se han lanzado contra una cuenta real al preparar el lab: todo se ha probado con OpenTofu 1.11.2, el proveedor hashicorp/aws 6.27.0, moto 5.2.7 y checkov 3.4.17.

## Limpiar

Desde la carpeta del lab:

```bash
./scripts/parar_emulador.sh
rm -rf infra/.terraform infra/.terraform.lock.hcl infra/red.tfplan
rm -f infra/emulador_override.tf infra/backend.tf infra/flowlogs.tf
git checkout infra/terraform.tfvars
unset AWS_ENDPOINT_URL AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY AWS_REGION AWS_DEFAULT_REGION
```

```
moto parado
borrado /tmp/lab-tofu
```

Al parar moto desaparece todo, también el estado que estaba en su S3. Los `rm` devuelven `infra/` a como estaba, para poder repetir el lab desde el paso 1, y el `git checkout` deshace los cambios del paso 6 en `terraform.tfvars`.
