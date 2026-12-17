#!/usr/bin/env bash
#
# comprobar_permisos.sh - prueba que puede y que no puede hacer el NAS
#
# Lanza una bateria de operaciones con el perfil "nas" (usuario nas-backup)
# y dice PERMITIDO o DENEGADO en cada una. En la ultima columna pone lo que
# deberia salir con la politica minima, para que se vea de un vistazo si
# sobra o falta algo.
#
#   ./scripts/comprobar_permisos.sh
#
# Autor: Alvaro Blanco Garay

set -uo pipefail

DIR_SCRIPT=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=/dev/null
source "$DIR_SCRIPT/entorno.sh"
export AWS_PROFILE=nas

if ! (exec 3<>/dev/tcp/127.0.0.1/5000) 2>/dev/null; then
    echo "el emulador no esta arrancado (./scripts/arrancar_emulador.sh)" >&2
    exit 1
fi

tmp=$(mktemp)
echo "prueba de subida $(date +%F)" > "$tmp"
sobran=0
faltan=0

# prueba DESCRIPCION ESPERADO comando...
# ESPERADO es PERMITIDO o DENEGADO segun la politica minima.
prueba() {
    local desc=$1 esperado=$2 resultado marca=""
    shift 2
    if salida=$("$@" 2>&1); then
        resultado=PERMITIDO
    elif grep -Eq 'AccessDenied|\(403\)' <<< "$salida"; then
        resultado=DENEGADO
    else
        resultado="ERROR: $(tail -n1 <<< "$salida")"
    fi
    if [[ $resultado != "$esperado" ]]; then
        if [[ $resultado == PERMITIDO ]]; then
            marca="  <- sobra"
            sobran=$((sobran + 1))
        else
            marca="  <- falta"
            faltan=$((faltan + 1))
        fi
    fi
    printf '%-46s %-10s (esperado %s)%s\n' "$desc" "$resultado" "$esperado" "$marca"
}

echo "Identidad: $(aws sts get-caller-identity --query Arn --output text)"
echo
prueba "subir copia a nas01/"                PERMITIDO aws s3 cp --only-show-errors "$tmp" s3://gestoria-copias-nas/nas01/prueba.txt
prueba "listar copias del NAS"               PERMITIDO aws s3 ls s3://gestoria-copias-nas/nas01/
prueba "subir fuera de nas01/"               DENEGADO  aws s3 cp --only-show-errors "$tmp" s3://gestoria-copias-nas/otra-carpeta/prueba.txt
prueba "descargar una copia"                 DENEGADO  aws s3 cp --only-show-errors s3://gestoria-copias-nas/nas01/2026-12-14/copia.tar.zst "$tmp.desc"
prueba "borrar una copia"                    DENEGADO  aws s3 rm --only-show-errors s3://gestoria-copias-nas/nas01/prueba.txt
prueba "listar todos los buckets"            DENEGADO  aws s3 ls
prueba "leer facturas"                       DENEGADO  aws s3 cp --only-show-errors s3://gestoria-facturas/2026/F-2026-0412.pdf "$tmp.desc"
prueba "cambiar la politica del bucket"      DENEGADO  aws s3api put-bucket-policy --bucket gestoria-copias-nas --policy '{"Version":"2012-10-17","Statement":[{"Effect":"Allow","Principal":"*","Action":"s3:GetObject","Resource":"arn:aws:s3:::gestoria-copias-nas/*"}]}'
prueba "listar usuarios IAM"                 DENEGADO  aws iam list-users

rm -f "$tmp" "$tmp.desc"
echo
echo "permisos que sobran: $sobran   permisos que faltan: $faltan"
[[ $sobran -eq 0 && $faltan -eq 0 ]]
