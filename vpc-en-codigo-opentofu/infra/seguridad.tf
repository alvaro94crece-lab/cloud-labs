# Grupos de seguridad de los tres niveles. Cada regla es un recurso aparte
# (aws_vpc_security_group_ingress_rule), que es lo que recomienda hoy el
# proveedor. Tiene una consecuencia que se ve en el paso 7: OpenTofu vigila
# las reglas que ha creado, no las que alguien anada a mano al grupo.

resource "aws_security_group" "web" {
  name        = "asesoria-web"
  description = "Servidor web publico"
  vpc_id      = module.red.vpc_id
  tags        = { Name = "asesoria-web" }
}

resource "aws_vpc_security_group_ingress_rule" "web_https" {
  security_group_id = aws_security_group.web.id
  description       = "HTTPS desde internet"
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
  cidr_ipv4         = "0.0.0.0/0"
}

resource "aws_vpc_security_group_ingress_rule" "web_ssh_oficina" {
  security_group_id = aws_security_group.web.id
  description       = "SSH solo desde la oficina"
  ip_protocol       = "tcp"
  from_port         = 22
  to_port           = 22
  cidr_ipv4         = var.ip_oficina
}

resource "aws_security_group" "app" {
  name        = "asesoria-app"
  description = "Aplicacion, solo accesible desde la web"
  vpc_id      = module.red.vpc_id
  tags        = { Name = "asesoria-app" }
}

# Sin description en las dos reglas que apuntan a otro grupo: el emulador no
# la guarda y el plan veria un cambio falso cada vez (en AWS no pasa).
resource "aws_vpc_security_group_ingress_rule" "app_desde_web" {
  security_group_id            = aws_security_group.app.id
  ip_protocol                  = "tcp"
  from_port                    = 8080
  to_port                      = 8080
  referenced_security_group_id = aws_security_group.web.id
}

resource "aws_security_group" "bd" {
  name        = "asesoria-bd"
  description = "PostgreSQL, solo accesible desde la aplicacion"
  vpc_id      = module.red.vpc_id
  tags        = { Name = "asesoria-bd" }
}

resource "aws_vpc_security_group_ingress_rule" "bd_desde_app" {
  security_group_id            = aws_security_group.bd.id
  ip_protocol                  = "tcp"
  from_port                    = 5432
  to_port                      = 5432
  referenced_security_group_id = aws_security_group.app.id
}

# Salida: todo permitido en los tres grupos. Se podria afinar, pero sin
# reglas de salida explicitas el grupo creado por OpenTofu no deja salir nada
# (el proveedor quita la regla de salida que AWS pone por defecto).
resource "aws_vpc_security_group_egress_rule" "salida" {
  for_each = {
    web = aws_security_group.web.id
    app = aws_security_group.app.id
    bd  = aws_security_group.bd.id
  }

  security_group_id = each.value
  description       = "Salida sin restricciones"
  ip_protocol       = "-1"
  cidr_ipv4         = "0.0.0.0/0"
}
