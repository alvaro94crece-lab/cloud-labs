# Entradas del modulo de red. Todo lo que cambia de una red a otra entra por
# aqui; dentro del modulo no hay ningun valor de la asesoria escrito a mano.

variable "nombre" {
  description = "Prefijo para la etiqueta Name de todos los recursos"
  type        = string
}

variable "cidr" {
  description = "Rango de la VPC, por ejemplo 10.30.0.0/16"
  type        = string

  validation {
    condition     = can(cidrhost(var.cidr, 0))
    error_message = "cidr tiene que ser un rango valido, por ejemplo 10.30.0.0/16."
  }
}

variable "region" {
  description = "Region, para formar el nombre de las zonas (region + letra)"
  type        = string
}

# Mapa nombre => datos. Se usa con for_each, asi que cada subred queda
# identificada por su nombre y no por su posicion (ver paso 6 del README).
#
#   publica : ruta por defecto al internet gateway
#   privada : ruta por defecto al NAT gateway, si se crea
#   aislada : solo la ruta local, ni entra ni sale nada de internet
variable "subredes" {
  description = "Subredes de la VPC"
  type = map(object({
    cidr = string
    zona = string
    tipo = string
  }))

  validation {
    condition     = alltrue([for s in values(var.subredes) : contains(["publica", "privada", "aislada"], s.tipo)])
    error_message = "El tipo de cada subred tiene que ser publica, privada o aislada."
  }

  validation {
    condition     = alltrue([for s in values(var.subredes) : can(cidrhost(s.cidr, 0))])
    error_message = "Alguna subred tiene un cidr que no es valido."
  }
}

variable "crear_nat" {
  description = "Crear un NAT gateway para las subredes privadas. Cuesta dinero en una cuenta real"
  type        = bool
  default     = false
}
