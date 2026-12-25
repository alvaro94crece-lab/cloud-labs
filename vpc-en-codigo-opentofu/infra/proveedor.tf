# Proveedor de AWS. No hay ni claves ni direccion del emulador: el proveedor
# las saca de las variables de entorno (scripts/entorno.sh carga las del
# emulador). Con una cuenta real se usa este mismo fichero sin tocarlo.

provider "aws" {
  region = var.region

  # Etiquetas que se ponen solas en todo lo que se crea. Sirven para saber
  # en la consola que un recurso lo gestiona OpenTofu y no se toca a mano.
  default_tags {
    tags = {
      Proyecto   = "red-asesoria"
      Entorno    = var.entorno
      Gestionado = "opentofu"
    }
  }
}
