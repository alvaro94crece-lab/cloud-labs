#!/usr/bin/env bash
#
# parar_emulador.sh - para moto y borra /tmp/lab-vpc
#
# Autor: Alvaro Blanco Garay

DIR_LAB=/tmp/lab-vpc

if [[ -f "$DIR_LAB/moto.pid" ]]; then
    kill "$(cat "$DIR_LAB/moto.pid")" 2>/dev/null && echo "moto parado"
fi
rm -rf "$DIR_LAB"
echo "borrado $DIR_LAB"
