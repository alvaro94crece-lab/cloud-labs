#!/usr/bin/env bash
#
# parar_emulador.sh - para moto y borra /tmp/lab-s3
#
# Autor: Alvaro Blanco Garay

DIR_LAB=/tmp/lab-s3

if [[ -f "$DIR_LAB/moto.pid" ]]; then
    kill "$(cat "$DIR_LAB/moto.pid")" 2>/dev/null && echo "moto parado"
fi
rm -rf "$DIR_LAB"
echo "borrado $DIR_LAB"
