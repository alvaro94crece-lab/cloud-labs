# shellcheck shell=bash
#
# entorno.sh - variables para que aws-cli hable con el emulador del lab
#
# No se ejecuta, se carga en la shell actual:
#
#   source scripts/entorno.sh
#
# Usa ficheros de credenciales y de configuracion propios del lab (en
# /tmp/lab-iam), asi que tu ~/.aws no se toca y no hay riesgo de lanzar
# un comando por error contra una cuenta real.
#
# Autor: Alvaro Blanco Garay

# Ojo: si hay claves en variables de entorno, aws-cli las usa antes que el
# perfil y el lab no funciona (o peor, apunta a otra cuenta). Se quitan.
unset AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY AWS_SESSION_TOKEN

export AWS_SHARED_CREDENTIALS_FILE=/tmp/lab-iam/credentials
export AWS_CONFIG_FILE=/tmp/lab-iam/config
export AWS_ENDPOINT_URL=http://127.0.0.1:5000
export AWS_PROFILE=admin
# Que aws-cli no use un paginador (less) para las salidas largas
export AWS_PAGER=""
