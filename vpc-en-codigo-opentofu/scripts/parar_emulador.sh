#!/usr/bin/env bash
#
# parar_emulador.sh - para moto y borra /tmp/lab-tofu
#
# Al parar moto se pierde todo lo creado. Si migraste el estado a S3 (paso 9)
# tambien se pierde, asi que despues de esto borra infra/.terraform para que
# el siguiente init empiece de cero.
#
# Autor: Alvaro Blanco Garay

DIR_LAB=/tmp/lab-tofu

if [[ -f "$DIR_LAB/moto.pid" ]]; then
    kill "$(cat "$DIR_LAB/moto.pid")" 2>/dev/null && echo "moto parado"
fi
rm -rf "$DIR_LAB"
echo "borrado $DIR_LAB"
