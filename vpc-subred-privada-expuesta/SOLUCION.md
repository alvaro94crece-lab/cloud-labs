# Solución

## 1. Qué tiene que cumplirse para llegar a `bd01`

Las tres a la vez:

- `bd01` tiene IP pública, porque `privada-b` tenía `MapPublicIpOnLaunch` activado.
- La subred tiene ruta al internet gateway. No la tiene por asociación propia, sino porque al no tener ninguna usa la tabla principal.
- El security group `sg-bd` permite 5432 desde `0.0.0.0/0`.

La NACL por defecto lo deja pasar todo, así que no protege ni estorba.

El security group es lo que se ve primero, pero el error de origen es el diseño de rutas: la ruta por defecto estaba en la tabla principal. Con eso, cualquier subred nueva es pública salvo que alguien se acuerde de evitarlo. Cerrar solo el security group deja el problema esperando a la siguiente regla "temporal".

Hay un detalle que se puede comprobar en la matriz del paso 4: `web01` también llegaba a la base de datos. La regla `0.0.0.0/0` no significa "internet", significa cualquier IP, incluidas las internas. Al quitarla se corrige también eso.

## 2. Por qué quitar la ruta de la tabla principal

Porque la tabla principal es el valor por defecto de toda subred futura. Hoy no la usa nadie, pero la próxima subred que se cree sin asociar caerá en ella. Con solo la ruta local, un olvido deja la subred aislada: alguien se quejará de que no tiene internet y se arreglará. Con la ruta al internet gateway, el mismo olvido la deja expuesta y no se queja nadie. Puestos a fallar, mejor que falle cerrado.

## 3. Por qué el NAT va en la subred pública

El NAT gateway es una máquina más que necesita salir a internet, y para eso su subred tiene que tener ruta al internet gateway. Las privadas le mandan el tráfico a él (`0.0.0.0/0 -> nat-...`), él cambia la IP de origen por la suya y lo saca. Si se pone en una subred privada, se crea sin errores y no funciona; `alcance.py` lo detecta con "la subred del NAT no sale a internet".

En producción se pone uno por zona, cada uno con la tabla de las privadas de su zona. Con uno solo, la caída de esa zona deja sin salida a las demás, y además se paga el tráfico entre zonas. En un entorno de pruebas uno es suficiente.

## 4. Por qué la NACL corta y el security group no

El security group tiene estado y trabaja sobre la interfaz de la máquina: recuerda la conexión que dejó entrar y permite la respuesta. La NACL no tiene estado y trabaja sobre la subred: cada paquete se compara con las reglas, también los de respuesta. Como la respuesta va a un puerto efímero del cliente, hay que abrir la salida hacia 1024-65535.

| | Security group | NACL |
|---|---|---|
| Se aplica a | interfaz de red | subred entera |
| Estado | sí | no, hay que abrir la vuelta |
| Reglas | solo permitir | permitir y denegar |
| Evaluación | todas; basta con que una permita | por número; gana la primera que encaja |
| Puede apuntar a otro grupo | sí | no, solo a rangos de IP |

En la práctica el trabajo fino se hace con security groups. Las NACL se dejan para reglas gruesas (esta subred no habla con aquella) o para bloquear un rango concreto, que es algo que un security group no puede hacer porque no tiene "denegar".

## 5. Si fueran datos reales

No basta. Ha habido intentos de login desde internet contra una base de datos con datos de salud, y hay que averiguar si alguno entró:

- Guardar el log de PostgreSQL antes de que rote y buscar autenticaciones correctas desde IPs que no sean `10.20.10.10`.
- Revisar los VPC Flow Logs si estaban activados (si no, activarlos ahora) para ver volumen de salida desde `bd01`.
- Mirar en CloudTrail quién creó la subred y quién añadió la regla, y cuándo: eso da el tiempo de exposición. La llamada que hay que buscar es `AuthorizeSecurityGroupIngress`.
- Cambiar las contraseñas de la base de datos.
- Avisar al responsable de protección de datos. Si hubo acceso a datos personales, el RGPD da 72 horas desde que se tiene constancia para notificarlo a la autoridad, salvo que sea improbable que suponga un riesgo. Esa valoración no la hace el técnico, pero el reloj empieza a contar con lo que el técnico encuentra.

## Lo que va en el informe

Causa: la tabla de rutas principal daba salida a internet y la subred `privada-b` se creó sin asociar. Agravantes: asignación automática de IP pública y una regla de security group abierta. Corrección: regla retirada, subred asociada a tabla propia sin salida, tabla principal sin ruta por defecto, SSH limitado a la oficina. Prevención: red en CloudFormation con revisión, y una comprobación periódica de subredes sin tabla asociada. En AWS Config hay reglas gestionadas para buena parte de esto, por ejemplo la que avisa de SSH abierto a todo el mundo (`restricted-ssh`).
