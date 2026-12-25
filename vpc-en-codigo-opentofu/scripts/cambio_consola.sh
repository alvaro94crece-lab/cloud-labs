#!/usr/bin/env bash
#
# cambio_consola.sh - simula a alguien tocando la red desde la consola
#
# Hace dos cambios "para una prueba rapida" sobre la red que ya gestiona
# OpenTofu (paso 7):
#   1. Activa la IP publica automatica en la subred de datos.
#   2. Anade al grupo asesoria-web una regla de SSH abierta a todo internet.
#
#   ./scripts/cambio_consola.sh
#
# Autor: Alvaro Blanco Garay

set -euo pipefail

DIR_SCRIPT=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=/dev/null
source "$DIR_SCRIPT/entorno.sh"

subred=$(aws ec2 describe-subnets --filters Name=tag:Name,Values=datos-a \
    --query 'Subnets[0].SubnetId' --output text)
sg=$(aws ec2 describe-security-groups --filters Name=group-name,Values=asesoria-web \
    --query 'SecurityGroups[0].GroupId' --output text)

aws ec2 modify-subnet-attribute --subnet-id "$subred" --map-public-ip-on-launch
aws ec2 authorize-security-group-ingress --group-id "$sg" \
    --ip-permissions 'IpProtocol=tcp,FromPort=22,ToPort=22,IpRanges=[{CidrIp=0.0.0.0/0,Description=prueba}]' \
    > /dev/null

echo "cambiado a mano: datos-a reparte IP publica y asesoria-web tiene SSH abierto a 0.0.0.0/0"
