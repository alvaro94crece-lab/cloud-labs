# Versiones. use_lockfile en el backend S3 (paso 9) necesita OpenTofu 1.10 o
# Terraform 1.10 como minimo.

terraform {
  required_version = ">= 1.10"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }
}
