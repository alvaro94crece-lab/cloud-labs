# Estado remoto en S3 (paso 9). Se copia a infra/:  cp extra/backend.tf infra/
#
# use_lockfile = true hace que OpenTofu cree un objeto terraform.tfstate.tflock
# junto al estado mientras trabaja. Si otra persona lanza un plan o un apply
# a la vez, se encuentra el bloqueo y espera o falla, en vez de pisar el
# estado. Antes esto exigia una tabla de DynamoDB; desde la version 1.10
# basta con el bucket.

terraform {
  backend "s3" {
    bucket       = "asesoria-tfstate-111122223333"
    key          = "red/terraform.tfstate"
    region       = "eu-south-2"
    encrypt      = true
    use_lockfile = true
  }
}
