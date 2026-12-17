#!/usr/bin/env bash
#
# parar_emulador.sh - para moto y borra /tmp/lab-iam
#
# Todo lo del emulador vive en memoria, asi que al pararlo desaparecen los
# buckets, los usuarios y las claves. No queda nada en tu ~/.aws.
#
# Autor: Alvaro Blanco Garay

DIR_LAB=/tmp/lab-iam

if [[ -f "$DIR_LAB/moto.pid" ]]; then
    kill "$(cat "$DIR_LAB/moto.pid")" 2>/dev/null && echo "moto parado"
fi
rm -rf "$DIR_LAB"
echo "borrado $DIR_LAB"
