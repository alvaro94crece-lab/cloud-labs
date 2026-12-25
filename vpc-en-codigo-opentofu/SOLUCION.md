# Solución: la red de la asesoría, en código

Intenta responder antes de leer esto. Las respuestas van en el orden de las preguntas del [README](README.md).

## 1. `(known after apply)` y qué guarda el estado

Son valores que no existen hasta que AWS crea el recurso: el ID de la VPC, el ARN de una subred, el ID de una asociación. OpenTofu no puede inventárselos, así que en el plan los marca como desconocidos. Por eso la subred lleva `vpc_id = aws_vpc.this.id` y no un ID escrito a mano, y de esas referencias OpenTofu saca el orden: primero la VPC, luego las subredes, luego las asociaciones.

El estado es el puente entre el código y AWS. Para cada dirección del código (`module.red.aws_subnet.this["app-a"]`) guarda el ID real (`subnet-c4595af38a264fb6c`) y todos los atributos que leyó la última vez. Con eso OpenTofu sabe qué recursos son suyos, puede comparar lo escrito con lo que hay y calcular el plan. También guarda `serial`, que sube con cada cambio, y `lineage`, que identifica ese estado para que no se mezcle con otro.

Si se pierde el estado, la red sigue funcionando, pero OpenTofu ya no sabe que es suya: el siguiente plan querría crearlo todo de nuevo, y la única salida es importar recurso a recurso.

## 2. Añadir frente a reemplazar, `for_each` frente a `count`

Añadir `datos-b` crea un recurso con una clave nueva en el mapa. Las demás claves no cambian, así que sus recursos tampoco.

Cambiar el CIDR de una subred no es un cambio que AWS permita sobre una subred existente: el rango se fija al crearla. El proveedor lo sabe y marca ese atributo como `forces replacement`. OpenTofu no tiene más opción que destruirla y crearla de nuevo, y arrastra a la asociación con la tabla de rutas, que apunta a un `subnet_id` que va a cambiar. En una red con máquinas, el borrado fallaría (`DependencyViolation`) o habría que sacar antes todo lo que hay dentro. Cuando un plan dice `must be replaced` en algo con datos o con tráfico, hay que parar y pensar.

Con `count` las subredes serían `aws_subnet.this[0]`, `[1]`, `[2]`... y su identidad sería la posición en la lista. Al quitar la primera, la que era `[1]` pasa a ser `[0]` y OpenTofu ve que `[0]` "ha cambiado de CIDR". Resultado: reemplaza todas las subredes que están detrás de la que has quitado, y destruye la última posición. Con `for_each` sobre un mapa la identidad es el nombre, y quitar `publica-a` solo quita `publica-a`. `count` está bien para lo que es "uno o ninguno", como el NAT de este lab.

## 3. El cambio que se deshace y el que no se ve

La subred `datos-a` es un recurso del estado, y `map_public_ip_on_launch` es uno de sus atributos. En el refresh OpenTofu lee el valor real (`true`), lo compara con el código (`false`) y el plan propone devolverlo. Esto es lo que se suele llamar drift, y la forma de corregirlo es aplicar.

La regla de SSH abierta es un objeto nuevo dentro del grupo. Como las reglas están escritas como recursos sueltos (`aws_vpc_security_group_ingress_rule`), cada una tiene su dirección en el estado y OpenTofu solo vigila esas. Una regla sin dirección no forma parte de nada que gestione. El refresh sí la enseña dentro del atributo `ingress` del grupo, que es informativo, pero no planifica nada para ella.

Si las reglas estuvieran como bloques `ingress` dentro del propio `aws_security_group` (reto 2), el grupo entero sería del código y la regla extra aparecería en el plan para quitarla. El precio es que cualquier cambio en una regla reescribe todas las del grupo, y que no se pueden mezclar las dos formas sobre el mismo grupo sin que se peleen.

La conclusión práctica: el código no sustituye a la vigilancia. Para cosas como SSH abierto hay que tener además una comprobación sobre lo desplegado (AWS Config, Security Hub o un script programado).

## 4. Importar el bucket

Si se escribe el recurso sin `import`, OpenTofu intenta crear un bucket con ese nombre y AWS responde que ya existe y es tuyo (`BucketAlreadyOwnedByYou`). Pero aunque se pudiera, no se quiere: el bucket tiene logs antiguos y otros sistemas pueden depender de él. Importar significa "este recurso del código es aquel que ya existe": se añade al estado con su ID real y a partir de ahí se gestiona como cualquier otro.

El bloque `import` va en el código, sale en el plan como `1 to import` y lo revisa quien revise el cambio. Una vez aplicado ya no hace nada; se puede dejar o borrar.

La etiqueta `Creado = consola` estaba en AWS y no en el código. Después del import el código es la referencia, así que el plan la quita. Es el mismo mecanismo que en la pregunta 3, y es la razón de que el primer plan después de un import haya que leerlo línea a línea: todo lo que tenga el recurso y no esté escrito va a desaparecer. Lo normal es ir completando el `.tf` hasta que el plan solo muestre el import y nada más.

Al desmontar, `tofu state rm` hace lo contrario: OpenTofu se olvida del recurso sin borrarlo. Desde OpenTofu 1.7 se puede hacer también en el código con un bloque `removed`.

## 5. El estado fuera de git y el `.tflock`

El estado no va a git por tres motivos:

- Puede contener secretos en claro: contraseñas de bases de datos, claves generadas, certificados privados. Lo que se marca como `sensitive` se oculta en la salida de la terminal, pero se guarda igual en el estado.
- Cambia en cada `apply`. Con dos personas trabajando, cada una tendría su copia en su rama, y fusionar dos estados a mano es la forma más rápida de que OpenTofu acabe borrando o duplicando recursos.
- git no impide que dos personas apliquen a la vez.

En S3 hay una sola copia, versionada (se puede volver atrás) y con acceso controlado por IAM. `encrypt = true` además la cifra en reposo.

El `.tflock` resuelve el tercer punto. Al empezar un plan o un apply, OpenTofu escribe `terraform.tfstate.tflock` con una escritura condicional (solo si no existe). Si otro proceso ya lo tiene, S3 devuelve `412 PreconditionFailed` y OpenTofu no sigue. Sin esto, dos `apply` a la vez leerían el mismo estado, harían cambios distintos en AWS y el último en escribir borraría lo que registró el otro: recursos que existen en AWS y que OpenTofu ya no conoce. Antes de la versión 1.10 el bloqueo se hacía con una tabla de DynamoDB; ahora basta con el propio bucket.
