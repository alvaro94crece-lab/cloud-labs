#!/usr/bin/env bash
#
# arrancar_emulador.sh - arranca moto y monta la VPC de la clinica
#
# Crea la red tal y como se la encuentra uno en el escenario, con sus fallos.
# Si quieres investigar sin pistas, no leas este fichero hasta terminar.
#
#   ./scripts/arrancar_emulador.sh
#
# Autor: Alvaro Blanco Garay

set -euo pipefail

DIR_LAB=/tmp/lab-vpc
PUERTO=5001
DIR_SCRIPT=$(cd "$(dirname "$0")" && pwd)

if ! command -v moto_server >/dev/null || ! command -v aws >/dev/null; then
    echo "falta moto_server o aws (pip install 'moto[server]' awscli)" >&2
    exit 1
fi

puerto_abierto() { (exec 3<>"/dev/tcp/127.0.0.1/$PUERTO") 2>/dev/null; }

if puerto_abierto; then
    echo "ya hay algo en el puerto $PUERTO; paralo con ./scripts/parar_emulador.sh" >&2
    exit 1
fi

mkdir -p "$DIR_LAB"
MOTO_ACCOUNT_ID=111122223333 \
    nohup moto_server -H 127.0.0.1 -p "$PUERTO" > "$DIR_LAB/moto.log" 2>&1 &
echo $! > "$DIR_LAB/moto.pid"
for _ in $(seq 1 40); do
    puerto_abierto && break
    sleep 0.5
done

# shellcheck source=/dev/null
source "$DIR_SCRIPT/entorno.sh"

# Crea un recurso, le pone nombre y devuelve su id
nombre() { aws ec2 create-tags --resources "$1" --tags "Key=Name,Value=$2"; }

vpc=$(aws ec2 create-vpc --cidr-block 10.20.0.0/16 --query Vpc.VpcId --output text)
nombre "$vpc" clinica
igw=$(aws ec2 create-internet-gateway --query InternetGateway.InternetGatewayId --output text)
nombre "$igw" igw-clinica
aws ec2 attach-internet-gateway --internet-gateway-id "$igw" --vpc-id "$vpc"

subred() { # NOMBRE CIDR ZONA
    local s
    s=$(aws ec2 create-subnet --vpc-id "$vpc" --cidr-block "$2" \
        --availability-zone "eu-south-2$3" --query Subnet.SubnetId --output text)
    nombre "$s" "$1"
    echo "$s"
}
pub_a=$(subred publica-a 10.20.0.0/24 a)
pub_b=$(subred publica-b 10.20.1.0/24 b)
priv_a=$(subred privada-a 10.20.10.0/24 a)
priv_b=$(subred privada-b 10.20.11.0/24 b)
for s in "$pub_a" "$pub_b" "$priv_b"; do
    aws ec2 modify-subnet-attribute --subnet-id "$s" --map-public-ip-on-launch
done

# Tabla principal de la VPC y tabla privada
rt_main=$(aws ec2 describe-route-tables \
    --filters "Name=vpc-id,Values=$vpc" "Name=association.main,Values=true" \
    --query 'RouteTables[0].RouteTableId' --output text)
nombre "$rt_main" rt-principal
aws ec2 create-route --route-table-id "$rt_main" \
    --destination-cidr-block 0.0.0.0/0 --gateway-id "$igw" > /dev/null
rt_priv=$(aws ec2 create-route-table --vpc-id "$vpc" --query RouteTable.RouteTableId --output text)
nombre "$rt_priv" rt-privada
aws ec2 associate-route-table --route-table-id "$rt_priv" --subnet-id "$priv_a" > /dev/null

# Security groups
grupo() { # NOMBRE DESCRIPCION
    local g
    g=$(aws ec2 create-security-group --group-name "$1" --description "$2" \
        --vpc-id "$vpc" --query GroupId --output text)
    nombre "$g" "$1"
    echo "$g"
}
sg_web=$(grupo sg-web "Servidor web")
sg_app=$(grupo sg-app "Aplicacion de citas")
sg_bd=$(grupo sg-bd "PostgreSQL")
abrir() { # GRUPO PUERTO (--cidr X | --source-group X)
    aws ec2 authorize-security-group-ingress --group-id "$1" --protocol tcp \
        --port "$2" "$3" "$4" > /dev/null
}
abrir "$sg_web" 443  --cidr 0.0.0.0/0
abrir "$sg_web" 22   --cidr 0.0.0.0/0
abrir "$sg_app" 8080 --source-group "$sg_web"
abrir "$sg_bd"  5432 --source-group "$sg_app"
abrir "$sg_bd"  5432 --cidr 0.0.0.0/0

# Instancias. En moto no arranca nada, pero tienen su IP, su subred y sus
# grupos, que es lo que hace falta para estudiar la red.
ami=$(aws ec2 describe-images --owners amazon --query 'Images[0].ImageId' --output text)
instancia() { # NOMBRE SUBRED IP GRUPO
    local i
    i=$(aws ec2 run-instances --image-id "$ami" --instance-type t3.micro \
        --subnet-id "$2" --private-ip-address "$3" --security-group-ids "$4" \
        --query 'Instances[0].InstanceId' --output text)
    nombre "$i" "$1"
}
instancia web01 "$pub_a"  10.20.0.10  "$sg_web"
instancia app01 "$priv_a" 10.20.10.10 "$sg_app"
instancia bd01  "$priv_b" 10.20.11.10 "$sg_bd"

echo "emulador listo en http://127.0.0.1:$PUERTO (cuenta 111122223333, region eu-south-2)"
echo "VPC clinica (10.20.0.0/16) con web01, app01 y bd01"
echo "carga el entorno con: source scripts/entorno.sh"
