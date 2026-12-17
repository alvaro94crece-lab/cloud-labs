#!/usr/bin/env bash
#
# arrancar_emulador.sh - arranca moto y monta el escenario de la gestoria
#
# Hace de golpe el paso 2 del README:
#   - arranca moto_server en 127.0.0.1:5000 con el control de permisos IAM
#     activado (por defecto moto deja hacer todo a cualquiera);
#   - crea un usuario "admin" con todos los permisos, que es el que usas tu;
#   - crea los dos buckets de la gestoria con algunos ficheros;
#   - crea el usuario "nas-backup" con la politica que hay ahora en
#     produccion (politicas/nas-backup-actual.json) y le genera claves.
#
# Las claves que genera moto son aleatorias y solo valen para el emulador.
# Se guardan en /tmp/lab-iam/credentials con los perfiles "admin" y "nas".
#
#   ./scripts/arrancar_emulador.sh
#
# Autor: Alvaro Blanco Garay

set -euo pipefail

DIR_LAB=/tmp/lab-iam
PUERTO=5000
CUENTA=111122223333
REGION=eu-south-2
DIR_SCRIPT=$(cd "$(dirname "$0")" && pwd)
POLITICA_ACTUAL="$DIR_SCRIPT/../politicas/nas-backup-actual.json"

if ! command -v moto_server >/dev/null || ! command -v aws >/dev/null; then
    echo "falta moto_server o aws (pip install 'moto[server]' awscli)" >&2
    exit 1
fi

# Ojo: para ver si el puerto esta abierto se usa /dev/tcp y no curl. Una
# peticion HTTP contaria como una de las 3 peticiones sin autenticar.
puerto_abierto() { (exec 3<>"/dev/tcp/127.0.0.1/$PUERTO") 2>/dev/null; }

if puerto_abierto; then
    echo "ya hay algo escuchando en el puerto $PUERTO." >&2
    echo "si es un emulador de antes, paralo con ./scripts/parar_emulador.sh" >&2
    exit 1
fi

mkdir -p "$DIR_LAB"
: > "$DIR_LAB/credentials"
chmod 600 "$DIR_LAB/credentials"
printf '[default]\nregion = %s\noutput = json\n\n[profile admin]\nregion = %s\noutput = json\n\n[profile nas]\nregion = %s\noutput = json\n' \
    "$REGION" "$REGION" "$REGION" > "$DIR_LAB/config"

# INITIAL_NO_AUTH_ACTION_COUNT=3: las 3 primeras peticiones se aceptan sin
# comprobar nada (las usamos para crear el admin). A partir de la cuarta,
# moto exige claves validas y evalua las politicas IAM como haria AWS.
# MOTO_ACCOUNT_ID cambia la cuenta por defecto (123456789012) por la de
# los ejemplos de la documentacion de AWS.
INITIAL_NO_AUTH_ACTION_COUNT=3 MOTO_ACCOUNT_ID=$CUENTA \
    nohup moto_server -H 127.0.0.1 -p "$PUERTO" > "$DIR_LAB/moto.log" 2>&1 &
echo $! > "$DIR_LAB/moto.pid"

for _ in $(seq 1 30); do
    puerto_abierto && break
    sleep 0.5
done

# Claves en variables de entorno tendrian prioridad sobre los perfiles
unset AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY AWS_SESSION_TOKEN
export AWS_SHARED_CREDENTIALS_FILE="$DIR_LAB/credentials"
export AWS_CONFIG_FILE="$DIR_LAB/config"
export AWS_ENDPOINT_URL="http://127.0.0.1:$PUERTO"
export AWS_PAGER=""

# Las tres peticiones "gratis". Las claves de aqui no se comprueban, pero
# aws-cli necesita que existan.
admin_sin_auth() {
    env -u AWS_PROFILE AWS_ACCESS_KEY_ID=bootstrap AWS_SECRET_ACCESS_KEY=bootstrap \
        AWS_DEFAULT_REGION=$REGION aws "$@"
}
admin_sin_auth iam create-user --user-name admin > /dev/null
admin_sin_auth iam put-user-policy --user-name admin --policy-name AdministradorLab \
    --policy-document '{"Version":"2012-10-17","Statement":[{"Effect":"Allow","Action":"*","Resource":"*"}]}'
admin_sin_auth iam create-access-key --user-name admin \
    --query 'AccessKey.[AccessKeyId,SecretAccessKey]' --output text |
    awk '{printf "[admin]\naws_access_key_id = %s\naws_secret_access_key = %s\n\n", $1, $2}' \
    >> "$DIR_LAB/credentials"

export AWS_PROFILE=admin

# Buckets de la gestoria
aws s3api create-bucket --bucket gestoria-copias-nas \
    --create-bucket-configuration LocationConstraint=$REGION > /dev/null
aws s3api create-bucket --bucket gestoria-facturas \
    --create-bucket-configuration LocationConstraint=$REGION > /dev/null

# Contenido de ejemplo. Son ficheros de texto pequeños, no hace falta mas.
tmp=$(mktemp -d)
for dia in 2026-12-14 2026-12-15 2026-12-16; do
    echo "copia nocturna del NAS del $dia (contenido de ejemplo)" > "$tmp/copia.tar.zst"
    aws s3 cp "$tmp/copia.tar.zst" "s3://gestoria-copias-nas/nas01/$dia/copia.tar.zst" --only-show-errors
done
echo "Factura F-2026-0412 - Cliente Ejemplo S.L. - 1.250,00 EUR (dato ficticio)" > "$tmp/F-2026-0412.pdf"
aws s3 cp "$tmp/F-2026-0412.pdf" s3://gestoria-facturas/2026/F-2026-0412.pdf --only-show-errors
rm -rf "$tmp"

# Usuario del NAS con la politica que hay ahora mismo
aws iam create-user --user-name nas-backup > /dev/null
aws iam put-user-policy --user-name nas-backup --policy-name CopiasNAS \
    --policy-document "file://$POLITICA_ACTUAL"
aws iam create-access-key --user-name nas-backup \
    --query 'AccessKey.[AccessKeyId,SecretAccessKey]' --output text |
    awk '{printf "[nas]\naws_access_key_id = %s\naws_secret_access_key = %s\n\n", $1, $2}' \
    >> "$DIR_LAB/credentials"

echo "emulador listo en http://127.0.0.1:$PUERTO (cuenta $CUENTA, region $REGION)"
echo "perfiles: admin (todo) y nas (usuario nas-backup)"
echo "carga el entorno con: source scripts/entorno.sh"
