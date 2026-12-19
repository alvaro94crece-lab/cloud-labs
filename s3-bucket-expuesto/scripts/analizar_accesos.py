#!/usr/bin/env python3
"""
analizar_accesos.py - responde preguntas sobre los registros de acceso de S3

    python3 scripts/analizar_accesos.py cambios      quien cambio la configuracion
    python3 scripts/analizar_accesos.py anonimos     que IP entraron sin claves
    python3 scripts/analizar_accesos.py descargas    que se llevo cada una

Las dos ultimas ignoran lo que debe ser publico (fotos/ y dosieres/). Se puede
cambiar con --publico, y la carpeta de registros con --registros.

Autor: Alvaro Blanco Garay
"""
import argparse
import re
import sys
from collections import defaultdict
from datetime import datetime
from pathlib import Path

# Campos separados por espacios, salvo la fecha (entre corchetes) y tres
# campos entre comillas. AWS añade campos al final de vez en cuando: por eso
# se leen los primeros y los que haya de mas se guardan sin nombre.
TROZO = re.compile(r'\[[^\]]*\]|"[^"]*"|\S+')
CAMPOS = ("propietario bucket fecha ip solicitante id operacion clave peticion estado error "
          "enviados tamano total_ms s3_ms referer agente version host_id firma cifrado "
          "autenticacion host tls punto_acceso acl").split()


def leer(carpeta):
    filas, raras = [], 0
    for fichero in sorted(Path(carpeta).iterdir()):
        for linea in fichero.read_text().splitlines():
            trozos = TROZO.findall(linea)
            if len(trozos) < len(CAMPOS):
                raras += 1
                continue
            f = dict(zip(CAMPOS, trozos))
            f["fecha"] = datetime.strptime(f["fecha"], "[%d/%b/%Y:%H:%M:%S %z]")
            for c in ("enviados", "tamano"):
                f[c] = int(f[c]) if f[c] != "-" else 0
            filas.append(f)
    if raras:
        print(f"aviso: {raras} lineas sin interpretar", file=sys.stderr)
    # S3 entrega los ficheros sin garantizar el orden
    return sorted(filas, key=lambda f: f["fecha"])


def cambios(filas, _):
    """Escrituras sobre la configuracion del bucket, no sobre objetos."""
    for f in filas:
        _, metodo, recurso = (f["operacion"].split(".") + ["", ""])[:3]
        if metodo in ("PUT", "DELETE") and recurso != "OBJECT":
            print(f"{f['fecha']:%Y-%m-%d %H:%M:%S}  {f['operacion']}  {f['estado']}  "
                  f"{f['solicitante']}  {f['ip']}")


def sin_claves(filas, publico):
    """Peticiones anonimas al bucket o a objetos que no deben ser publicos."""
    return [f for f in filas if f["solicitante"] == "-" and not f["clave"].startswith(publico)]


def anonimos(filas, publico):
    por_ip = defaultdict(list)
    for f in sin_claves(filas, publico):
        por_ip[f["ip"]].append(f)
    print(f"{'ip':<15}{'primera (UTC)':<18}{'ultima (UTC)':<18}{'listados':>8}{'lecturas':>10}{'403':>5}  agente")
    for ip, fs in por_ip.items():
        ok = [f for f in fs if f["estado"] in ("200", "206")]
        listados = sum(f["operacion"] == "REST.GET.BUCKET" for f in ok)
        lecturas = sum(f["operacion"] == "REST.GET.OBJECT" for f in ok)
        negadas = sum(f["estado"] == "403" for f in fs)
        print(f"{ip:<15}{fs[0]['fecha']:%Y-%m-%d %H:%M}  {fs[-1]['fecha']:%Y-%m-%d %H:%M}  "
              f"{listados:>8}{lecturas:>10}{negadas:>5}  {fs[-1]['agente'].strip(chr(34))[:40]}")


def descargas(filas, publico):
    # Una descarga puede ir en varios trozos (206) o cortarse a medias con un
    # 200, asi que se comparan los bytes enviados con el tamaño del objeto.
    grupos = defaultdict(list)
    for f in sin_claves(filas, publico):
        if f["operacion"] == "REST.GET.OBJECT" and f["estado"] in ("200", "206"):
            grupos[f["ip"], f["clave"]].append(f)
    anterior, objetos = None, set()
    for (ip, clave), fs in grupos.items():
        if ip != anterior:
            print(f"\n{ip}")
            anterior = ip
        enviados, tamano = sum(f["enviados"] for f in fs), fs[0]["tamano"]
        pct = min(100, 100 * enviados // tamano)
        if pct == 100:
            objetos.add(clave)
        via = "ACL" if any(f["acl"] == "Yes" for f in fs) else "politica"
        print(f"  {fs[0]['fecha']:%m-%d %H:%M:%S}  {clave:<49}{len(fs)} pet. {pct:>4}%  {via}")
    print(f"\nobjetos no publicos descargados enteros por alguien sin claves: {len(objetos)}")


def main():
    ap = argparse.ArgumentParser(description="analisis de registros de acceso de S3")
    ap.add_argument("informe", choices=("cambios", "anonimos", "descargas"))
    ap.add_argument("--registros", default=Path(__file__).resolve().parent.parent / "registros")
    ap.add_argument("--publico", nargs="*", default=["fotos/", "dosieres/"], metavar="PREFIJO")
    args = ap.parse_args()
    {"cambios": cambios, "anonimos": anonimos, "descargas": descargas}[args.informe](
        leer(args.registros), tuple(args.publico))


if __name__ == "__main__":
    main()
