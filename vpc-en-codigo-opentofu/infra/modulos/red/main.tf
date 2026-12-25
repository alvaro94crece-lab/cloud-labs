# Modulo de red: VPC, subredes en tres niveles, internet gateway, NAT opcional
# y una tabla de rutas por tipo de subred.

locals {
  publicas = { for k, s in var.subredes : k => s if s.tipo == "publica" }
  # El NAT va en la primera subred publica por orden alfabetico. Con una sola
  # zona de NAT se ahorra dinero; si esa zona cae, las privadas se quedan sin
  # salida. En produccion seria uno por zona.
  subred_nat = length(local.publicas) > 0 ? sort(keys(local.publicas))[0] : null
}

resource "aws_vpc" "this" {
  cidr_block           = var.cidr
  enable_dns_support   = true
  enable_dns_hostnames = true

  tags = { Name = var.nombre }
}

resource "aws_internet_gateway" "this" {
  vpc_id = aws_vpc.this.id
  tags   = { Name = "igw-${var.nombre}" }
}

resource "aws_subnet" "this" {
  for_each = var.subredes

  vpc_id            = aws_vpc.this.id
  cidr_block        = each.value.cidr
  availability_zone = "${var.region}${each.value.zona}"
  # Solo las publicas reparten IP publica al lanzar una maquina
  map_public_ip_on_launch = each.value.tipo == "publica"

  tags = {
    Name = each.key
    Tipo = each.value.tipo
  }
}

# La tabla principal se queda sin salida a internet. Una subred que alguien
# cree a mano y no asocie a nada nace aislada, no publica.
resource "aws_default_route_table" "this" {
  default_route_table_id = aws_vpc.this.default_route_table_id
  tags                   = { Name = "rt-principal-${var.nombre}" }
}

# El grupo de seguridad por defecto, sin ninguna regla. Si alguien lanza una
# maquina sin elegir grupo, no tiene trafico.
resource "aws_default_security_group" "this" {
  vpc_id = aws_vpc.this.id
  tags   = { Name = "sg-default-${var.nombre}" }
}

resource "aws_eip" "nat" {
  count  = var.crear_nat && local.subred_nat != null ? 1 : 0
  domain = "vpc"
  tags   = { Name = "eip-nat-${var.nombre}" }
}

resource "aws_nat_gateway" "this" {
  count         = length(aws_eip.nat)
  allocation_id = aws_eip.nat[0].id
  subnet_id     = aws_subnet.this[local.subred_nat].id
  tags          = { Name = "nat-${var.nombre}" }

  # Sin el internet gateway el NAT no tiene por donde salir
  depends_on = [aws_internet_gateway.this]
}

# Una tabla por tipo. "aislada" no lleva ninguna ruta: solo la local, que
# AWS pone siempre.
resource "aws_route_table" "this" {
  for_each = toset(["publica", "privada", "aislada"])

  vpc_id = aws_vpc.this.id
  tags   = { Name = "rt-${each.key}-${var.nombre}" }
}

resource "aws_route" "publica_internet" {
  route_table_id         = aws_route_table.this["publica"].id
  destination_cidr_block = "0.0.0.0/0"
  gateway_id             = aws_internet_gateway.this.id
}

resource "aws_route" "privada_nat" {
  count                  = length(aws_nat_gateway.this)
  route_table_id         = aws_route_table.this["privada"].id
  destination_cidr_block = "0.0.0.0/0"
  nat_gateway_id         = aws_nat_gateway.this[0].id
}

resource "aws_route_table_association" "this" {
  for_each = var.subredes

  subnet_id      = aws_subnet.this[each.key].id
  route_table_id = aws_route_table.this[each.value.tipo].id
}
