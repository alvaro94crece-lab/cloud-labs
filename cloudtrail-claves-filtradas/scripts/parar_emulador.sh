#!/usr/bin/env bash
#
# parar_emulador.sh - para el moto del lab y borra lo que dejo en /tmp
#
# Autor: Alvaro Blanco Garay

set -euo pipefail
DIR_LAB=/tmp/lab-cloudtrail

if [[ -f "$DIR_LAB/moto.pid" ]] && kill "$(cat "$DIR_LAB/moto.pid")" 2>/dev/null; then
    echo "moto parado"
else
    echo "no habia ningun moto del lab en marcha"
fi
rm -rf "$DIR_LAB"
echo "borrado $DIR_LAB"
