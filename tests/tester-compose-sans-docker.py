#!/usr/bin/env python3
"""Tests du rendu du compose sans Docker (tests/compose_sans_docker.py), sans Docker.
Usage : python3 tests/tester-compose-sans-docker.py   → COMPOSE_SANS_DOCKER_OK"""
import os
import sys
import tempfile

ICI = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, ICI)
import compose_sans_docker as csd  # noqa: E402

DOK = os.path.join(os.path.dirname(ICI), "dokploy")
echecs = 0


def verifier(cond, message):
    global echecs
    print(("  ok  " if cond else "  KO  ") + message)
    echecs += not cond


def erreur(texte, env):
    try:
        csd.interpoler(texte, env)
    except csd.ErreurInterpolation:
        return True
    return False


E = {"A": "a", "VIDE": "", "D": "wisal.ma"}
verifier(csd.interpoler("x${A}y$A", E) == "xaya", "${VAR} et $VAR")
verifier(csd.interpoler("${ABSENT:-def}|${VIDE:-def}|${VIDE-def}|${ABSENT-def}", E) == "def|def||def", "défauts :- et -")
verifier(csd.interpoler("${A:+alt}|${VIDE:+alt}|${VIDE+alt}", E) == "alt||alt", "alternatives :+ et +")
verifier(csd.interpoler("${W:-https://api.${D:?D manquant}}", E) == "https://api.wisal.ma", "défaut imbriqué")
verifier(erreur("${W:-https://${ABSENT:?manquant}}", E), "obligatoire absente dans un défaut utilisé : refus")
verifier(not erreur("${A:-${ABSENT:?manquant}}", E), "défaut non utilisé : non évalué")
verifier(erreur("${VIDE:?vide}", E) and not erreur("${VIDE?vide}", E), ":? refuse le vide, ? l'accepte")
verifier(csd.interpoler("$$HOME et $${A}", E) == "$$HOME et $${A}", "« $$ » conservé (échappement de compose)")
verifier(erreur("${A", E), "accolade non fermée : refus")

with tempfile.TemporaryDirectory() as t:
    exemple = open(os.path.join(DOK, "env.exemple"), encoding="utf-8").read()
    sans_mdp = os.path.join(t, "env")
    open(sans_mdp, "w", encoding="utf-8").write("\n".join(l for l in exemple.splitlines() if not l.startswith("POSTGRES_PASSWORD=")))
    try:
        csd.rendre(os.path.join(DOK, "docker-compose.yml"), sans_mdp)
        refuse = False
    except csd.ErreurInterpolation as e:
        refuse = "POSTGRES_PASSWORD" in str(e)
    verifier(refuse, "compose réel : POSTGRES_PASSWORD absent → rendu refusé (comme docker compose config)")
c = csd.rendre(os.path.join(DOK, "docker-compose.yml"), os.path.join(DOK, "env.exemple"))
verifier("photon" not in c["services"], "profil inactif : photon absent")
verifier("photon" in csd.rendre(os.path.join(DOK, "docker-compose.yml"), os.path.join(DOK, "env.exemple"), ("secours",))["services"],
         "profil « secours » : photon présent")
verifier(c["services"]["api"]["networks"].keys() >= {"backend", "dokploy-network"} and set(c["services"]["redis"]["networks"]) == {"backend"},
         "réseaux normalisés en dictionnaire")
verifier(any(v.get("source") == "storage" and v.get("read_only") for v in c["services"]["statique"]["volumes"]), "volume court « :ro » → read_only")
verifier(c["services"]["api"]["build"]["secrets"] == [{"source": "GIT_AUTH_TOKEN"}], "secrets de construction normalisés")
verifier(c["services"]["supervision"]["build"]["context"].replace("\\", "/").endswith("dokploy/supervision"), "contexte de construction local rendu absolu")

if echecs:
    sys.exit(f"{echecs} échec(s)")
print("COMPOSE_SANS_DOCKER_OK")
