# Salidas: lo que se consulta con `tofu output`

output "vpc_id" {
  value = module.red.vpc_id
}

output "subredes" {
  value = module.red.subredes
}

output "nat_ip" {
  value = module.red.nat_ip
}

output "grupos_seguridad" {
  value = {
    web = aws_security_group.web.id
    app = aws_security_group.app.id
    bd  = aws_security_group.bd.id
  }
}
