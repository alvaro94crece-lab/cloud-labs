# shellcheck shell=bash
#
# entorno.sh - variables para que aws-cli hable con el emulador del lab
#
# No se ejecuta, se carga en la shell actual:
#
#   source scripts/entorno.sh
#
# Las claves de abajo son de mentira: moto, tal y como se arranca en este lab,
# no las comprueba. Tu ~/.aws no se toca.
#
# Autor: Alvaro Blanco Garay

unset AWS_PROFILE AWS_SESSION_TOKEN
export AWS_ACCESS_KEY_ID=emulador
export AWS_SECRET_ACCESS_KEY=emulador
export AWS_DEFAULT_REGION=eu-south-2
export AWS_ENDPOINT_URL=http://127.0.0.1:5003
export AWS_PAGER=""

export DIR_LAB=/tmp/lab-cloudtrail
export TRAIL=trail-asesoria

# El emulador inventa sus propios IDs de clave de acceso, distintos de los
# que salen en los registros. Al arrancar se guarda la correspondencia en
# $DIR_LAB/claves.csv y esta funcion la consulta:
#
#   clave_emu AKIAIOSFODNN7EXAMPLE   ->  el ID que tiene esa clave en moto
clave_emu() {
    awk -F, -v c="$1" '$2 == c { print $3 }' "$DIR_LAB/claves.csv"
}
