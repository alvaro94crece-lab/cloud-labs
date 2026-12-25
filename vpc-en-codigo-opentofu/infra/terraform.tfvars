# Datos de la red de la asesoria. Es lo unico que cambia si se monta otra
# red igual (otra region, otro entorno).

nombre   = "asesoria"
cidr_vpc = "10.30.0.0/16"

# 10.30.0.x y 10.30.1.x publicas; 10.30.10.x aplicacion; 10.30.20.x datos
subredes = {
  "publica-a" = { cidr = "10.30.0.0/24", zona = "a", tipo = "publica" }
  "publica-b" = { cidr = "10.30.1.0/24", zona = "b", tipo = "publica" }
  "app-a"     = { cidr = "10.30.10.0/24", zona = "a", tipo = "privada" }
  "datos-a"   = { cidr = "10.30.20.0/24", zona = "a", tipo = "aislada" }
}

ip_oficina = "203.0.113.25/32"

# Ojo: en una cuenta real el NAT gateway y su IP publica se cobran por hora
# aunque no pase trafico. Se deja apagado y se enciende en el paso 6.
crear_nat = false
