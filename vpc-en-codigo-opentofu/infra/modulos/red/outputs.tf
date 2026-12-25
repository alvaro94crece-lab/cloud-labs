# Salidas del modulo: lo que necesita quien lo usa para colgar cosas de la red

output "vpc_id" {
  value = aws_vpc.this.id
}

output "subredes" {
  description = "Nombre de subred => id"
  value       = { for k, s in aws_subnet.this : k => s.id }
}

output "nat_ip" {
  description = "IP publica de salida de las subredes privadas (null si no hay NAT)"
  value       = one(aws_eip.nat[*].public_ip)
}
