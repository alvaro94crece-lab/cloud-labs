# Variables de la raiz. Los valores de la asesoria estan en terraform.tfvars.

variable "region" {
  type    = string
  default = "eu-south-2"
}

variable "entorno" {
  type    = string
  default = "prod"
}

variable "nombre" {
  type = string
}

variable "cidr_vpc" {
  type = string
}

variable "subredes" {
  type = map(object({
    cidr = string
    zona = string
    tipo = string
  }))
}

variable "ip_oficina" {
  description = "IP publica de la oficina, unica desde la que se permite SSH"
  type        = string

  validation {
    condition     = endswith(var.ip_oficina, "/32")
    error_message = "ip_oficina tiene que ser una sola direccion, acabada en /32."
  }
}

variable "crear_nat" {
  type    = bool
  default = false
}
