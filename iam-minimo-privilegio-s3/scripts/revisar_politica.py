#!/usr/bin/env python3
"""
revisar_politica.py - busca los fallos tipicos de una politica IAM en JSON

Es una revision estatica, sin conectarse a ninguna cuenta: lee el fichero
y avisa de comodines, recursos abiertos y permisos peligrosos. No sustituye
a IAM Access Analyzer, pero sirve para pasarlo en local o en un pipeline
antes de aplicar una politica.

    python3 scripts/revisar_politica.py politicas/nas-backup-actual.json

Sale con codigo 1 si encuentra algo ALTO o CRITICO, asi que se puede usar
en un pipeline para que falle.

Autor: Alvaro Blanco Garay
"""

import json
import sys

# Acciones que por si solas permiten escalar privilegios o destruir datos.
PELIGROSAS = {
    "iam:passrole": "permite pasar un rol a un servicio (escalada de privilegios)",
    "iam:createaccesskey": "permite crear claves, tambien para otros usuarios",
    "iam:attachuserpolicy": "permite darse permisos a si mismo",
    "iam:putuserpolicy": "permite darse permisos a si mismo",
    "s3:deletebucket": "permite borrar buckets enteros",
    "s3:putbucketpolicy": "permite abrir el bucket a cualquiera",
    "s3:putbucketacl": "permite abrir el bucket a cualquiera",
    "s3:deleteobject": "permite borrar ficheros (y con ello las copias)",
}

NIVELES = {"CRITICO": 3, "ALTO": 2, "MEDIO": 1}


def como_lista(valor):
    return valor if isinstance(valor, list) else [valor]


def revisar(politica):
    hallazgos = []
    for i, st in enumerate(como_lista(politica.get("Statement", [])), start=1):
        nombre = st.get("Sid", f"sentencia {i}")
        if st.get("Effect") != "Allow":
            continue
        if "NotAction" in st:
            hallazgos.append(("ALTO", nombre, "usa NotAction: permite todo lo que no este en la lista"))
        if "NotResource" in st:
            hallazgos.append(("ALTO", nombre, "usa NotResource: aplica a todo menos lo listado"))

        acciones = [a.lower() for a in como_lista(st.get("Action", []))]
        recursos = como_lista(st.get("Resource", []))
        recurso_abierto = "*" in recursos
        tiene_condicion = "Condition" in st

        for a in acciones:
            if a == "*":
                hallazgos.append(("CRITICO", nombre, 'Action "*": es administrador de la cuenta'))
            elif a.endswith(":*"):
                nivel = "CRITICO" if recurso_abierto else "ALTO"
                hallazgos.append((nivel, nombre, f'"{a}": todas las acciones del servicio'))
            elif "*" in a:
                hallazgos.append(("MEDIO", nombre, f'"{a}": comodin parcial, revisa que acciones incluye'))
            elif a in PELIGROSAS:
                hallazgos.append(("ALTO", nombre, f'"{a}": {PELIGROSAS[a]}'))

        if recurso_abierto and acciones:
            nivel = "ALTO" if not tiene_condicion else "MEDIO"
            hallazgos.append((nivel, nombre, 'Resource "*": vale para todos los recursos de la cuenta'))
    return hallazgos


def main():
    if len(sys.argv) != 2:
        print(f"uso: {sys.argv[0]} politica.json", file=sys.stderr)
        return 2
    with open(sys.argv[1], encoding="utf-8") as f:
        politica = json.load(f)

    hallazgos = revisar(politica)
    hallazgos.sort(key=lambda h: -NIVELES[h[0]])
    for nivel, sid, texto in hallazgos:
        print(f"[{nivel:7}] {sid}: {texto}")
    if not hallazgos:
        print("sin hallazgos")
    graves = sum(1 for h in hallazgos if NIVELES[h[0]] >= 2)
    print(f"\n{len(hallazgos)} hallazgos, {graves} de nivel ALTO o CRITICO")
    return 1 if graves else 0


if __name__ == "__main__":
    sys.exit(main())
