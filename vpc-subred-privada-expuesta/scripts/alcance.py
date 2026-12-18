#!/usr/bin/env python3
"""
alcance.py - dice si un origen llega a un destino dentro de la VPC, y por que

Lee la configuracion de red con la API de EC2 (rutas, NACL, security groups,
IP publicas) y la recorre en el mismo orden en que lo haria un paquete. Es una
version reducida de lo que hace VPC Reachability Analyzer en AWS.

    python3 scripts/alcance.py internet bd01 5432
    python3 scripts/alcance.py app01 internet 443
    python3 scripts/alcance.py --matriz

Codigo de salida: 0 si llega (o si la matriz cuadra), 1 si no.

Simplificaciones: solo TCP, IPv4, una VPC y una interfaz por instancia. No
mira peering, endpoints ni la NACL de la subred donde esta el NAT gateway.

Autor: Alvaro Blanco Garay
"""
import argparse
import ipaddress
import sys

import boto3

# IP de ejemplo para representar "cualquiera en internet"
IP_INTERNET = "198.51.100.77"
IP_OFICINA = "203.0.113.10"
# Puertos desde los que abre conexiones un cliente
EFIMEROS = (1024, 65535)

# origen, destino, puerto, deberia llegar
MATRIZ = [
    ("internet", "web01", 443, True),
    ("internet", "web01", 22, False),
    ("oficina", "web01", 22, True),
    ("internet", "app01", 8080, False),
    ("internet", "bd01", 5432, False),
    ("web01", "app01", 8080, True),
    ("web01", "bd01", 5432, False),
    ("app01", "bd01", 5432, True),
    ("app01", "internet", 443, True),
    ("bd01", "internet", 443, False),
]


def etiqueta(recurso, por_defecto="?"):
    for t in recurso.get("Tags", []):
        if t["Key"] == "Name":
            return t["Value"]
    return por_defecto


def dentro(ip, cidr):
    return ipaddress.ip_address(ip) in ipaddress.ip_network(cidr)


class Red:
    """Foto de la configuracion de red, para no llamar a la API en cada paso."""

    def __init__(self):
        ec2 = boto3.client("ec2")
        self.subredes = {s["SubnetId"]: s for s in ec2.describe_subnets()["Subnets"]}
        self.tablas = ec2.describe_route_tables()["RouteTables"]
        self.nacls = ec2.describe_network_acls()["NetworkAcls"]
        self.grupos = {g["GroupId"]: g for g in ec2.describe_security_groups()["SecurityGroups"]}
        self.nats = {n["NatGatewayId"]: n for n in ec2.describe_nat_gateways()["NatGateways"]}
        self.instancias = {}
        for r in ec2.describe_instances()["Reservations"]:
            for i in r["Instances"]:
                if i["State"]["Name"] == "running":
                    self.instancias[etiqueta(i)] = i

    def tabla_de(self, subred_id):
        """Tabla asociada a la subred o, si no tiene ninguna, la principal."""
        vpc = self.subredes[subred_id]["VpcId"]
        principal = None
        for t in self.tablas:
            for a in t["Associations"]:
                if a.get("SubnetId") == subred_id:
                    return t, "asociada"
                if a.get("Main") and t["VpcId"] == vpc:
                    principal = t
        return principal, "por defecto, la subred no tiene ninguna asociada"

    def ruta(self, subred_id, ip):
        """Gana la ruta con el prefijo mas largo que contenga la IP."""
        tabla, como = self.tabla_de(subred_id)
        validas = [r for r in tabla["Routes"]
                   if "DestinationCidrBlock" in r and dentro(ip, r["DestinationCidrBlock"])]
        if not validas:
            return None, tabla, como
        mejor = max(validas, key=lambda r: ipaddress.ip_network(r["DestinationCidrBlock"]).prefixlen)
        return mejor.get("NatGatewayId") or mejor.get("GatewayId"), tabla, como

    def nacl(self, subred_id, salida, ip, desde, hasta):
        """(permitido, texto). Las reglas van por numero y gana la primera."""
        acl = next(a for a in self.nacls
                   if any(x["SubnetId"] == subred_id for x in a["Associations"]))
        reglas = sorted((e for e in acl["Entries"] if e["Egress"] == salida and "CidrBlock" in e),
                        key=lambda e: e["RuleNumber"])

        def coincide(e, puerto):
            if not dentro(ip, e["CidrBlock"]) or str(e["Protocol"]) not in ("-1", "6"):
                return False
            rango = e.get("PortRange")
            return not rango or str(e["Protocol"]) == "-1" or rango["From"] <= puerto <= rango["To"]

        # Basta con probar los extremos y los bordes de cada regla
        puertos = {desde, hasta}
        for e in reglas:
            r = e.get("PortRange") or {}
            for p in (r.get("From", 0) - 1, r.get("From", 0), r.get("To", 0), r.get("To", 0) + 1):
                if desde <= p <= hasta:
                    puertos.add(p)
        nombre = etiqueta(acl, "NACL por defecto" if acl["IsDefault"] else acl["NetworkAclId"])
        for p in sorted(puertos):
            regla = next((e for e in reglas if coincide(e, p)), None)
            if regla is None or regla["RuleAction"] == "deny":
                return False, f"{nombre}, ninguna regla permite el puerto {p}"
        return True, nombre

    def sg(self, inst, salida, ip, puerto, grupos_otro):
        """Los security groups solo permiten: basta una regla que encaje."""
        for g in inst["SecurityGroups"]:
            grupo = self.grupos[g["GroupId"]]
            for p in grupo["IpPermissionsEgress" if salida else "IpPermissions"]:
                if p["IpProtocol"] not in ("-1", "tcp"):
                    continue
                if p["IpProtocol"] == "tcp" and not p["FromPort"] <= puerto <= p["ToPort"]:
                    continue
                for r in p.get("IpRanges", []):
                    if dentro(ip, r["CidrIp"]):
                        return True, f"{grupo['GroupName']} permite {r['CidrIp']}"
                for par in p.get("UserIdGroupPairs", []):
                    if par["GroupId"] in grupos_otro:
                        origen = self.grupos[par["GroupId"]]["GroupName"]
                        return True, f"{grupo['GroupName']} permite a {origen}"
        nombres = ", ".join(g["GroupName"] for g in inst["SecurityGroups"])
        return False, f"{nombres}, ninguna regla encaja"


def recorrido(red, origen, destino, puerto):
    """Genera (ok, capa, detalle) de cada control por el que pasa la conexion."""
    fuera = {"internet": IP_INTERNET, "oficina": IP_OFICINA}
    if origen in fuera:
        ip = fuera[origen]
        d = red.instancias[destino]
        sub = d["SubnetId"]
        publica = bool(d.get("PublicIpAddress"))
        yield publica, "IP publica", f"{destino} {'tiene' if publica else 'no tiene'} IP publica"
        salto, tabla, como = red.ruta(sub, ip)
        yield (salto or "").startswith("igw-"), "ruta", \
            f"{etiqueta(tabla)} ({como}): 0.0.0.0/0 -> {(salto or 'sin ruta').split('-')[0]}"
        yield _orden("NACL entrada", red.nacl(sub, False, ip, puerto, puerto))
        yield _orden("SG entrada", red.sg(d, False, ip, puerto, set()))
        yield _orden("NACL vuelta", red.nacl(sub, True, ip, *EFIMEROS))
        return

    o = red.instancias[origen]
    sub_o = o["SubnetId"]
    if destino in fuera:
        ip = fuera[destino]
        yield _orden("SG salida", red.sg(o, True, ip, puerto, set()))
        yield _orden("NACL salida", red.nacl(sub_o, True, ip, puerto, puerto))
        salto, tabla, como = red.ruta(sub_o, ip)
        salto = salto or ""
        if salto.startswith("nat-"):
            salto_nat, _, _ = red.ruta(red.nats[salto]["SubnetId"], ip)
            ok = (salto_nat or "").startswith("igw-")
            texto = "nat" if ok else "nat, pero la subred del NAT no sale a internet"
        elif salto.startswith("igw-"):
            ok = bool(o.get("PublicIpAddress"))
            texto = "igw" if ok else "igw, pero la instancia no tiene IP publica"
        else:
            ok, texto = False, "sin ruta"
        yield ok, "ruta", f"{etiqueta(tabla)} ({como}): 0.0.0.0/0 -> {texto}"
        yield _orden("NACL vuelta", red.nacl(sub_o, False, ip, *EFIMEROS))
        return

    d = red.instancias[destino]
    sub_d = d["SubnetId"]
    ip_o, ip_d = o["PrivateIpAddress"], d["PrivateIpAddress"]
    g_o = {g["GroupId"] for g in o["SecurityGroups"]}
    g_d = {g["GroupId"] for g in d["SecurityGroups"]}
    yield _orden("SG salida", red.sg(o, True, ip_d, puerto, g_d))
    # La NACL es de la subred: entre dos maquinas de la misma no interviene
    if sub_o != sub_d:
        yield _orden("NACL salida", red.nacl(sub_o, True, ip_d, puerto, puerto))
        yield _orden("NACL entrada", red.nacl(sub_d, False, ip_o, puerto, puerto))
    yield _orden("SG entrada", red.sg(d, False, ip_o, puerto, g_o))
    if sub_o != sub_d:
        yield _orden("NACL vuelta", red.nacl(sub_d, True, ip_o, *EFIMEROS))
        yield _orden("NACL vuelta", red.nacl(sub_o, False, ip_d, *EFIMEROS))


def _orden(capa, resultado):
    ok, texto = resultado
    return ok, capa, texto


def main():
    p = argparse.ArgumentParser(description="Alcance de red dentro de la VPC")
    p.add_argument("origen", nargs="?", help="internet, oficina o el nombre de una instancia")
    p.add_argument("destino", nargs="?")
    p.add_argument("puerto", nargs="?", type=int)
    p.add_argument("--matriz", action="store_true", help="comprueba todos los flujos del lab")
    a = p.parse_args()
    red = Red()

    if a.matriz:
        mal = 0
        for origen, destino, puerto, esperado in MATRIZ:
            llega = all(ok for ok, _, _ in recorrido(red, origen, destino, puerto))
            marca = "" if llega == esperado else "  <- mal"
            mal += llega != esperado
            print(f"{origen:<9}-> {destino:<9}{puerto:>5}  {'LLEGA' if llega else 'no llega':<9}"
                  f" (deberia: {'LLEGA' if esperado else 'no llega'}){marca}")
        print(f"\nflujos que no cuadran: {mal}")
        return 1 if mal else 0

    if a.puerto is None:
        p.error("hacen falta origen, destino y puerto (o --matriz)")
    conocidos = set(red.instancias) | {"internet", "oficina"}
    for n in (a.origen, a.destino):
        if n not in conocidos:
            p.error(f"no conozco '{n}' (hay: {', '.join(sorted(conocidos))})")

    print(f"{a.origen} -> {a.destino}:{a.puerto}/tcp")
    llega = True
    for ok, capa, texto in recorrido(red, a.origen, a.destino, a.puerto):
        print(f"  [{'pasa' if ok else 'CORTA'}]".ljust(10) + f"{capa:<13}{texto}")
        llega = llega and ok
    print("resultado:", "LLEGA" if llega else "no llega")
    return 0 if llega else 1


if __name__ == "__main__":
    sys.exit(main())
