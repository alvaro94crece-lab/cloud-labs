#!/usr/bin/env bash
#
# estado_cuenta.sh - foto rapida de lo que importa en este incidente
#
# Usuarios IAM con sus politicas y claves, estado del trail, instancias en
# marcha y security groups con SSH abierto a internet. Se lanza antes de
# contener y despues, para comparar.
#
#   ./scripts/estado_cuenta.sh
#
# Las claves se muestran con el ID que tienen en los registros, no con el del
# emulador, para que se puedan cruzar con la linea temporal.
#
# Autor: Alvaro Blanco Garay

set -euo pipefail

DIR_RAIZ=$(cd "$(dirname "$0")/.." && pwd)
# shellcheck source=/dev/null
source "$DIR_RAIZ/scripts/entorno.sh"
REGIONES="us-east-1 eu-south-2"

clave_reg() {  # traduce un ID del emulador al de los registros
    awk -F, -v c="$1" '$3 == c { print $2 }' "$DIR_LAB/claves.csv"
}

echo "== Usuarios IAM"
for u in $(aws iam list-users --query 'Users[].UserName' --output text); do
    gest=$(aws iam list-attached-user-policies --user-name "$u" \
        --query 'AttachedPolicies[].PolicyName' --output text)
    inl=$(aws iam list-user-policies --user-name "$u" --query 'PolicyNames' --output text)
    printf '%-12s gestionadas: %s | en linea: %s\n' "$u" "${gest:--}" "${inl:--}"
    aws iam list-access-keys --user-name "$u" \
        --query 'AccessKeyMetadata[].[AccessKeyId,Status]' --output text |
        while read -r id estado; do
            printf '%-12s   clave %-26s %s\n' "" "$(clave_reg "$id")" "$estado"
        done
done

echo
echo "== CloudTrail"
aws cloudtrail get-trail-status --name "$TRAIL" --query IsLogging --output text |
    sed "s/^/$TRAIL registrando: /"

for r in $REGIONES; do
    echo
    echo "== EC2 en $r"
    inst=$(aws ec2 describe-instances --region "$r" \
        --filters Name=instance-state-name,Values=pending,running,stopped \
        --query 'Reservations[].Instances[].[InstanceType,KeyName,State.Name]' --output text)
    if [[ -n "$inst" ]]; then
        sort <<< "$inst" | uniq -c | sed 's/^ */instancias: /'
    else
        echo "instancias: ninguna"
    fi
    sgs=$(aws ec2 describe-security-groups --region "$r" \
        --filters Name=ip-permission.from-port,Values=22 Name=ip-permission.cidr,Values=0.0.0.0/0 \
        --query 'SecurityGroups[].GroupName' --output text)
    echo "SSH abierto a internet: ${sgs:-ninguno}"
done
