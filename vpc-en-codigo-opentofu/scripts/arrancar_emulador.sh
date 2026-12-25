#!/usr/bin/env bash
#
# arrancar_emulador.sh - arranca moto y deja la cuenta como la encuentra uno
#
# Crea lo que ya existia antes de pasar la red a codigo, hecho a mano:
#   - asesoria-tfstate-111122223333: bucket para guardar el estado (paso 9)
#   - asesoria-flowlogs-111122223333: bucket de flow logs que creo el
#     proveedor anterior desde la consola (paso 8)
#
#   ./scripts/arrancar_emulador.sh
#
# Autor: Alvaro Blanco Garay

set -euo pipefail

DIR_LAB=/tmp/lab-tofu
PUERTO=5003
CUENTA=111122223333
DIR_SCRIPT=$(cd "$(dirname "$0")" && pwd)

if ! command -v moto_server >/dev/null || ! command -v aws >/dev/null; then
    echo "falta moto_server o aws (pip install 'moto[server]' awscli)" >&2
    exit 1
fi

# El proveedor de AWS llama a S3 Control en CUENTA.localhost (paso 8)
if ! getent hosts "$CUENTA.localhost" >/dev/null; then
    echo "aviso: $CUENTA.localhost no resuelve; el paso 8 fallara." >&2
    echo "  arreglo: echo '127.0.0.1 $CUENTA.localhost' | sudo tee -a /etc/hosts" >&2
fi

puerto_abierto() { (exec 3<>"/dev/tcp/127.0.0.1/$PUERTO") 2>/dev/null; }

if puerto_abierto; then
    echo "ya hay algo en el puerto $PUERTO; paralo con ./scripts/parar_emulador.sh" >&2
    exit 1
fi

mkdir -p "$DIR_LAB"
MOTO_ACCOUNT_ID=$CUENTA \
    nohup moto_server -H 127.0.0.1 -p "$PUERTO" > "$DIR_LAB/moto.log" 2>&1 &
echo $! > "$DIR_LAB/moto.pid"
for _ in $(seq 1 40); do
    puerto_abierto && break
    sleep 0.5
done
puerto_abierto || { echo "moto no arranca, mira $DIR_LAB/moto.log" >&2; exit 1; }

# shellcheck source=/dev/null
source "$DIR_SCRIPT/entorno.sh"

crear_bucket() {
    aws s3api create-bucket --bucket "$1" \
        --create-bucket-configuration "LocationConstraint=$AWS_REGION" > /dev/null
}

# Bucket del estado: versionado (para poder volver a un estado anterior si
# alguien lo rompe) y sin acceso publico
crear_bucket "asesoria-tfstate-$CUENTA"
aws s3api put-bucket-versioning --bucket "asesoria-tfstate-$CUENTA" \
    --versioning-configuration Status=Enabled
aws s3api put-public-access-block --bucket "asesoria-tfstate-$CUENTA" \
    --public-access-block-configuration \
    BlockPublicAcls=true,IgnorePublicAcls=true,BlockPublicPolicy=true,RestrictPublicBuckets=true

# Bucket de flow logs creado a mano, con algun fichero ya dentro
crear_bucket "asesoria-flowlogs-$CUENTA"
aws s3api put-bucket-tagging --bucket "asesoria-flowlogs-$CUENTA" \
    --tagging 'TagSet=[{Key=Creado,Value=consola}]'
printf 'version account-id interface-id srcaddr dstaddr srcport dstport protocol packets bytes start end action log-status\n' \
    | aws s3 cp - "s3://asesoria-flowlogs-$CUENTA/antiguos/leeme.txt" > /dev/null

echo "emulador listo en $AWS_ENDPOINT_URL (cuenta $CUENTA, region $AWS_REGION)"
echo "buckets: asesoria-tfstate-$CUENTA, asesoria-flowlogs-$CUENTA"
echo "carga el entorno con: source scripts/entorno.sh"
