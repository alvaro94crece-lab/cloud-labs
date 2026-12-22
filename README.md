# cloud-labs

Laboratorios de cloud: identidades y permisos (IAM), redes en la nube, almacenamiento, infraestructura como código y seguridad cloud. Se trabaja sobre todo con AWS y Azure. Cuando no hace falta una cuenta real, los labs usan emuladores locales para que se puedan hacer sin gastar dinero.

## Labs

| Carpeta | De qué va |
|---|---|
| [iam-minimo-privilegio-s3](iam-minimo-privilegio-s3/README.md) | Revisar la política IAM de un NAS que sube copias a S3, demostrar el riesgo, dejarla en mínimo privilegio y proteger las copias con versionado. Con emulador (moto), sin cuenta de AWS |
| [vpc-subred-privada-expuesta](vpc-subred-privada-expuesta/README.md) | Una base de datos en una "subred privada" a la que se llega desde internet: tablas de rutas, security groups, NACL y NAT gateway, con un script que sigue el camino del paquete y la red final en CloudFormation. Con emulador (moto), sin cuenta de AWS |
| [s3-bucket-expuesto](s3-bucket-expuesto/README.md) | Investigar un bucket de S3 que servía nóminas y copias además de las fotos de la web: registros de acceso, quién entró y qué se llevó, política frente a ACL, Block Public Access, versionado y ciclo de vida. Con emulador (moto), sin cuenta de AWS |
| [cloudtrail-claves-filtradas](cloudtrail-claves-filtradas/README.md) | Unas claves de AWS pegadas en un foro acaban en un usuario administrador y dos instancias que nadie ha creado: reconstruir el ataque con CloudTrail y el historial de eventos (incluido el rato con el trail parado), contener sin perder evidencias y dejar avisos con EventBridge. Con emulador (moto), sin cuenta de AWS |
