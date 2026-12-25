# Raiz: llama al modulo de red con los datos de la asesoria

module "red" {
  source = "./modulos/red"

  nombre    = var.nombre
  cidr      = var.cidr_vpc
  region    = var.region
  subredes  = var.subredes
  crear_nat = var.crear_nat
}
