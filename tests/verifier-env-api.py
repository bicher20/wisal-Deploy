#!/usr/bin/env python3
"""Cohérence entre les variables d'environnement attendues par l'API et celles que fournit le compose.

L'API publie son contrat dans son dépôt : env.schema.json (généré depuis le schéma Zod, testé dans wisal-backend).
Ce script lit ce contrat À LA VERSION DÉPLOYÉE (WISAL_BACKEND_VERSION de versions.env) et vérifie, pour la production
(dokploy/env.exemple) et la recette (dokploy/recette/env.exemple), dans les services api et worker :
  1. chaque variable obligatoire de l'API est fournie, non vide ;
  2. chaque variable « obligatoire en production » est fournie en production ;
  3. chaque variable passée par le compose est connue de l'API (schéma ou lecture directe) : pas de faute de frappe ;
  4. les valeurs fixes respectent le contrat (liste de valeurs permises, adresse http(s) pour les URL).
Versions de l'API antérieures au contrat (sans env.schema.json) : repli sur la lecture de src/config/env.ts
(contrôles 1 et 2 seulement, avertissement affiché).

Usage :
  python3 tests/verifier-env-api.py --applis DOSSIER      DOSSIER contient wisal-backend (clone à la bonne version)
  python3 tests/verifier-env-api.py --controle-negatif …  prouve que le contrôle échoue sur un contrat modifié
Sortie : ENV_API_OK (ou CONTROLE_NEGATIF_OK), code 0 ; sinon la liste des écarts, code 1.
"""
import argparse
import copy
import json
import os
import re
import shutil
import subprocess
import sys

RACINE = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DOK = os.path.join(RACINE, "dokploy")
INSTANCES = (("production", os.path.join(DOK, "env.exemple")), ("recette", os.path.join(DOK, "recette", "env.exemple")))
SERVICES = ("api", "worker")


def version_epinglee():
    for ligne in open(os.path.join(RACINE, "versions.env"), encoding="utf-8"):
        if ligne.startswith("WISAL_BACKEND_VERSION="):
            return ligne.split("=", 1)[1].strip()
    sys.exit("versions.env : WISAL_BACKEND_VERSION absente")


def contrat_depuis_env_ts(dossier):
    """Repli pour les versions sans env.schema.json : lecture de l'objet Zod de src/config/env.ts."""
    texte = open(os.path.join(dossier, "src", "config", "env.ts"), encoding="utf-8").read()
    corps = texte.split(".object({", 1)[1].split("\n  })", 1)[0]
    morceaux = re.split(r"\n\s{4}([A-Z][A-Z0-9_]+):", "\n" + corps)
    proprietes, requises = {}, []
    for nom, definition in zip(morceaux[1::2], morceaux[2::2]):
        proprietes[nom] = {}
        if not re.search(r"\.optional\(|\.default\(|\.or\(z\.literal\(''\)", definition):
            requises.append(nom)
    prod = sorted(set(re.findall(r"path: \['([A-Z0-9_]+)'\], message: 'obligatoire en production", texte)))
    return {"properties": proprietes, "required": sorted(requises), "x-wisal-requises-en-production": prod,
            "x-wisal-variables-directes": None}


def charger_contrat(dossier):
    chemin = os.path.join(dossier, "env.schema.json")
    if os.path.exists(chemin):
        return json.load(open(chemin, encoding="utf-8")), "env.schema.json"
    return contrat_depuis_env_ts(dossier), "src/config/env.ts (repli : version de l'API sans env.schema.json)"


def rendre(env_file):
    # Poste sans Docker (ni droits administrateur) ou WISAL_SANS_DOCKER=1 : rendu par tests/compose_sans_docker.py
    # (PyYAML). La CI, qui a Docker, garde `docker compose config` ; verifier-config.py y compare les deux rendus.
    if os.environ.get("WISAL_SANS_DOCKER") == "1" or shutil.which("docker") is None:
        sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
        import compose_sans_docker
        try:
            return compose_sans_docker.rendre(os.path.join(DOK, "docker-compose.yml"), env_file)["services"]
        except compose_sans_docker.ErreurInterpolation as e:
            sys.exit(f"compose sans Docker ({env_file}) : {e}")
    r = subprocess.run(["docker", "compose", "-f", os.path.join(DOK, "docker-compose.yml"), "--env-file", env_file,
                        "config", "--format", "json"], capture_output=True, text=True)
    if r.returncode != 0:
        sys.exit(f"docker compose config ({env_file}) : {r.stderr[:400]}")
    return json.loads(r.stdout)["services"]


def ecarts(contrat, rendus):
    """Liste des écarts entre le contrat de l'API et les environnements rendus du compose."""
    problemes = []
    proprietes = contrat["properties"]
    directes = contrat.get("x-wisal-variables-directes")
    for instance, services in rendus.items():
        for n in SERVICES:
            env = services[n].get("environment") or {}
            for v in contrat["required"]:
                if not str(env.get(v) or "").strip():
                    problemes.append(f"{instance}/{n} : variable obligatoire de l'API absente ou vide : {v}")
            if instance == "production":
                for v in contrat.get("x-wisal-requises-en-production", []):
                    if not str(env.get(v) or "").strip():
                        problemes.append(f"{instance}/{n} : variable obligatoire en production absente ou vide : {v}")
            if directes is not None:
                for v in env:
                    if v not in proprietes and v not in directes:
                        problemes.append(f"{instance}/{n} : variable inconnue de l'API (faute de frappe ou variable retirée ?) : {v}")
            for v, valeur in env.items():
                p = proprietes.get(v) or {}
                valeur = "" if valeur is None else str(valeur)
                if valeur and "enum" in p and valeur not in [str(x) for x in p["enum"]]:
                    problemes.append(f"{instance}/{n} : {v}={valeur!r} hors des valeurs permises {p['enum']}")
                if valeur and p.get("format") == "uri" and not re.match(r"https?://", valeur):
                    problemes.append(f"{instance}/{n} : {v} n'est pas une adresse http(s)")
    return problemes


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--applis", default=os.path.join(RACINE, ".applis"), help="dossier contenant wisal-backend")
    ap.add_argument("--controle-negatif", action="store_true")
    a = ap.parse_args()
    dossier = os.path.join(a.applis, "wisal-backend")
    if not os.path.isdir(dossier):
        sys.exit(f"{dossier} introuvable : cloner wisal-backend à la version de versions.env (voir .github/workflows/ci.yml)")
    attendue = version_epinglee()
    tete = subprocess.run(["git", "-C", dossier, "rev-parse", "HEAD"], capture_output=True, text=True).stdout.strip()
    if tete and tete != attendue:
        print(f"  ⚠  wisal-backend est à {tete[:12]}, versions.env indique {attendue[:12]} : contrôle fait sur la copie fournie")
    if os.environ.get("WISAL_SANS_DOCKER") == "1" or shutil.which("docker") is None:
        print("  ⚠  MODE SANS DOCKER : compose rendu par tests/compose_sans_docker.py (PyYAML) ; non couvert : schéma"
              " officiel de Compose et normalisations de Docker (couverts par la CI)")
    contrat, source = charger_contrat(dossier)
    print(f"Contrat de l'API : {source} ({len(contrat['properties'])} variables, {len(contrat['required'])} obligatoires)")
    if contrat.get("x-wisal-variables-directes") is None:
        print("  ⚠  contrôle des variables inconnues désactivé (version de l'API sans env.schema.json)")
    rendus = {nom: rendre(f) for nom, f in INSTANCES}

    if a.controle_negatif:
        echecs = 0
        c1 = copy.deepcopy(contrat)
        c1["required"] = c1["required"] + ["WISAL_VARIABLE_CONTROLE"]
        c1["properties"]["WISAL_VARIABLE_CONTROLE"] = {"type": "string"}
        e = ecarts(c1, rendus)
        ok = any("WISAL_VARIABLE_CONTROLE" in x for x in e)
        print(("  ok  " if ok else "  KO  ") + "une variable obligatoire ajoutée à l'API sans être dans le compose est détectée")
        echecs += not ok
        if contrat.get("x-wisal-variables-directes") is not None:
            c2 = copy.deepcopy(contrat)
            c2["x-wisal-variables-directes"] = [v for v in c2["x-wisal-variables-directes"] if v != "DEMO_DATA_ALLOWED"]
            ok = any("variable inconnue de l'API" in x and "DEMO_DATA_ALLOWED" in x for x in ecarts(c2, rendus))
            print(("  ok  " if ok else "  KO  ") + "une variable du compose que l'API ne lit plus est détectée")
            echecs += not ok
        c3 = copy.deepcopy(contrat)
        if "CMI_TEST_MODE" in c3["properties"]:
            c3["properties"]["CMI_TEST_MODE"]["enum"] = ["oui", "non"]
            ok = any("CMI_TEST_MODE" in x and "hors des valeurs permises" in x for x in ecarts(c3, rendus))
            print(("  ok  " if ok else "  KO  ") + "une valeur hors des valeurs permises est détectée")
            echecs += not ok
        if echecs:
            sys.exit(1)
        print("CONTROLE_NEGATIF_OK")
        return

    problemes = ecarts(contrat, rendus)
    for p in problemes:
        print("  KO  " + p)
    if problemes:
        print(f"{len(problemes)} écart(s) entre l'API ({attendue[:12]}) et le compose")
        sys.exit(1)
    print(f"  ok  production et recette : {len(contrat['required'])} variables obligatoires fournies à api et worker, aucune inconnue")
    print("ENV_API_OK")


if __name__ == "__main__":
    main()
