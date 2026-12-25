# Flow logs de la VPC hacia el bucket que ya existia (paso 8).
#
# El bucket se creo a mano desde la consola. El bloque import le dice a
# OpenTofu que lo adopte en el estado en vez de intentar crearlo, que fallaria
# porque el nombre ya esta cogido. Una vez importado, este bloque se puede
# dejar (no hace nada) o borrar.
#
# Se copia a infra/ en el paso 8:  cp extra/flowlogs.tf infra/

import {
  to = aws_s3_bucket.flowlogs
  id = "asesoria-flowlogs-111122223333"
}

resource "aws_s3_bucket" "flowlogs" {
  bucket = "asesoria-flowlogs-111122223333"
  tags   = { Name = "asesoria-flowlogs" }
}

resource "aws_s3_bucket_public_access_block" "flowlogs" {
  bucket                  = aws_s3_bucket.flowlogs.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

# Los flow logs no se guardan para siempre: a los 90 dias se borran
resource "aws_s3_bucket_lifecycle_configuration" "flowlogs" {
  bucket = aws_s3_bucket.flowlogs.id

  rule {
    id     = "borrar-a-90-dias"
    status = "Enabled"
    filter {}
    expiration {
      days = 90
    }
  }
}

resource "aws_flow_log" "vpc" {
  vpc_id               = module.red.vpc_id
  traffic_type         = "ALL"
  log_destination_type = "s3"
  log_destination      = aws_s3_bucket.flowlogs.arn
  tags                 = { Name = "flowlogs-asesoria" }
}
