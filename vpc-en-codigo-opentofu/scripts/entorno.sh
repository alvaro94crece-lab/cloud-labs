# shellcheck shell=bash
#
# entorno.sh - variables para que aws-cli y OpenTofu hablen con el emulador
#
# No se ejecuta, se carga en la shell actual:
#
#   source scripts/entorno.sh
#
# El proveedor de AWS de OpenTofu lee AWS_ENDPOINT_URL igual que aws-cli, asi
# que el codigo de infra/ no sabe que hay un emulador detras. Las claves son
# de mentira; al estar en variables de entorno mandan sobre tu ~/.aws.
#
# Se usa localhost y no 127.0.0.1 porque el proveedor de AWS, para leer las
# etiquetas de un bucket, llama a S3 Control en CUENTA.localhost:5003. Ese
# nombre tiene que resolver a 127.0.0.1 (ver requisitos del README).
#
# Autor: Alvaro Blanco Garay

unset AWS_PROFILE AWS_SESSION_TOKEN
export AWS_ACCESS_KEY_ID=emulador
export AWS_SECRET_ACCESS_KEY=emulador
export AWS_REGION=eu-south-2
export AWS_DEFAULT_REGION=eu-south-2
export AWS_ENDPOINT_URL=http://localhost:5003
export AWS_PAGER=""
# Sin esto OpenTofu intenta conectarse a su servicio de comprobacion de
# versiones en cada init
export CHECKPOINT_DISABLE=1
