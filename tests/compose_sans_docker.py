#!/usr/bin/env python3
"""Rendu du compose SANS Docker (repli des tests sur un poste sans Docker ni droits administrateur).

Reproduit ce dont les tests ont besoin dans `docker compose config --format json` :
  - lecture YAML (ancres et clés de fusion « << ») par PyYAML ;
  - interpolation des variables : ${VAR}, ${VAR:-défaut}, ${VAR-défaut}, ${VAR:?erreur}, ${VAR?erreur}, ${VAR:+alt},
    ${VAR+alt}, $VAR, imbrications (${A:-https://${B:?…}}) ; « $$ » laissé tel quel (comme la sortie de compose) ;
    valeurs lues dans le fichier --env-file, l'environnement du processus étant prioritaire (comme compose) ;
  - profils : un service avec « profiles » n'est rendu que si l'un de ses profils est actif ;
  - formes courtes normalisées : networks, depends_on, environment, expose, volumes, build, secrets de construction.
NON couvert (seul Docker le fait ; la CI GitHub garde `docker compose config`) : validation du schéma officiel de
Compose, conversion des tailles et durées, fusion de plusieurs fichiers, extends, fichiers .env implicites.

Usage autonome : python3 tests/compose_sans_docker.py dokploy/docker-compose.yml dokploy/env.exemple [profil…]
"""
import json
import os
import re
import sys

import yaml

NOM = re.compile(r"[A-Za-z_][A-Za-z0-9_]*")


class ErreurInterpolation(Exception):
    pass


def lire_env(chemin):
    """Fichier KEY=VALEUR (commentaires #, guillemets simples ou doubles retirés), comme --env-file."""
    valeurs = {}
    for ligne in open(chemin, encoding="utf-8").read().splitlines():
        ligne = ligne.strip()
        if not ligne or ligne.startswith("#") or "=" not in ligne:
            continue
        cle, val = ligne.split("=", 1)
        cle = cle.strip()
        if cle.startswith("export "):
            cle = cle[len("export "):].strip()
        val = val.strip()
        if len(val) >= 2 and val[0] == val[-1] and val[0] in "\"'":
            val = val[1:-1]
        elif " #" in val:
            val = val.split(" #", 1)[0].rstrip()
        valeurs[cle] = val
    return valeurs


def interpoler(texte, env):
    sortie, i = [], 0
    while i < len(texte):
        c = texte[i]
        if c != "$":
            sortie.append(c); i += 1; continue
        suivant = texte[i + 1] if i + 1 < len(texte) else ""
        if suivant == "$":
            sortie.append("$$"); i += 2; continue
        if suivant == "{":
            profondeur, j = 1, i + 2
            while j < len(texte) and profondeur:
                if texte[j:j + 2] == "${":
                    profondeur += 1; j += 2; continue
                if texte[j] == "}":
                    profondeur -= 1
                j += 1
            if profondeur:
                raise ErreurInterpolation(f"accolade non fermée : {texte!r}")
            sortie.append(remplacer(texte[i + 2:j - 1], env)); i = j; continue
        m = NOM.match(texte, i + 1)
        if m:
            sortie.append(env.get(m.group(0), "")); i = m.end(); continue
        sortie.append(c); i += 1
    return "".join(sortie)


def remplacer(expr, env):
    m = NOM.match(expr)
    if not m:
        raise ErreurInterpolation(f"nom de variable invalide : ${{{expr}}}")
    nom, reste = m.group(0), expr[m.end():]
    definie = nom in env
    valeur = env.get(nom, "")
    if reste == "":
        return valeur
    for op in (":-", ":?", ":+", "-", "?", "+"):
        if reste.startswith(op):
            arg = reste[len(op):]
            vide = (not definie) or (op.startswith(":") and valeur == "")
            if op in (":-", "-"):
                return interpoler(arg, env) if vide else valeur
            if op in (":?", "?"):
                if vide:
                    raise ErreurInterpolation(f"variable obligatoire {nom} : {interpoler(arg, env)}")
                return valeur
            return "" if vide else interpoler(arg, env)
    raise ErreurInterpolation(f"syntaxe non reconnue : ${{{expr}}}")


def parcourir(objet, env):
    if isinstance(objet, str):
        return interpoler(objet, env)
    if isinstance(objet, list):
        return [parcourir(x, env) for x in objet]
    if isinstance(objet, dict):
        return {k: parcourir(v, env) for k, v in objet.items()}
    return objet


def en_texte(v):
    if v is None:
        return None
    if isinstance(v, bool):
        return "true" if v else "false"
    return str(v)


def volume_court(spec):
    morceaux = spec.split(":")
    if len(morceaux) == 1:
        return {"type": "volume", "target": morceaux[0]}
    source, cible = morceaux[0], morceaux[1]
    options = morceaux[2].split(",") if len(morceaux) > 2 else []
    v = {"type": "bind" if source.startswith((".", "/", "~")) else "volume", "source": source, "target": cible}
    if "ro" in options:
        v["read_only"] = True
    return v


def normaliser_service(s, dossier):
    s = dict(s)
    reseaux = s.get("networks")
    if reseaux is None:
        s["networks"] = {"default": None}
    elif isinstance(reseaux, list):
        s["networks"] = {n: None for n in reseaux}
    dep = s.get("depends_on")
    if isinstance(dep, list):
        s["depends_on"] = {n: {"condition": "service_started"} for n in dep}
    env = s.get("environment")
    if isinstance(env, list):
        env = dict((x.split("=", 1) + [None])[:2] for x in env)
    if isinstance(env, dict):
        s["environment"] = {k: en_texte(v) for k, v in env.items()}
    if "expose" in s:
        s["expose"] = [str(x) for x in s["expose"]]
    if "volumes" in s:
        s["volumes"] = [volume_court(v) if isinstance(v, str) else v for v in s["volumes"]]
    b = s.get("build")
    if isinstance(b, str):
        b = {"context": b}
    if isinstance(b, dict):
        b = dict(b)
        ctx = b.get("context", ".")
        if not re.match(r"^[a-z]+://", ctx) and not ctx.startswith("git@"):
            b["context"] = os.path.normpath(os.path.join(dossier, ctx))
        if "secrets" in b:
            b["secrets"] = [{"source": x} if isinstance(x, str) else x for x in b["secrets"]]
        s["build"] = b
    return s


def rendre(compose, env_file, profils=()):
    """Équivalent (partiel, voir l'en-tête) de `docker compose -f COMPOSE --env-file ENV [--profile P] config --format json`."""
    env = lire_env(env_file)
    env.update(os.environ)
    brut = yaml.safe_load(open(compose, encoding="utf-8"))
    brut = {k: v for k, v in brut.items() if not k.startswith("x-")}
    c = parcourir(brut, env)
    dossier = os.path.dirname(os.path.abspath(compose))
    services = {}
    for nom, s in (c.get("services") or {}).items():
        if s.get("profiles") and not set(s["profiles"]) & set(profils):
            continue
        services[nom] = normaliser_service(s, dossier)
    c["services"] = services
    for cle in ("networks", "volumes", "secrets"):
        if cle in c:
            c[cle] = {k: (v or {}) for k, v in (c[cle] or {}).items()}
    c.setdefault("networks", {}).setdefault("default", {})
    return c


if __name__ == "__main__":
    if len(sys.argv) < 3:
        sys.exit(__doc__)
    try:
        print(json.dumps(rendre(sys.argv[1], sys.argv[2], sys.argv[3:]), indent=2, ensure_ascii=False))
    except ErreurInterpolation as e:
        sys.exit(f"compose_sans_docker : {e}")
