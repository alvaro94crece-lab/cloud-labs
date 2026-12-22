# Solución: claves filtradas e investigación con CloudTrail

Intenta responder antes a las preguntas del README. Todas las horas son UTC; en España, una más.

## Cronología

| Cuándo | Qué | De dónde sale |
|---|---|---|
| 16 dic, 16:55 | Último despliegue normal de `deploy-web`, desde la oficina | Trail, `CreateInvalidation` |
| 16 dic, 17:02 | El técnico pega el script con la clave en un foro público | Su declaración (fuera de AWS) |
| 16 dic, 17:09 | `203.0.113.9` prueba la clave con `GetCallerIdentity` y no hace nada más | Trail |
| 17 dic, 02:58 a 03:02 | `198.51.100.77` (Kali) hace reconocimiento: IAM, buckets, secretos, instancias en seis regiones | Trail |
| 17 dic, 03:04 | Pide credenciales temporales de 36 horas | `GetSessionToken` |
| 17 dic, 03:06 a 03:08 | Crea `soporte-aws`, le da `AdministratorAccess` y una clave; crea una segunda clave en `deploy-web` | Trail e historial |
| 17 dic, 03:41 | Con `soporte-aws`, desde `198.51.100.80`, para el trail | `StopLogging` |
| 17 dic, 03:43 a 03:47 | Revisa la configuración del bucket de copias | Solo historial |
| 17 dic, 03:52 a 03:54 | Clave SSH, SSH abierto a internet, dos `c5.4xlarge` en `us-east-1` | Solo historial |
| 17 dic, 04:10 | Prueba las credenciales temporales en Madrid; `RunInstances` denegado | Solo historial |
| 18 dic, 07:55 | Desde `198.51.100.81` comprueba que la segunda clave de `deploy-web` funciona | Solo historial |
| 18 dic, 08:12 | Alerta de AWS Budgets | Correo |
| 18 dic, 08:31 | Ana entra por consola con MFA | Historial, `ConsoleLogin` |
| 18 dic, 15:04 | Caducarían las credenciales temporales si no se revocan | `GetSessionToken`, 129600 s |

## 1. ¿Qué clave, desde dónde y desde cuándo?

La `AKIAIOSFODNN7EXAMPLE` de `deploy-web`. El primer uso desde fuera es a los siete minutos de publicarse, desde `203.0.113.9`, con un único `GetCallerIdentity` hecho con Boto3: un programa que rastrea sitios públicos y comprueba las claves que encuentra. El uso de verdad empieza nueve horas después, a las 02:58 del día 17, desde `198.51.100.77` con aws-cli en Kali Linux. Después aparecen `198.51.100.80` y `198.51.100.81`, del mismo `/24`. Lo razonable es suponer que es el mismo actor, aunque los registros no lo prueban.

La lección práctica es el tiempo: entre publicar una clave y que alguien la pruebe pasan minutos, no días. Si se filtra una clave, se desactiva primero y se pregunta después.

## 2. ¿Qué intentó y qué no pudo?

Pudo listar usuarios, verse a sí mismo, ver qué política tenía adjunta, listar buckets y ver instancias en todas las regiones (`ec2:Describe*` sobre `*`).

No pudo leer el contenido de su política (`GetPolicyVersion`), sacar el volcado completo de IAM (`GetAccountAuthorizationDetails`), listar roles, leer la política del bucket de copias, listar secretos ni dar contraseña de consola a `soporte-aws`. Seis `AccessDenied` con la clave filtrada, todos en los primeros diez minutos.

Que no pudiera leer su política no le frenó: probó directamente a crear un usuario, y funcionó.

## 3. ¿Cómo llegó a administrador y qué accesos se dejó?

La política de `deploy-web` tenía `iam:CreateUser`, `iam:AttachUserPolicy` e `iam:CreateAccessKey` sobre `*`. Con eso se crea un usuario, se le adjunta `AdministratorAccess` y se le saca una clave. Es una escalada de privilegios de libro, y no hace falta ningún fallo de AWS: basta con un permiso mal pensado.

Accesos que dejó preparados:

| Acceso | Cómo se cierra |
|---|---|
| Usuario `soporte-aws`, administrador, clave `AKIAI44QH8DHBEXAMPLE` | Desactivar la clave, cuarentena con `Deny` explícito, después borrar el usuario |
| Segunda clave de `deploy-web`, `AKIAEXAMPLE2DEPLOYWB` | Desactivar y borrar. Si solo se toca la filtrada, esta sigue viva |
| Credenciales temporales `ASIAEXAMPLESESION001`, hasta el 18 a las 15:04:12 | No se pueden desactivar. Se niegan con `aws:TokenIssueTime` |

Las credenciales temporales de `GetSessionToken` pedidas sin MFA no pueden llamar a la API de IAM, por eso el atacante las usó solo para EC2 y STS. Tienen los mismos permisos que `deploy-web`, así que el `RunInstances` en Madrid falló. Con la política corregida desde el principio, tampoco habrían servido para nada.

## 4. ¿Por qué se acaba el trail y cómo se sabe lo de después?

Porque `soporte-aws` hizo `StopLogging` a las 03:41:09. Es lo primero que hizo con permisos de administrador, después de comprobar quién era y de buscar el trail. La propia llamada queda grabada.

Lo de después se sabe por el historial de eventos de CloudTrail: 90 días de eventos de gestión por región, siempre activo, sin coste y sin forma de apagarlo. Es la red de seguridad que queda cuando el trail falla, y la razón de que este incidente se pueda reconstruir.

Dos límites. Solo tiene eventos de gestión, así que no dice nada de lecturas de objetos. Y va por regiones: Ana exportó `us-east-1` (donde están IAM y STS global) y `eu-south-2`. Faltan las demás. Hasta que se exporten, no se puede afirmar que el atacante no creara nada en otra región.

## 5. ¿Qué creó y cuánto cuesta?

En `us-east-1`: el par de claves `srv-mantenimiento`, el security group `default-ssh` con el 22 abierto a `0.0.0.0/0` y dos instancias `c5.4xlarge`. Intentó ocho, pero el límite de la cuenta era de 32 vCPU y cada `c5.4xlarge` tiene 16: con dos llegó justo al límite. Ese límite, que nadie había tocado, le ahorró a la empresa tres cuartas partes de la factura.

Desde las 03:54 del 17 hasta las 08:40 del 18 son unas 29 horas por instancia. Con un precio bajo demanda del orden de 0,7 USD/hora por `c5.4xlarge` en `us-east-1`, son unos 40 USD (cifra orientativa: mira el precio actual en la calculadora de AWS). Con las ocho habrían sido unos 160. Pequeño para una empresa, pero el mismo patrón con un límite alto o con GPU se va a miles en un fin de semana.

Qué hacían las instancias no se sabe. El `userData` no aparece en CloudTrail. Por el tipo de instancia, la región y la hora, lo más probable es minado de criptomonedas, pero eso se confirma analizando los snapshots, no se supone.

## 6. ¿Se ha llevado las copias?

No se puede saber, y hay que decirlo así. El trail solo grababa eventos de gestión: los `GetObject` y `ListObjects` no se registran, y el bucket no tenía registros de acceso de servidor. Lo que sí consta es que el atacante, ya como administrador y con el trail apagado, miró la ubicación, la ACL, la política y el versionado del bucket. Durante unas 29 horas tuvo permiso para leerlo entero.

En la práctica se trata como que sí. Son expedientes de clientes de una gestoría: datos personales y, en muchos casos, económicos. Hay que valorar con quien lleve protección de datos la notificación a la AEPD (72 horas desde que se tiene conocimiento) y si hay que avisar a los clientes.

## 7. Orden de cierre y prevención

El orden del README tiene sentido por esto:

1. Volver a encender el trail, para grabar lo que haga el atacante cuando note que le han cerrado.
2. Desactivar a la vez las tres claves de larga duración, sin borrarlas.
3. Revocar las credenciales temporales con `aws:TokenIssueTime`.
4. Cuarentena de `soporte-aws` con un `Deny` explícito.
5. Snapshots de los discos, terminar las instancias, borrar el security group y el par de claves.
6. Borrar `soporte-aws`, corregir la política de `deploy-web`, borrar su versión antigua y sus claves.
7. Exportar el historial del resto de regiones y revisarlo. Revisar también si se crearon roles, funciones Lambda o cualquier otra cosa que permita volver.

Si se hace al revés y se empieza borrando las instancias, el atacante, que sigue con dos claves y una sesión válidas, puede volver a crearlas o algo peor.

Para que no se repita:

- `deploy-web` sin ningún permiso de IAM, limitado a su bucket y a su distribución, y solo desde la oficina. Mejor sin claves de larga duración: OIDC con un rol si despliega desde un pipeline, IAM Identity Center si es una persona.
- Eventos de datos en el bucket de copias.
- Avisos de EventBridge para `StopLogging`, `DeleteTrail` y cambios en IAM (plantilla del paso 12), GuardDuty activado y alerta de presupuesto, que es la que al final avisó.
- Un detector de secretos (gitleaks o similar) antes de compartir código, y la costumbre de no pegar scripts con claves en ningún sitio.
- Revisar periódicamente las claves de acceso: cuántas tiene cada usuario, cuándo se usaron por última vez (`aws iam generate-credential-report`) y desde dónde.

## Preguntas de repaso

- ¿Por qué una clave `ASIA` en los registros de `deploy-web` debería llamar la atención si el técnico solo usa aws-cli con su clave?
- Si el atacante hubiera hecho `DeleteTrail` en vez de `StopLogging`, ¿qué cambiaría en la investigación? ¿Y si hubiera borrado el bucket de registros?
- ¿Qué diferencia hay entre desactivar una clave y adjuntar al usuario una política que lo deniega todo? ¿Cuándo usarías cada una?
