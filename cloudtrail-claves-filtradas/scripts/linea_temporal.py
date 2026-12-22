#!/usr/bin/env python3
"""
linea_temporal.py - junta los registros de CloudTrail y los ordena en el tiempo

Lee dos tipos de evidencia:
  - los ficheros .json.gz que el trail deja en S3 (AWSLogs/.../CloudTrail/...),
    cada uno con una lista "Records";
  - las exportaciones del historial de eventos (salida JSON de
    "aws cloudtrail lookup-events"), donde cada evento completo va como texto
    dentro del campo "CloudTrailEvent".

Un mismo evento puede estar en las dos fuentes. Se reconoce por su eventID y
se cuenta una sola vez, anotando de donde ha salido (T = trail, H = historial).

    python3 scripts/linea_temporal.py resumen
    python3 scripts/linea_temporal.py eventos --clave AKIAIOSFODNN7EXAMPLE
    python3 scripts/linea_temporal.py eventos --ip 198.51.100.80 --escritura
    python3 scripts/linea_temporal.py cobertura

Por defecto busca en la carpeta registros/ del lab; se cambia con --registros.
Todas las horas son UTC, igual que en CloudTrail.

Autor: Alvaro Blanco Garay
"""
import argparse
import gzip
import json
import signal
import sys
from collections import defaultdict
from datetime import datetime
from pathlib import Path

RAIZ_LAB = Path(__file__).resolve().parent.parent


def cargar(carpeta):
    """Devuelve {eventID: (evento, conjunto de fuentes)}."""
    eventos = {}

    def anotar(evento, fuente):
        eid = evento["eventID"]
        if eid in eventos:
            eventos[eid][1].add(fuente)
        else:
            eventos[eid] = (evento, {fuente})

    for fichero in sorted(carpeta.rglob("*.json.gz")):
        with gzip.open(fichero, "rt", encoding="utf-8") as f:
            for registro in json.load(f).get("Records", []):
                anotar(registro, "T")
    for fichero in sorted(carpeta.rglob("*.json")):
        datos = json.loads(fichero.read_text(encoding="utf-8"))
        for item in datos.get("Events", []):
            # El evento original viene serializado como texto: hay que
            # decodificarlo otra vez para tener los mismos campos que el trail.
            anotar(json.loads(item["CloudTrailEvent"]), "H")
    if not eventos:
        sys.exit(f"no hay registros de CloudTrail en {carpeta}")
    return eventos


def quien(e):
    ui = e.get("userIdentity", {})
    if ui.get("type") == "AWSService":
        return ui.get("invokedBy", "servicio").replace(".amazonaws.com", "")
    return ui.get("userName") or ui.get("arn", "?").split("/")[-1]


def clave(e):
    return e.get("userIdentity", {}).get("accessKeyId", "-")


def detalle(e):
    """Lo que interesa de cada llamada, en una linea corta."""
    rp = e.get("requestParameters") or {}
    re_ = e.get("responseElements") or {}
    n = e["eventName"]
    if n in ("CreateUser", "CreateLoginProfile", "ListAttachedUserPolicies", "GetUser"):
        return rp.get("userName", "")
    if n == "AttachUserPolicy":
        return f"{rp.get('userName')} <- {rp.get('policyArn', '').split('/')[-1]}"
    if n == "CreateAccessKey":
        nueva = (re_.get("accessKey") or {}).get("accessKeyId", "?")
        return f"{rp.get('userName')} -> {nueva}"
    if n == "GetSessionToken":
        nueva = (re_.get("credentials") or {}).get("accessKeyId", "?")
        return f"{rp.get('durationSeconds', 43200)} s -> {nueva}"
    if n in ("StopLogging", "StartLogging", "DeleteTrail", "GetTrailStatus"):
        return rp.get("name", "")
    if "bucketName" in rp:
        return rp["bucketName"]
    if n == "RunInstances":
        item = rp.get("instancesSet", {}).get("items", [{}])[0]
        texto = f"{item.get('maxCount')} x {rp.get('instanceType')}"
        if re_:
            ids = [i["instanceId"] for i in re_.get("instancesSet", {}).get("items", [])]
            texto += " -> " + " ".join(ids)
        return texto
    if n == "AuthorizeSecurityGroupIngress":
        reglas = []
        for p in rp.get("ipPermissions", {}).get("items", []):
            for r in p.get("ipRanges", {}).get("items", []):
                reglas.append(f"{p.get('ipProtocol')}/{p.get('fromPort')} desde {r.get('cidrIp')}")
        return f"{rp.get('groupId')} " + ", ".join(reglas)
    if n in ("CreateSecurityGroup", "ImportKeyPair"):
        return rp.get("groupName") or rp.get("keyName", "")
    if n == "CreateInvalidation":
        return rp.get("distributionId", "")
    if n == "ConsoleLogin":
        mfa = (e.get("additionalEventData") or {}).get("MFAUsed", "?")
        return f"{re_.get('ConsoleLogin')} MFA={mfa}"
    return ""


def origen_ip(e):
    ip = e.get("sourceIPAddress", "?")
    # Cuando llama un servicio de AWS en tu nombre, aqui va su nombre y no una IP
    return "(servicio AWS)" if ip.endswith("amazonaws.com") else ip


def hora(e):
    return datetime.strptime(e["eventTime"], "%Y-%m-%dT%H:%M:%SZ")


def cmd_resumen(eventos, _args):
    """Una linea por clave de acceso: quien, cuando, desde donde y cuanto."""
    grupos = defaultdict(list)
    for e, _ in eventos.values():
        grupos[(quien(e), clave(e))].append(e)
    print(f"{'usuario':<14} {'clave':<21} {'primero':<17} {'ultimo':<17} "
          f"{'llam':>4} {'err':>3}  IP")
    for (usuario, k), lista in sorted(grupos.items(), key=lambda x: min(map(hora, x[1]))):
        lista.sort(key=hora)
        errores = sum(1 for e in lista if "errorCode" in e)
        ips = sorted({origen_ip(e) for e in lista})
        print(f"{usuario[:14]:<14} {k:<21} {hora(lista[0]):%m-%d %H:%M:%S}   "
              f"{hora(lista[-1]):%m-%d %H:%M:%S}   {len(lista):>4} {errores:>3}  {' '.join(ips)}")


def cmd_eventos(eventos, args):
    lista = [(e, f) for e, f in eventos.values()]
    if args.clave:
        lista = [x for x in lista if clave(x[0]) == args.clave]
    if args.ip:
        lista = [x for x in lista if x[0].get("sourceIPAddress") == args.ip]
    if args.usuario:
        lista = [x for x in lista if quien(x[0]) == args.usuario]
    if args.errores:
        lista = [x for x in lista if "errorCode" in x[0]]
    if args.escritura:
        lista = [x for x in lista if not x[0].get("readOnly")]
    if args.desde:
        lista = [x for x in lista if x[0]["eventTime"] >= args.desde]
    if args.hasta:
        lista = [x for x in lista if x[0]["eventTime"] <= args.hasta]
    lista.sort(key=lambda x: hora(x[0]))
    for e, fuentes in lista:
        resultado = e.get("errorCode", "ok")
        origen = "+".join(sorted(fuentes, reverse=True))
        print(f"{hora(e):%m-%d %H:%M:%S} {origen:<3} {e['awsRegion']:<12} {quien(e)[:14]:<14} "
              f"{origen_ip(e):<15} {e['eventName']:<30} {resultado:<28} {detalle(e)}")
    print(f"-- {len(lista)} eventos", file=sys.stderr)


def cmd_cobertura(eventos, _args):
    """Primer y ultimo evento de cada fuente y region: deja ver los huecos."""
    rangos = defaultdict(list)
    for e, fuentes in eventos.values():
        for f in fuentes:
            rangos[(f, e["awsRegion"])].append(hora(e))
    nombres = {"T": "trail", "H": "historial"}
    for (f, region), horas in sorted(rangos.items()):
        print(f"{nombres[f]:<10} {region:<13} {min(horas):%m-%d %H:%M:%S} -> "
              f"{max(horas):%m-%d %H:%M:%S}  {len(horas):>3} eventos")


def main():
    # Que "| head" no acabe en un BrokenPipeError
    if hasattr(signal, "SIGPIPE"):
        signal.signal(signal.SIGPIPE, signal.SIG_DFL)
    p = argparse.ArgumentParser(description=__doc__.split("\n")[1])
    p.add_argument("--registros", type=Path, default=RAIZ_LAB / "registros",
                   help="carpeta con los registros (por defecto registros/)")
    sub = p.add_subparsers(dest="orden", required=True)
    sub.add_parser("resumen", help="actividad agrupada por usuario y clave")
    sub.add_parser("cobertura", help="que periodo cubre cada fuente en cada region")
    pe = sub.add_parser("eventos", help="linea temporal con filtros")
    pe.add_argument("--clave", help="accessKeyId (AKIA... o ASIA...)")
    pe.add_argument("--ip", help="sourceIPAddress")
    pe.add_argument("--usuario", help="nombre del usuario IAM")
    pe.add_argument("--errores", action="store_true", help="solo llamadas que fallaron")
    pe.add_argument("--escritura", action="store_true", help="quita las de solo lectura")
    pe.add_argument("--desde", help="desde esta hora, formato 2026-12-17T03:00:00Z")
    pe.add_argument("--hasta", help="hasta esta hora, mismo formato")
    args = p.parse_args()
    eventos = cargar(args.registros)
    {"resumen": cmd_resumen, "eventos": cmd_eventos, "cobertura": cmd_cobertura}[args.orden](eventos, args)


if __name__ == "__main__":
    main()
