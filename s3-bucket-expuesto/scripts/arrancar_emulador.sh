#!/usr/bin/env bash
#
# arrancar_emulador.sh - arranca moto y monta el bucket de la inmobiliaria
#
# Crea el bucket tal y como se lo encuentra uno en el escenario, con sus
# fallos. Los objetos son ficheros de relleno con el mismo nombre y tamaño
# que aparecen en los registros de acceso (datos/inventario.csv).
#
#   ./scripts/arrancar_emulador.sh
#
# Autor: Alvaro Blanco Garay

set -euo pipefail

DIR_LAB=/tmp/lab-s3
PUERTO=5002
DIR_RAIZ=$(cd "$(dirname "$0")/.." && pwd)

if ! command -v moto_server >/dev/null || ! command -v aws >/dev/null; then
    echo "falta moto_server o aws (pip install 'moto[server]' awscli)" >&2
    exit 1
fi

puerto_abierto() { (exec 3<>"/dev/tcp/127.0.0.1/$PUERTO") 2>/dev/null; }

if puerto_abierto; then
    echo "ya hay algo en el puerto $PUERTO; paralo con ./scripts/parar_emulador.sh" >&2
    exit 1
fi

mkdir -p "$DIR_LAB/objetos"
MOTO_ACCOUNT_ID=111122223333 \
    nohup moto_server -H 127.0.0.1 -p "$PUERTO" > "$DIR_LAB/moto.log" 2>&1 &
echo $! > "$DIR_LAB/moto.pid"
for _ in $(seq 1 40); do
    puerto_abierto && break
    sleep 0.5
done

# shellcheck source=/dev/null
source "$DIR_RAIZ/scripts/entorno.sh"

# Un fichero por linea del inventario: una primera linea legible y relleno
# de espacios hasta llegar al tamaño que toca.
total=0
while IFS=, read -r clave bytes; do
    [[ "$clave" == clave ]] && continue
    destino="$DIR_LAB/objetos/$clave"
    mkdir -p "$(dirname "$destino")"
    linea="FICTICIO - $clave"
    printf '%s\n%*s' "$linea" "$((bytes - ${#linea} - 1))" '' > "$destino"
    total=$((total + 1))
done < "$DIR_RAIZ/datos/inventario.csv"

aws s3api create-bucket --bucket "$WEB" \
    --create-bucket-configuration "LocationConstraint=$AWS_DEFAULT_REGION" > /dev/null
# Es un bucket antiguo: ACL activas y sin Block Public Access. Los buckets
# creados desde abril de 2023 nacen al reves en las dos cosas.
aws s3api put-bucket-ownership-controls --bucket "$WEB" \
    --ownership-controls 'Rules=[{ObjectOwnership=ObjectWriter}]'
aws s3 sync "$DIR_LAB/objetos" "s3://$WEB" --only-show-errors
aws s3api put-object-acl --bucket "$WEB" --acl public-read \
    --key documentos/2026/cliente-0391/contrato-arras.pdf
aws s3api put-bucket-policy --bucket "$WEB" \
    --policy "file://$DIR_RAIZ/politicas/web-actual.json"
rm -rf "$DIR_LAB/objetos"

echo "emulador listo en $AWS_ENDPOINT_URL (cuenta 111122223333, region $AWS_DEFAULT_REGION)"
echo "bucket $WEB con $total objetos"
echo "carga el entorno con: source scripts/entorno.sh"
