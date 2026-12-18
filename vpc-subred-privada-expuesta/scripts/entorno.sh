# shellcheck shell=bash
#
# entorno.sh - variables para que aws-cli y boto3 hablen con el emulador
#
# No se ejecuta, se carga en la shell actual:
#
#   source scripts/entorno.sh
#
# Las claves son de mentira: moto, tal y como se arranca en este lab, no las
# comprueba. Al estar en variables de entorno mandan sobre tu ~/.aws, que no
# se toca.
#
# Autor: Alvaro Blanco Garay

unset AWS_PROFILE AWS_SESSION_TOKEN
export AWS_ACCESS_KEY_ID=emulador
export AWS_SECRET_ACCESS_KEY=emulador
export AWS_DEFAULT_REGION=eu-south-2
export AWS_ENDPOINT_URL=http://127.0.0.1:5001
export AWS_PAGER=""

# recurso TIPO NOMBRE: devuelve el identificador de un recurso a partir de su
# etiqueta Name. Los id de AWS son aleatorios, asi que el README no los puede
# llevar escritos.
#
#   recurso subnet privada-b   ->  subnet-0a1b2c...
#
# Tipos: vpc, subnet, route-table, security-group, network-acl, instance,
# internet-gateway
recurso() {
    aws ec2 describe-tags \
        --filters "Name=resource-type,Values=$1" "Name=key,Values=Name" "Name=value,Values=$2" \
        --query 'Tags[0].ResourceId' --output text
}
