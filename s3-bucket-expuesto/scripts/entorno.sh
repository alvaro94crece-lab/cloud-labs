# shellcheck shell=bash
#
# entorno.sh - variables para que aws-cli y boto3 hablen con el emulador
#
# No se ejecuta, se carga en la shell actual:
#
#   source scripts/entorno.sh
#
# Las claves son de mentira: moto, tal y como se arranca en este lab, no las
# comprueba. Tu ~/.aws no se toca.
#
# Autor: Alvaro Blanco Garay

unset AWS_PROFILE AWS_SESSION_TOKEN
export AWS_ACCESS_KEY_ID=emulador
export AWS_SECRET_ACCESS_KEY=emulador
export AWS_DEFAULT_REGION=eu-south-2
export AWS_ENDPOINT_URL=http://127.0.0.1:5002
export AWS_PAGER=""

# Atajos del lab: los dos buckets y la URL publica del primero
export WEB=inmobiliaria-ejemplo-web
export PRIVADO=inmobiliaria-ejemplo-privado
export URL_WEB="$AWS_ENDPOINT_URL/$WEB"
