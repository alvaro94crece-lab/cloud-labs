#!/usr/bin/env python3
"""
exposicion.py - que objetos de un bucket S3 puede leer cualquiera, y por que via

Junta las cuatro cosas que deciden si algo es publico: Block Public Access,
la politica del bucket, la propiedad de objetos (ACL activas o no) y la ACL de
cada objeto. Las aplica como las documenta AWS.

    python3 scripts/exposicion.py inmobiliaria-ejemplo-web
    python3 scripts/exposicion.py inmobiliaria-ejemplo-web --permitido fotos/ dosieres/

Con --permitido se dice que prefijos DEBEN ser publicos. Codigo de salida: 1
si hay algo publico fuera de ellos o si se puede listar el bucket, 0 si no.

Simplificaciones: no mira el Block Public Access de la cuenta ni los puntos de
acceso. Las sentencias con Condition no se evaluan, solo se avisa de ellas, y
NotPrincipal, NotAction y NotResource tampoco. No mira permisos de escritura.

Autor: Alvaro Blanco Garay
"""
import argparse
import json
import re
import sys
from collections import defaultdict

import boto3
from botocore.exceptions import ClientError

GRUPOS_PUBLICOS = {
    "http://acs.amazonaws.com/groups/global/AllUsers",
    # "cualquier usuario autenticado" es cualquiera con una cuenta de AWS,
    # no los usuarios de la tuya
    "http://acs.amazonaws.com/groups/global/AuthenticatedUsers",
}


def lista(x):
    return x if isinstance(x, list) else [x]


def encaja(patron, valor, mayusculas=True):
    """Comodines de IAM: * cualquier cosa, ? un caracter."""
    expr = re.escape(patron).replace(r"\*", ".*").replace(r"\?", ".")
    return re.fullmatch(expr, valor, 0 if mayusculas else re.IGNORECASE) is not None


def es_todo_el_mundo(sentencia):
    p = sentencia.get("Principal")
    return p == "*" or (isinstance(p, dict) and "*" in lista(p.get("AWS", [])))


def permite_anonimo(sentencias, accion, arn):
    """Denegar gana a permitir, y si nadie dice nada es que no."""
    permitido = False
    for s in sentencias:
        if not es_todo_el_mundo(s) or "Condition" in s:
            continue
        if not any(encaja(a, accion, False) for a in lista(s.get("Action", []))):
            continue
        if not any(encaja(r, arn) for r in lista(s.get("Resource", []))):
            continue
        if s["Effect"] == "Deny":
            return False
        permitido = True
    return permitido


def opcional(funcion, *codigos_vacio, **kwargs):
    """Llama a la API y devuelve None si AWS responde que no hay nada configurado."""
    try:
        return funcion(**kwargs)
    except ClientError as e:
        if e.response["Error"]["Code"] in codigos_vacio:
            return None
        raise


def main():
    ap = argparse.ArgumentParser(description="objetos publicos de un bucket S3")
    ap.add_argument("bucket")
    ap.add_argument("--permitido", nargs="*", default=[], metavar="PREFIJO",
                    help="prefijos que deben ser publicos")
    args = ap.parse_args()
    s3 = boto3.client("s3")
    bucket, arn = args.bucket, f"arn:aws:s3:::{args.bucket}"

    r = opcional(s3.get_public_access_block, "NoSuchPublicAccessBlockConfiguration", Bucket=bucket)
    bpa = r["PublicAccessBlockConfiguration"] if r else {}
    r = opcional(s3.get_bucket_policy, "NoSuchBucketPolicy", Bucket=bucket)
    sentencias = lista(json.loads(r["Policy"])["Statement"]) if r else []
    r = opcional(s3.get_bucket_ownership_controls, "OwnershipControlsNotFoundError", Bucket=bucket)
    propiedad = r["OwnershipControls"]["Rules"][0]["ObjectOwnership"] if r else "ObjectWriter"

    # RestrictPublicBuckets deja sin efecto la politica publica; IgnorePublicAcls
    # y BucketOwnerEnforced, las ACL. BlockPublicPolicy y BlockPublicAcls solo
    # frenan cambios nuevos: no cierran lo que ya estaba abierto.
    politica_vale = not bpa.get("RestrictPublicBuckets")
    acl_vale = propiedad != "BucketOwnerEnforced" and not bpa.get("IgnorePublicAcls")

    activos = [k for k, v in bpa.items() if v]
    print(f"bucket               {bucket}")
    print(f"Block Public Access  {', '.join(sorted(activos)) or 'nada activado'}")
    print(f"ACL de objetos       {'activas' if propiedad != 'BucketOwnerEnforced' else 'desactivadas'} ({propiedad})")
    for s in sentencias:
        if es_todo_el_mundo(s) and "Condition" in s:
            print(f"aviso: la sentencia {s.get('Sid', '(sin Sid)')} lleva Condition, revisala a mano")

    grants = s3.get_bucket_acl(Bucket=bucket)["Grants"]
    listar = (politica_vale and permite_anonimo(sentencias, "s3:ListBucket", arn)) or (
        acl_vale and any(g["Grantee"].get("URI") in GRUPOS_PUBLICOS
                         and g["Permission"] in ("READ", "FULL_CONTROL") for g in grants))
    print(f"listar sin claves    {'SI' if listar else 'no'}\n")

    total, publicos, sobran = defaultdict(int), defaultdict(lambda: defaultdict(int)), []
    for pagina in s3.get_paginator("list_objects_v2").paginate(Bucket=bucket):
        for obj in pagina.get("Contents", []):
            clave = obj["Key"]
            prefijo = clave.split("/")[0] + "/" if "/" in clave else "(raiz)"
            total[prefijo] += 1
            vias = []
            if politica_vale and permite_anonimo(sentencias, "s3:GetObject", f"{arn}/{clave}"):
                vias.append("politica")
            if acl_vale:
                acl = s3.get_object_acl(Bucket=bucket, Key=clave)["Grants"]
                if any(g["Grantee"].get("URI") in GRUPOS_PUBLICOS
                       and g["Permission"] in ("READ", "FULL_CONTROL") for g in acl):
                    vias.append("ACL")
            if vias:
                publicos[prefijo]["+".join(vias)] += 1
                if not clave.startswith(tuple(args.permitido)):
                    sobran.append((clave, "+".join(vias)))

    print(f"{'prefijo':<14}{'objetos':>8}{'publicos':>10}  via")
    for p in sorted(total):
        vias = ", ".join(f"{v} ({n})" for v, n in sorted(publicos[p].items())) or "-"
        print(f"{p:<14}{total[p]:>8}{sum(publicos[p].values()):>10}  {vias}")

    if args.permitido:
        print(f"\npublicos que no deberian serlo: {len(sobran)}")
        for clave, via in sobran:
            print(f"  {clave}  [{via}]")
    sys.exit(1 if sobran or listar else 0)


if __name__ == "__main__":
    main()
