#!/usr/bin/env bash
#
# arrancar_emulador.sh - arranca moto y deja la cuenta como estaba el 18 de
# diciembre a las 08:40, cuando salta la alerta de presupuesto
#
# Crea los usuarios IAM con sus claves y politicas, el trail parado, los
# buckets (el de CloudTrail con los registros dentro) y lo que el atacante
# dejo en us-east-1: un par de claves SSH, un security group y dos instancias.
#
#   ./scripts/arrancar_emulador.sh
#
# Autor: Alvaro Blanco Garay

set -euo pipefail

PUERTO=5003
DIR_RAIZ=$(cd "$(dirname "$0")/.." && pwd)
CUENTA=111122223333

if ! command -v moto_server >/dev/null || ! command -v aws >/dev/null; then
    echo "falta moto_server o aws (pip install 'moto[server]' awscli)" >&2
    exit 1
fi

puerto_abierto() { (exec 3<>"/dev/tcp/127.0.0.1/$PUERTO") 2>/dev/null; }

if puerto_abierto; then
    echo "ya hay algo en el puerto $PUERTO; paralo con ./scripts/parar_emulador.sh" >&2
    exit 1
fi

# shellcheck source=/dev/null
source "$DIR_RAIZ/scripts/entorno.sh"
mkdir -p "$DIR_LAB"

# MOTO_IAM_LOAD_MANAGED_POLICIES carga las politicas gestionadas por AWS,
# como AdministratorAccess. Sin ella no se pueden adjuntar.
MOTO_ACCOUNT_ID=$CUENTA MOTO_IAM_LOAD_MANAGED_POLICIES=true \
    nohup moto_server -H 127.0.0.1 -p "$PUERTO" > "$DIR_LAB/moto.log" 2>&1 &
echo $! > "$DIR_LAB/moto.pid"
for _ in $(seq 1 40); do
    puerto_abierto && break
    sleep 0.5
done
puerto_abierto || { echo "moto no arranca, mira $DIR_LAB/moto.log" >&2; exit 1; }

# --- Buckets. El de CloudTrail recibe los registros del lab tal cual.
for b in web copias cloudtrail; do
    aws s3api create-bucket --bucket "asesoria-ejemplo-$b" \
        --create-bucket-configuration "LocationConstraint=$AWS_DEFAULT_REGION" > /dev/null
done
aws s3 sync "$DIR_RAIZ/registros/trail" s3://asesoria-ejemplo-cloudtrail --only-show-errors

# --- Trail multirregion, solo eventos de gestion, y parado (StopLogging)
aws cloudtrail create-trail --name "$TRAIL" --s3-bucket-name asesoria-ejemplo-cloudtrail \
    --is-multi-region-trail --enable-log-file-validation > /dev/null
aws cloudtrail put-event-selectors --trail-name "$TRAIL" \
    --event-selectors '[{"ReadWriteType":"All","IncludeManagementEvents":true,"DataResources":[]}]' \
    > /dev/null
aws cloudtrail start-logging --name "$TRAIL"
aws cloudtrail stop-logging --name "$TRAIL"

# --- IAM
nueva_clave() {  # usuario, ID que tiene en los registros
    local id
    id=$(aws iam create-access-key --user-name "$1" --query AccessKey.AccessKeyId --output text)
    echo "$1,$2,$id" >> "$DIR_LAB/claves.csv"
}
echo "usuario,clave_registros,clave_emulador" > "$DIR_LAB/claves.csv"

ADMIN=arn:aws:iam::aws:policy/AdministratorAccess
aws iam create-policy --policy-name deploy-web-politica \
    --policy-document "file://$DIR_RAIZ/politicas/deploy-web-actual.json" > /dev/null

aws iam create-user --user-name ana.ruiz > /dev/null
aws iam attach-user-policy --user-name ana.ruiz --policy-arn "$ADMIN"

aws iam create-user --user-name deploy-web > /dev/null
aws iam attach-user-policy --user-name deploy-web \
    --policy-arn "arn:aws:iam::$CUENTA:policy/deploy-web-politica"
nueva_clave deploy-web AKIAIOSFODNN7EXAMPLE
nueva_clave deploy-web AKIAEXAMPLE2DEPLOYWB

aws iam create-user --user-name backup-nas > /dev/null
aws iam put-user-policy --user-name backup-nas --policy-name subir-copias --policy-document \
    '{"Version":"2012-10-17","Statement":[{"Effect":"Allow","Action":"s3:PutObject","Resource":"arn:aws:s3:::asesoria-ejemplo-copias/*"}]}'
nueva_clave backup-nas sin-actividad-en-registros

aws iam create-user --user-name soporte-aws > /dev/null
aws iam attach-user-policy --user-name soporte-aws --policy-arn "$ADMIN"
nueva_clave soporte-aws AKIAI44QH8DHBEXAMPLE

# --- Lo que creo el atacante en us-east-1
R=us-east-1
aws ec2 import-key-pair --region "$R" --key-name srv-mantenimiento \
    --public-key-material "fileb://$DIR_RAIZ/datos/srv-mantenimiento.pub" > /dev/null
vpc=$(aws ec2 describe-vpcs --region "$R" --filters Name=is-default,Values=true \
    --query 'Vpcs[0].VpcId' --output text)
sg=$(aws ec2 create-security-group --region "$R" --group-name default-ssh \
    --description "default ssh" --vpc-id "$vpc" --query GroupId --output text)
aws ec2 authorize-security-group-ingress --region "$R" --group-id "$sg" \
    --protocol tcp --port 22 --cidr 0.0.0.0/0 > /dev/null
aws ec2 run-instances --region "$R" --image-id ami-0abcdef1234567890 --count 2 \
    --instance-type c5.4xlarge --key-name srv-mantenimiento --security-group-ids "$sg" > /dev/null

echo "emulador listo en $AWS_ENDPOINT_URL (cuenta $CUENTA)"
echo "cuenta preparada como el 18 de diciembre a las 08:40 UTC"
echo "carga el entorno con: source scripts/entorno.sh"
