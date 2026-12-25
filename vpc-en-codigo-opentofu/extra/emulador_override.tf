# Ajustes del proveedor que solo hacen falta con el emulador.
#
# Se copia a infra/ en el paso 1:  cp extra/emulador_override.tf infra/
#
# OpenTofu mezcla los ficheros que acaban en _override.tf con el resto: los
# argumentos de aqui se anaden al bloque provider "aws" de proveedor.tf (o lo
# sustituyen si ya estaban). Asi proveedor.tf queda igual para una cuenta real
# y este fichero no se sube nunca (esta en el .gitignore).

provider "aws" {
  # Con el emulador los buckets se piden como localhost:5003/bucket y no como
  # bucket.localhost:5003, que habria que resolver por DNS
  s3_use_path_style = true
}
