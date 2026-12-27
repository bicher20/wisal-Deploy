#!/usr/bin/env python3
"""Vérification statique de la configuration Dokploy de Wisal (sans démon Docker ni Traefik) :

1. le compose (rendu par `docker compose config`, ou passé en JSON) : aucun port publié, durcissement, réseaux,
   alias, santé, volumes nommés, moindre privilège des variables ;
2. le fichier dynamique Traefik (traefik/wisal.yml) : références de middlewares/services, certificats, et une
   SIMULATION du choix de routeur de Traefik (règles Host/Path/PathPrefix/Method, priorités) sur des requêtes types.

3. la recette, le kit de déploiement, le guide J0 et les fichiers de versions (versions.env, versions-recette.env).

Usage : python3 tests/verifier-config.py   → CONFIG_DOKPLOY_OK
"""
import json
import os
import re
import subprocess
import sys

import yaml

ICI = os.path.dirname(os.path.abspath(__file__))
RACINE = os.path.dirname(ICI)
DOK = os.path.join(RACINE, "dokploy")
erreurs = []


def verifier(cond, message):
    print(("  ok  " if cond else "  KO  ") + message)
    if not cond:
        erreurs.append(message)


# ------------------------------------------------------------------ 1. Compose
# Docker présent (CI) : rendu par `docker compose config`, inchangé, puis comparé au rendu sans Docker (le repli est
# ainsi vérifié à chaque CI). Docker absent (poste sans droits administrateur) ou WISAL_SANS_DOCKER=1 : rendu par
# tests/compose_sans_docker.py (PyYAML), avec la liste de ce qui n'est pas couvert.
sys.path.insert(0, ICI)
import shutil  # noqa: E402

import compose_sans_docker  # noqa: E402

SANS_DOCKER = os.environ.get("WISAL_SANS_DOCKER") == "1" or shutil.which("docker") is None
COMPOSE = os.path.join(DOK, "docker-compose.yml")
if SANS_DOCKER:
    print("  ⚠  MODE SANS DOCKER : compose rendu par tests/compose_sans_docker.py (PyYAML). Non couvert ici, couvert par la CI :"
          " schéma officiel de Compose, normalisations de Docker (tailles, durées), « docker compose config » lui-même.")


def rendre_compose(env_file, profils=()):
    """Compose rendu en JSON (dict) ; None et un KO si le rendu échoue."""
    nom = os.path.relpath(env_file, DOK)
    if SANS_DOCKER:
        try:
            rendu = compose_sans_docker.rendre(COMPOSE, env_file, profils)
        except compose_sans_docker.ErreurInterpolation as e:
            verifier(False, f"rendu du compose sans Docker ({nom}) : {e}")
            return None
        verifier(True, f"rendu du compose sans Docker ({nom})")
        return rendu
    cmd = ["docker", "compose", "-f", COMPOSE, "--env-file", env_file]
    for p in profils:
        cmd += ["--profile", p]
    r = subprocess.run(cmd + ["config", "--format", "json"], capture_output=True, text=True)
    verifier(r.returncode == 0, f"docker compose config ({nom})" + ("" if r.returncode == 0 else " : " + r.stderr[:300]))
    if r.returncode != 0:
        return None
    rendu = json.loads(r.stdout)
    # Le repli sans Docker doit donner le même résultat sur ce que les contrôles lisent
    try:
        repli = compose_sans_docker.rendre(COMPOSE, env_file, profils)
        s1, s2 = rendu["services"], repli["services"]
        ecarts = []
        if set(s1) != set(s2):
            ecarts.append(f"services {sorted(set(s1) ^ set(s2))}")
        for n in set(s1) & set(s2):
            if s1[n].get("image") != s2[n].get("image"):
                ecarts.append(f"{n}.image")
            if set(s1[n].get("networks") or {}) != set(s2[n].get("networks") or {}):
                ecarts.append(f"{n}.networks")
            if (s1[n].get("environment") or {}) != (s2[n].get("environment") or {}):
                ecarts.append(f"{n}.environment")
    except compose_sans_docker.ErreurInterpolation as e:
        ecarts = [str(e)]
    verifier(not ecarts, f"rendu sans Docker identique à docker compose config ({nom} : services, images, réseaux, variables)"
             + (f" (écarts : {ecarts})" if ecarts else ""))
    return rendu


print("Compose")
c = rendre_compose(os.path.join(DOK, "env.exemple"), ("secours",))
if c is None:
    sys.exit(1)
svc = c["services"]
attendus = {"postgres", "redis", "openfga-migrate", "openfga", "clamav", "api", "worker", "statique", "photon", "sauvegarde",
            "supervision", "umami-init", "umami", "umami-admin"}
PONCTUELS = {"openfga-migrate", "umami-init", "umami-admin"}  # tâches lancées à chaque déploiement, puis arrêtées
verifier(set(svc) == attendus, f"services attendus ({', '.join(sorted(attendus))})")
verifier(all(not s.get("ports") for s in svc.values()), "aucun port publié sur l'hôte")
verifier(all("no-new-privileges:true" in (s.get("security_opt") or []) for s in svc.values()), "no-new-privileges partout")
for n in ("api", "worker", "statique", "sauvegarde", "supervision"):
    verifier("ALL" in (svc[n].get("cap_drop") or []), f"{n} : cap_drop ALL")
    verifier(svc[n].get("read_only") is True, f"{n} : système de fichiers en lecture seule")
for n in ("statique", "sauvegarde"):
    verifier(svc[n].get("user") == "1000:1000", f"{n} : utilisateur non root 1000")
for n, s in svc.items():
    if n not in PONCTUELS:
        verifier(bool(s.get("healthcheck", {}).get("test")), f"{n} : healthcheck")
    else:
        verifier(s.get("restart") == "no", f"{n} : tâche ponctuelle (restart: no)")
reseaux = c["networks"]
verifier(reseaux["backend"].get("internal") is True, "réseau backend interne (sans Internet)")
verifier(reseaux["dokploy-network"].get("external") is True, "dokploy-network externe (Traefik de Dokploy)")
for n in ("postgres", "redis", "openfga", "openfga-migrate"):
    verifier(set(svc[n]["networks"]) == {"backend"}, f"{n} : réseau interne uniquement")
for n in ("clamav", "photon"):
    verifier("dokploy-network" not in svc[n]["networks"] and "backend" not in svc[n]["networks"], f"{n} : ni Traefik ni bases")
verifier("dokploy-network" not in svc["sauvegarde"]["networks"], "sauvegarde : pas sur le réseau de Traefik")
# Mesure d'audience : Umami joint la base par le réseau interne et Traefik par son alias ; préparation sans Internet
for n in ("umami-init", "umami-admin"):
    verifier(set(svc[n]["networks"]) == {"backend"}, f"{n} : réseau interne uniquement")
    verifier(svc[n].get("user") == "70:70", f"{n} : utilisateur non root")
for n in ("umami", "umami-init", "umami-admin"):
    verifier("ALL" in (svc[n].get("cap_drop") or []), f"{n} : cap_drop ALL")
verifier(set(svc["umami"]["networks"]) == {"backend", "dokploy-network"}, "umami : réseau interne + Traefik (pas d'autre accès)")
verifier("wisal-umami" in ((svc["umami"]["networks"].get("dokploy-network") or {}).get("aliases") or []), "alias wisal-umami sur dokploy-network")
verifier(svc["umami"]["depends_on"].get("umami-init", {}).get("condition") == "service_completed_successfully", "umami démarre après la création de sa base")
verifier(svc["umami-admin"]["depends_on"].get("umami", {}).get("condition") == "service_healthy", "mot de passe administrateur fixé une fois Umami prêt")
ue = svc["umami"]["environment"]
verifier(ue["DATABASE_URL"].startswith("postgresql://umami:") and ue["DATABASE_URL"].endswith("@postgres:5432/umami"), "umami : rôle et base dédiés (jamais l'utilisateur wisal)")
verifier(ue.get("DISABLE_TELEMETRY") == "1" and ue.get("DISABLE_UPDATES") == "1", "umami : télémétrie et vérification de mise à jour coupées")
verifier("@sha256:" in svc["umami"]["image"], "umami : image épinglée par empreinte (UMAMI_IMAGE)")
verifier(svc["sauvegarde"]["environment"].get("SAUVEGARDE_BASES") == "wisal openfga umami", "sauvegarde : bases wisal, openfga et umami")
verifier(svc["sauvegarde"]["depends_on"].get("umami-init", {}).get("condition") == "service_completed_successfully", "sauvegarde après la création de la base umami")
alias = {n: (svc[n]["networks"].get("dokploy-network") or {}).get("aliases") or [] for n in ("api", "statique")}
verifier("wisal-api" in alias["api"], "alias wisal-api sur dokploy-network")
verifier("wisal-statique" in alias["statique"], "alias wisal-statique sur dokploy-network")
verifier({"4000"} <= set(map(str, svc["api"].get("expose", []))), "api expose 4000")
verifier({"8080", "8081"} <= set(map(str, svc["statique"].get("expose", []))), "statique expose 8080 et 8081")
for nom in ("pgdata", "redisdata", "clamdb", "storage", "photondata", "sauvegardes", "supervision"):
    verifier(nom in c.get("volumes", {}), f"volume nommé {nom}")
verifier(any(v.get("source") == "storage" and v.get("read_only") for v in svc["statique"]["volumes"]), "statique : stockage en lecture seule")
verifier(any(v.get("source") == "storage" and v.get("read_only") for v in svc["sauvegarde"]["volumes"]), "sauvegarde : stockage en lecture seule")
verifier(all(not (v.get("type") == "bind" and not v["source"].startswith("/")) for s in svc.values() for v in s.get("volumes", [])),
         "aucun fichier du dépôt monté par chemin relatif")
env_api = svc["api"]["environment"]
verifier(not any(k.startswith("BACKUP_") for k in env_api), "api : aucune variable de sauvegarde (moindre privilège)")
verifier(env_api.get("TRUST_PROXY_HOPS") == "1", "api : 1 proxy de confiance (Traefik)")
verifier(env_api.get("NODE_ENV") == "production", "api : NODE_ENV=production")
verifier(env_api.get("CLAMAV_HOST") == "clamav", "api : antivirus obligatoire")
verifier("POSTGRES_PASSWORD" not in env_api and "PGPASSWORD" not in env_api, "api : mot de passe PostgreSQL seulement dans DATABASE_URL")
verifier(svc["worker"]["image"] == svc["api"]["image"], "worker et API : même image")
verifier("secours" in svc["photon"].get("profiles", []), "photon : profil « secours » (éteint par défaut)")
# Publication automatique du modèle OpenFGA au démarrage (sans OPENFGA_MODEL_ID à saisir) : l'échec bloque le démarrage
import tempfile
verifier("OPENFGA_MODEL_ID" not in env_api, "api : OPENFGA_MODEL_ID jamais saisi (déterminé au démarrage)")
with tempfile.TemporaryDirectory() as faux:
    open(os.path.join(faux, "node"), "w").write(
        "#!/bin/sh\ncase \"$1\" in dist/scripts/authz-sync.js) [ -n \"$ECHEC\" ] && exit 1;"
        " echo 'export OPENFGA_MODEL_ID=01ABCDEFGHJKMNPQRSTVWXYZ02' ;; *) echo \"lance $1 modele=$OPENFGA_MODEL_ID\" ;; esac\n")
    os.chmod(os.path.join(faux, "node"), 0o755)
    for n, attendu in (("api", "lance dist/src/server.js modele=01ABCDEFGHJKMNPQRSTVWXYZ02"), ("worker", "lance dist/src/worker.js modele=01ABCDEFGHJKMNPQRSTVWXYZ02")):
        cmd = svc[n]["command"]
        verifier(cmd[:2] == ["sh", "-c"] and "authz-sync.js" in cmd[2], f"{n} : publication du modèle OpenFGA avant le démarrage")
        script = cmd[2].replace("$$", "$")
        ok_run = subprocess.run(["sh", "-c", script], env={"PATH": faux + ":/usr/bin:/bin", "ECHEC": ""}, capture_output=True, text=True)
        verifier(ok_run.returncode == 0 and attendu in ok_run.stdout, f"{n} : démarre avec l'identifiant de modèle publié")
        ko_run = subprocess.run(["sh", "-c", script], env={"PATH": faux + ":/usr/bin:/bin", "ECHEC": "1"}, capture_output=True, text=True)
        verifier(ko_run.returncode != 0 and "lance" not in ko_run.stdout, f"{n} : ne démarre pas si la publication échoue")
env_sauv = svc["sauvegarde"]["environment"]
verifier("BACKUP_RESTIC_PASSWORD" in env_sauv and "BACKUP_AGE_RECIPIENTS" not in env_sauv, "sauvegarde : dépôt restic chiffré (mot de passe obligatoire)")
verifier((env_sauv.get("BACKUP_KEEP_DAILY"), env_sauv.get("BACKUP_KEEP_WEEKLY"), env_sauv.get("BACKUP_KEEP_MONTHLY")) == ("7", "4", "6"),
         "sauvegarde : rotation GFS 7 quotidiennes / 4 hebdomadaires / 6 mensuelles par défaut")
verifier(env_sauv.get("BACKUP_CHECK_WEEKDAY") == "7" and env_sauv.get("BACKUP_CHECK_SUBSET") == "5%", "sauvegarde : vérification d'intégrité hebdomadaire")
for n in ("api", "worker"):
    verifier(not any(k.startswith("BACKUP_") and k != "BACKUP_STATUS_FILE" for k in svc[n]["environment"]), f"{n} : pas d'accès au mot de passe des sauvegardes")
verifier(svc["worker"]["environment"].get("BACKUP_STATUS_FILE") == "/sauvegardes/.derniere-reussite", "worker : fichier témoin des sauvegardes (alerte des automatisations)")
cmd_pg = " ".join(svc["postgres"].get("command") or [])
verifier("autovacuum_vacuum_scale_factor=0.05" in cmd_pg and "autovacuum_analyze_scale_factor=0.02" in cmd_pg, "postgres : autovacuum réglé")
dockerfile = open(os.path.join(DOK, "sauvegarde", "Dockerfile"), encoding="utf-8").read()
version = re.search(r"^ARG RESTIC_VERSION=(\d+\.\d+\.\d+)$", dockerfile, re.M)
empreintes = re.findall(r"^ARG RESTIC_SHA256_(AMD64|ARM64)=([0-9a-f]{64})$", dockerfile, re.M)
verifier(bool(version) and version and tuple(map(int, version.group(1).split("."))) >= (0, 17, 0), "restic : version épinglée (≥ 0.17)")
verifier({a for a, _ in empreintes} == {"AMD64", "ARM64"}, "restic : empreintes SHA-256 épinglées (amd64, arm64)")
verifier('sha256sum -c -' in dockerfile and "github.com/restic/restic/releases/download/" in dockerfile, "restic : binaire officiel vérifié par empreinte à la construction")
script = open(os.path.join(DOK, "sauvegarde", "sauvegarde.sh"), encoding="utf-8").read()
verifier("--exclude '*-sm.webp'" in script and "quarantaine" in script and "--exclude '*.tmp-*'" in script, "sauvegarde : vignettes, temporaires et quarantaine exclus")
verifier("pg_dump -d \"$base\" -Fc" in script, "sauvegarde : pg_dump format personnalisé")

# ---- Supervision (Gatus) : durcissement, réseaux minimaux, tableau de bord non publié, sondes, aucun secret en clair
SUP = os.path.join(DOK, "supervision")
conf_sup = yaml.safe_load(open(os.path.join(SUP, "config.yaml"), encoding="utf-8"))
texte_conf_sup = open(os.path.join(SUP, "config.yaml"), encoding="utf-8").read()
dockerfile_sup = open(os.path.join(SUP, "Dockerfile"), encoding="utf-8").read()
SONDES_PUBLIQUES = {"site": "${SUPERVISION_URL_SITE}", "api": "${SUPERVISION_URL_API}/health/live",
                    "admin": "${SUPERVISION_URL_ADMIN}", "media": "${SUPERVISION_URL_MEDIA}/sante"}


def ecarts_supervision(s, conf, texte_conf, dockerfile_txt):
    """Écarts du service « supervision » rendu par le compose et de sa configuration Gatus (liste vide = conforme)."""
    e = []
    if s.get("ports"):
        e.append("port publié")
    if "no-new-privileges:true" not in (s.get("security_opt") or []) or "ALL" not in (s.get("cap_drop") or []):
        e.append("durcissement (no-new-privileges, cap_drop ALL)")
    if s.get("read_only") is not True:
        e.append("système de fichiers inscriptible")
    if s.get("user") != "65534:65534":
        e.append("utilisateur non root 65534 attendu")
    if set(s.get("networks") or {}) != {"default"}:
        e.append(f"réseaux {sorted(s.get('networks') or {})} au lieu de default seul (ni bases ni Traefik)")
    if not (s.get("healthcheck") or {}).get("test"):
        e.append("healthcheck absent")
    if not str(((s.get("deploy") or {}).get("resources") or {}).get("limits", {}).get("memory") or ""):
        e.append("limite mémoire absente")
    if (s.get("logging") or {}).get("options", {}).get("max-size") != "10m":
        e.append("rotation des journaux absente")
    if not any(v.get("source") == "supervision" and v.get("target") == "/data" for v in s.get("volumes", [])):
        e.append("historique hors du volume nommé « supervision »")
    env = s.get("environment") or {}
    interdites = [k for k in env if k.startswith(("BACKUP_", "POSTGRES", "REDIS", "JWT", "TOKEN_", "OPENFGA", "WISAL_GITHUB"))
                  or k in ("DATABASE_URL", "API_INTERNAL_TOKEN", "REVALIDATE_TOKEN")]
    if interdites:
        e.append(f"variables sans rapport avec la supervision : {interdites}")
    if not re.search(r"^FROM twinproduction/gatus:v\d+\.\d+\.\d+@sha256:[0-9a-f]{64}$", dockerfile_txt, re.M):
        e.append("image Gatus non épinglée (version + digest)")
    if not re.search(r"^FROM busybox:[0-9.]+-musl@sha256:[0-9a-f]{64} AS outils$", dockerfile_txt, re.M):
        e.append("busybox non épinglé (version + digest)")
    if not re.search(r"^USER 65534:65534$", dockerfile_txt, re.M):
        e.append("image sans utilisateur non root")
    stockage = conf.get("storage") or {}
    if stockage.get("type") != "sqlite" or not str(stockage.get("path", "")).startswith("/data/"):
        e.append("historique non stocké en SQLite sur /data")
    if "security" in conf:
        e.append("section security inattendue (le tableau de bord n'est pas publié)")
    courriel = (conf.get("alerting") or {}).get("email") or {}
    if courriel.get("password") != "${RESEND_API_KEY}" or courriel.get("to") != "${SUPERVISION_ALERT_EMAIL}":
        e.append("identifiants SMTP ou destinataire écrits en clair (variables ${…} attendues)")
    if courriel.get("host") != "smtp.resend.com" or courriel.get("port") != 465:
        e.append("SMTP Resend (smtp.resend.com:465) attendu")
    sondes = {x["name"]: x for x in conf.get("endpoints") or []}
    for nom, url in SONDES_PUBLIQUES.items():
        x = sondes.get(nom) or {}
        cond = " ".join(x.get("conditions") or [])
        if x.get("url") != url:
            e.append(f"sonde {nom} : adresse {x.get('url')!r} au lieu de {url!r}")
        if not ("[STATUS] == 200" in cond and "[RESPONSE_TIME] <" in cond and "[CERTIFICATE_EXPIRATION] >" in cond):
            e.append(f"sonde {nom} : conditions code HTTP, temps de réponse et certificat attendues")
        if {"type": "email"} not in (x.get("alerts") or []):
            e.append(f"sonde {nom} : alerte e-mail absente")
    if (sondes.get("api-interne") or {}).get("url") != "http://api:4000/health/live":
        e.append("sonde interne de l'API (http://api:4000/health/live) absente")
    # Disponibilité réelle (base, Redis, retard de l'outbox) : réseau interne, 200 ET status ok, alerte e-mail
    pret = sondes.get("api-pret") or {}
    cond_pret = pret.get("conditions") or []
    if pret.get("url") != "http://api:4000/health/ready":
        e.append("sonde de disponibilité de l'API (http://api:4000/health/ready) absente")
    if not ("[STATUS] == 200" in cond_pret and "[BODY].status == ok" in cond_pret and any(c.startswith("[RESPONSE_TIME] <") for c in cond_pret)):
        e.append("sonde api-pret : conditions code 200, [BODY].status == ok et temps de réponse attendues")
    # Une condition par dépendance : l'e-mail de Gatus liste les conditions en échec, donc nomme PostgreSQL, Redis ou l'outbox
    absentes = [k for k in ("database", "redis", "outbox") if f"[BODY].checks.{k} == ok" not in cond_pret]
    if absentes:
        e.append(f"sonde api-pret : dépendances non nommées dans l'alerte : {absentes}")
    if not any(a.get("type") == "email" and a.get("description") for a in pret.get("alerts") or []):
        e.append("sonde api-pret : alerte e-mail absente")
    # Worker, droits non appliqués (A09-4, E9) et antivirus (A11-11). « == ok » : un état absent, inconnu ou illisible est une
    # panne. Seuil d'alerte : plus long que la coupure d'un redéploiement, où le worker ne démarre qu'après l'API.
    # OpenFGA : lu par l'API, qui est sur le réseau des bases ; Gatus n'y est pas et ne doit pas y être.
    for nom, seuil, url, conditions in (
            ("openfga", 3, "http://api:4000/health/ready", ["[BODY].checks.openfga == ok"]),
            ("worker", 5, "http://api:4000/health/ready", ["[BODY].checks.worker == ok"]),
            ("droits", 5, "http://api:4000/health/ready", ["[BODY].checks.outbox_echecs == ok"]),
            ("antivirus", 5, "tcp://clamav:3310", ["[CONNECTED] == true"])):
        x = sondes.get(nom) or {}
        if x.get("url") != url or x.get("conditions") != conditions:
            e.append(f"sonde {nom} : adresse {url} et conditions {conditions} attendues")
        if min([a.get("failure-threshold", 3) for a in x.get("alerts") or []] or [0]) < seuil:
            e.append(f"sonde {nom} : seuil d'au moins {seuil} échecs attendu (redéploiement)")
        if not any(a.get("type") == "email" and a.get("description") for a in x.get("alerts") or []):
            e.append(f"sonde {nom} : alerte e-mail avec consigne absente")
    # Ces états viennent de l'API : quand elle ou PostgreSQL est la vraie cause, l'e-mail doit y renvoyer d'abord (A23, F6)
    for nom in ("openfga", "worker", "droits"):
        if not any("api-interne ou api-pret" in (a.get("description") or "") for a in (sondes.get(nom) or {}).get("alerts") or []):
            e.append(f"sonde {nom} : l'e-mail ne renvoie pas d'abord à api-interne et api-pret")
    fournies = set(env) | {"PATH", "HOME"}
    lignes_utiles = "\n".join(l for l in texte_conf.splitlines() if not l.lstrip().startswith("#"))
    manquantes = sorted(set(re.findall(r"\$\{([A-Z0-9_]+)\}", lignes_utiles)) - fournies)
    if manquantes:
        e.append(f"variables de config.yaml non fournies par le compose : {manquantes}")
    if re.search(r"re_[A-Za-z0-9]{20}|password:\s*\"?(?!\$\{)[^\s\"]+", texte_conf):
        e.append("secret en clair dans config.yaml")
    return e


ecarts_sup = ecarts_supervision(svc["supervision"], conf_sup, texte_conf_sup, dockerfile_sup)
verifier(not ecarts_sup, "supervision : durcissement, réseau default seul, aucun port, sondes, alertes par variables"
         + (f" (écarts : {ecarts_sup})" if ecarts_sup else ""))
verifier(svc["supervision"].get("build", {}).get("context", "").replace("\\", "/").endswith("dokploy/supervision"),
         "supervision : image construite depuis dokploy/supervision (configuration copiée, rien de monté)")
sup_env = svc["supervision"]["environment"]
verifier((sup_env["SUPERVISION_URL_SITE"], sup_env["SUPERVISION_URL_API"], sup_env["SUPERVISION_URL_ADMIN"], sup_env["SUPERVISION_URL_MEDIA"]) ==
         ("https://wisal.ma", "https://api.wisal.ma", "https://admin.wisal.ma", "https://media.wisal.ma"), "supervision : adresses publiques de production")
caddy_statique = open(os.path.join(DOK, "statique", "Caddyfile"), encoding="utf-8").read()
verifier(re.search(r"@sante \{\s*method GET HEAD\s*path /sante\s*\}\s*respond @sante \"ok\" 200", caddy_statique) is not None,
         "statique : sonde publique media /sante (GET/HEAD, réponse « ok »)")
# Contrôle négatif : chaque écart doit être détecté (sinon le contrôle ci-dessus ne prouverait rien)
import copy
alterations = {
    "port publié": lambda s, c: s.update(ports=[{"target": 8080, "published": "8080"}]),
    "Traefik (dokploy-network)": lambda s, c: s["networks"].update({"dokploy-network": None}),
    "réseau des bases": lambda s, c: s["networks"].update({"backend": None}),
    "cap_drop retiré": lambda s, c: s.pop("cap_drop"),
    "lecture seule retirée": lambda s, c: s.pop("read_only"),
    "utilisateur root": lambda s, c: s.pop("user"),
    "mot de passe SMTP en clair": lambda s, c: c["alerting"]["email"].update(password="re_FACTICE"),
    "sonde site sans condition de certificat": lambda s, c: c["endpoints"][0].update(conditions=["[STATUS] == 200", "[RESPONSE_TIME] < 3000"]),
    "variable non fournie": lambda s, c: s["environment"].pop("SUPERVISION_URL_MEDIA"),
    "accès aux secrets de la base": lambda s, c: s["environment"].update(DATABASE_URL="postgres://"),
    "sonde /health/ready retirée": lambda s, c: c.update(endpoints=[x for x in c["endpoints"] if x["name"] != "api-pret"]),
    "sonde /health/ready sans contrôle du corps": lambda s, c: next(x for x in c["endpoints"] if x["name"] == "api-pret").update(
        conditions=["[STATUS] == 200", "[RESPONSE_TIME] < 2000"]),
    "sonde /health/ready sans alerte": lambda s, c: next(x for x in c["endpoints"] if x["name"] == "api-pret").update(alerts=[]),
    "sonde du worker muette si l'état manque": lambda s, c: next(x for x in c["endpoints"] if x["name"] == "worker").update(
        conditions=["[BODY].checks.worker != ko"]),
    "alerte du worker à chaque redéploiement": lambda s, c: next(x for x in c["endpoints"] if x["name"] == "worker")["alerts"][0].update(
        {"failure-threshold": 2}),
    "PostgreSQL non nommé dans l'alerte": lambda s, c: next(x for x in c["endpoints"] if x["name"] == "api-pret")["conditions"].remove("[BODY].checks.database == ok"),
    "sonde d'OpenFGA retirée": lambda s, c: c.update(endpoints=[x for x in c["endpoints"] if x["name"] != "openfga"]),
    "sonde des droits retirée": lambda s, c: c.update(endpoints=[x for x in c["endpoints"] if x["name"] != "droits"]),
    "sonde de l'antivirus sans alerte": lambda s, c: next(x for x in c["endpoints"] if x["name"] == "antivirus").pop("alerts"),
}
for nom_alt, alterer in alterations.items():
    s_alt, c_alt = copy.deepcopy(svc["supervision"]), copy.deepcopy(conf_sup)
    alterer(s_alt, c_alt)
    verifier(bool(ecarts_supervision(s_alt, c_alt, texte_conf_sup, dockerfile_sup)), f"contrôle négatif supervision : « {nom_alt} » détecté")
verifier(bool(ecarts_supervision(svc["supervision"], conf_sup, texte_conf_sup, dockerfile_sup.replace("@sha256:", "@sha256:x"))),
         "contrôle négatif supervision : image non épinglée détectée")

# ---- Sonde et arrêt du worker (A09-4) : témoin de progression, sans casser une image de l'API qui ne l'écrit pas encore
secours = yaml.safe_load(open(os.path.join(RACINE, "secours-caddy", "docker-compose.yml"), encoding="utf-8"))["services"]
import time  # noqa: E402
for origine, w in (("dokploy", svc["worker"]), ("secours-caddy", secours["worker"])):
    verifier(str(w.get("stop_grace_period")) in ("35s", "35000000000"), f"{origine}, worker : 35 s pour finir ses tâches avant l'arrêt forcé")
    sonde = w["healthcheck"]["test"]
    verifier(sonde[0] == "CMD-SHELL" and w["healthcheck"].get("start_period") is not None, f"{origine}, worker : sonde et délai de démarrage")
    with tempfile.TemporaryDirectory() as faux:
        base = faux.replace("\\", "/")
        script = sonde[1].replace("$$", "$").replace("/app/", base + "/app/").replace("/tmp/worker-sante", base + "/worker-sante").replace("kill -0 1", "echo processus")

        def sonder():
            return subprocess.run(["sh", "-c", script], capture_output=True, text=True)
        ancienne = sonder()
        verifier(ancienne.returncode == 0 and "processus" in ancienne.stdout, f"{origine}, worker : image sans témoin → ancienne sonde (processus présent)")
        os.makedirs(os.path.join(faux, "app", "dist", "src", "modules", "health"))
        open(os.path.join(faux, "app", "dist", "src", "modules", "health", "worker.temoin.js"), "w").close()
        verifier(sonder().returncode != 0, f"{origine}, worker : témoin jamais écrit → malade")
        temoin = os.path.join(faux, "worker-sante")
        open(temoin, "w").close()
        verifier(sonder().returncode == 0, f"{origine}, worker : témoin récent → sain")
        os.utime(temoin, (time.time() - 300, time.time() - 300))
        verifier(sonder().returncode != 0, f"{origine}, worker : témoin vieux de 5 minutes → malade")

# ---- Processeurs et images (A12-12), voie de secours (A12-11)
for n in ("clamav", "api", "worker", "sauvegarde"):
    limites = ((svc[n].get("deploy") or {}).get("resources") or {}).get("limits") or {}
    verifier(0 < float(limites.get("cpus") or 0) <= 4, f"{n} : limite de processeur ({limites.get('cpus')})")


def en_mo(valeur):
    """« 1G », « 768M » ou des octets (docker compose config) → Mo."""
    m = re.fullmatch(r"(\d+)([MG]?)", str(valeur or "0"))
    return int(m.group(1)) * {"M": 1, "G": 1024}[m.group(2)] if m and m.group(2) else int(valeur or 0) // (1024 * 1024)


memoires = {n: en_mo((((s.get("deploy") or {}).get("resources") or {}).get("limits") or {}).get("memory")) for n, s in svc.items() if n not in PONCTUELS}
verifier(all(memoires.values()), "mémoire bornée pour chaque service permanent" + ("" if all(memoires.values()) else f" ({memoires})"))
verifier(memoires["api"] == 1024 and en_mo(secours["api"]["deploy"]["resources"]["limits"]["memory"]) == 1024,
         "api : 1 Go (dokploy et secours-caddy), la taille que l'API partage entre PDF, vidéos et images")
total_memoire = sum(memoires.values()) + 768 + 512  # site et admin : plafonds saisis dans Dokploy (guide § 7.3)
verifier(total_memoire <= 12 * 1024, f"mémoire : {total_memoire} Mo de plafonds en production, Photon compris (au plus 12 Go sur 16)")
EPINGLEE = re.compile(r"@sha256:[0-9a-f]{64}$")
for origine, services_ in (("dokploy", svc), ("secours-caddy", secours)):
    libres = sorted(n for n, s in services_.items() if not s.get("build") and not EPINGLEE.search(s["image"])
                    and not s["image"].startswith(("wisal-umami-init:", "ghcr.io/bicher20/wisal-")))
    verifier(not libres, f"{origine} : images externes épinglées par empreinte" + (f" (mobiles : {libres})" if libres else ""))
for d in ("postgres", "sauvegarde", "statique", "supervision", "umami"):
    bases_img = re.findall(r"^FROM (\S+)", open(os.path.join(DOK, d, "Dockerfile"), encoding="utf-8").read(), re.M)
    verifier(bool(bases_img) and all(EPINGLEE.search(x) for x in bases_img), f"{d}/Dockerfile : image de base épinglée par empreinte")
brut_secours = open(os.path.join(RACINE, "secours-caddy", "docker-compose.yml"), encoding="utf-8").read()
exemple_secours = open(os.path.join(RACINE, "secours-caddy", "env-deploiement.exemple"), encoding="utf-8").read()
verifier(brut_secours.count("${WISAL_VERSION:?") == 2 and not re.search(r"^[^#]*latest", brut_secours, re.M) and not re.search(r"^\w+=latest", exemple_secours, re.M),
         "secours-caddy : version de l'API obligatoire, jamais « latest »")

# ---- Contrôle externe et restauration des sauvegardes
ci_brut = open(os.path.join(RACINE, ".github", "workflows", "ci.yml"), encoding="utf-8").read()
base_pg = re.search(r"^FROM (\S+)", open(os.path.join(DOK, "postgres", "Dockerfile"), encoding="utf-8").read(), re.M).group(1)
verifier((yaml.safe_load(ci_brut)["jobs"].get("sauvegarde") or {}).get("services", {}).get("postgres", {}).get("image") == base_pg
         and "bash tests/tester-sauvegarde.sh" in ci_brut, "CI : sauvegarde et restauration essayées sur la même image PostgreSQL que la production")
verifier([n for n in svc if "BACKUP_PING_URL" in (svc[n].get("environment") or {})] == ["sauvegarde"], "BACKUP_PING_URL : service sauvegarde seulement")
restauration = open(os.path.join(DOK, "sauvegarde", "restaurer.sh"), encoding="utf-8").read()
code_restauration = "\n".join(l for l in restauration.splitlines() if not l.lstrip().startswith("#"))
verifier("COPY restaurer.sh /usr/local/bin/wisal-restauration" in dockerfile and "--clean" not in code_restauration and "--exit-on-error" in code_restauration
         and "--no-lock" in code_restauration, "restauration : script dans l'image, base neuve (jamais --clean), dépôt lisible en lecture seule")

dep = svc["sauvegarde"].get("depends_on", {})
verifier("api" in dep and "api" in svc["statique"].get("depends_on", {}), "le volume storage est créé par l'API (propriétaire uid 1000)")
brut = open(os.path.join(DOK, "docker-compose.yml"), encoding="utf-8").read()
vars_compose = set(re.findall(r"\$\{([A-Z0-9_]+)", brut))
vars_exemple = set(re.findall(r"^#?\s*([A-Z0-9_]+)=", open(os.path.join(DOK, "env.exemple"), encoding="utf-8").read(), re.M))
internes = {"SITE_REVALIDATE_URL", "PHOTON_URL", "TILES_HOST_DIR", "BACKUP_NFS_HOST_DIR"}
manquantes = sorted(vars_compose - vars_exemple - internes)
verifier(not manquantes, "chaque variable du compose figure dans env.exemple" + (f" (manquantes : {manquantes})" if manquantes else ""))

doc = open(os.path.join(RACINE, "docs", "09-deploiement.md"), encoding="utf-8").read()
lisezmoi = open(os.path.join(RACINE, "README.md"), encoding="utf-8").read()
verifier("--clean --if-exists --no-owner" not in doc and "pg_restore --clean" not in doc and doc.count("wisal-restauration bases") >= 2,
         "guide : restauration par wisal-restauration, plus de « pg_restore --clean »")
directs = [l.strip()[:80] for t in (doc, lisezmoi) for l in t.splitlines() if re.search(r"git (commit|add)[^`\n]*versions|git push( origin main)?( &&|$|`)", l)]
verifier(not directs, "guide et README : versions modifiées par PR (versions.sh pr), aucun envoi direct sur main" + (f" (lignes : {directs})" if directs else ""))
non_doc = sorted(v for v in vars_compose - internes if v not in doc)
verifier(not non_doc, "chaque variable du compose est expliquée dans docs/09-deploiement.md" + (f" (absentes : {non_doc})" if non_doc else ""))
exemple_txt = open(os.path.join(DOK, "env.exemple"), encoding="utf-8").read()
verifier("HOST" not in env_api and "WISAL_COMMIT" not in env_api, "api : ni HOST (écoute limitée au conteneur, Traefik ne la joindrait plus) ni WISAL_COMMIT (construction seulement)")
p11 = doc.partition("### 11.4")[2].partition("\n## 12")[0]
pa = p11.partition("#### Parcours A")[2].partition("#### Parcours B")[0]
pb = p11.partition("#### Parcours B")[2].partition("#### ")[0]
verifier("create-super-admin" in pa and "seed-legal" in pa and "Partenaires" in pa and "wisal-sauvegarde" in pa and "bash ~/preparer-api.sh" not in pa and "structures-reprise.js" not in pa,
         "guide § 11.4, parcours A : base vide, sans outil qui demande une API existante")
verifier(all(m in pb for m in ("bash ~/preparer-api.sh", "bash ~/preparer-api.sh --recette", "--migrations-verifiees", "structures-reprise.js --appliquer", "wisal-sauvegarde"))
         and pb.index("wisal-sauvegarde") < pb.index("bash ~/preparer-api.sh"), "guide § 11.4, parcours B : sauvegarde avant la préparation, commandes de la recette écrites")
# Une variable facultative (défaut « :- » dans le compose) laissée à une valeur d'exemple activerait une destination, une
# adresse ou une image inexistante dès le premier Deploy (A12-8) ; seules les obligatoires portent une valeur FACTICE.
obligatoires = set(re.findall(r"\$\{([A-Z0-9_]+):\?", brut))
for nom_ex, texte_ex in (("env.exemple", exemple_txt), ("recette/env.exemple", open(os.path.join(DOK, "recette", "env.exemple"), encoding="utf-8").read())):
    actives = dict(re.findall(r"^([A-Z0-9_]+)=(.+)$", texte_ex, re.M))
    factices = sorted(k for k, v in actives.items() if k not in obligatoires and k not in ("RESEND_WEBHOOK_SECRET", "WISAL_GITHUB_TOKEN", "EMAIL_REDIRECT_TO")
                      and re.search(r"factice|remplacer|exemple", v, re.I))
    verifier(not factices, f"{nom_ex} : aucune valeur d'exemple active pour une variable facultative" + (f" ({factices})" if factices else ""))
    verifier(re.fullmatch(r"ghcr\.io/umami-software/umami:\d+\.\d+\.\d+@sha256:[0-9a-f]{64}", actives.get("UMAMI_IMAGE", "")) is not None, f"{nom_ex} : vraie empreinte de l'image d'Umami")
mdp = re.search(r"^BACKUP_RESTIC_PASSWORD=(.*)$", exemple_txt, re.M)
verifier(bool(mdp) and "FACTICE" in mdp.group(1), "env.exemple : mot de passe des sauvegardes factice (refusé par le script)")
for motif in ("AGE-SECRET-KEY-1", "re_[A-Za-z0-9]{20}", "AIza[0-9A-Za-z_-]{30}", "github_pat_[A-Za-z0-9]{22}_[A-Za-z0-9]{59}", "gh[pousr]_[A-Za-z0-9]{36}"):
    verifier(not re.search(motif, open(os.path.join(DOK, "env.exemple"), encoding="utf-8").read() + doc), f"aucun secret réel ({motif}) dans env.exemple ni la doc")

# ------------------------------------------------------------------ 2. Traefik
print("Traefik (traefik/wisal.yml)")
t = yaml.safe_load(open(os.path.join(DOK, "traefik", "wisal.yml"), encoding="utf-8"))["http"]
routeurs, mws, services = t["routers"], t["middlewares"], t["services"]
for nom, r in routeurs.items():
    for m in r.get("middlewares", []):
        verifier(m in mws, f"{nom} : middleware {m} défini")
    verifier(r["service"] in services or r["service"] == "noop@internal", f"{nom} : service {r['service']} défini")
    if "websecure" in r["entryPoints"]:
        verifier(r.get("tls", {}).get("certResolver") == "letsencrypt", f"{nom} : certificat Let's Encrypt (résolveur Dokploy)")
hotes = set(re.findall(r"Host\(`([^`]+)`\)", " ".join(r["rule"] for r in routeurs.values())))
verifier(hotes == {"wisal.ma", "www.wisal.ma", "api.wisal.ma", "admin.wisal.ma", "media.wisal.ma", "tiles.wisal.ma", "stats.wisal.ma"}, "7 noms publics routés")
urls = {n: s["loadBalancer"]["servers"][0]["url"] for n, s in services.items()}
verifier(urls == {"wisal-site": "http://wisal-front:3000", "wisal-admin": "http://wisal-admin:3200", "wisal-api": "http://wisal-api:4000",
                  "wisal-media": "http://wisal-statique:8080", "wisal-tuiles": "http://wisal-statique:8081", "wisal-umami": "http://wisal-umami:3000"},
         "services : noms Dokploy (wisal-front, wisal-admin) et alias du compose")
verifier(mws["wisal-corps-api"]["buffering"]["maxRequestBodyBytes"] == 110 * 1024 * 1024, "API : envois limités à 110 Mio")
verifier(mws["wisal-securite"]["headers"]["stsSeconds"] >= 31536000 and mws["wisal-securite"]["headers"]["contentTypeNosniff"], "HSTS 1 an + nosniff")
verifier(mws["wisal-interdit"]["ipAllowList"]["sourceRange"] == ["127.0.0.1/32"], "middleware de refus systématique")
verifier(mws["wisal-admin-ip"]["ipAllowList"]["sourceRange"] == ["0.0.0.0/0", "::/0"], "liste d'IP admin ouverte par défaut (facultative)")
verifier("rateLimit" in mws["wisal-debit-site"], "limite de débit du site")


def evaluer(regle, hote, chemin, methode):
    """Traduit une règle Traefik (Host, Path, PathPrefix, Method, &&, ||, parenthèses) en expression Python."""
    expr = regle
    expr = re.sub(r"Host\(`([^`]+)`\)", lambda m: repr(hote == m.group(1)), expr)
    expr = re.sub(r"PathPrefix\(`([^`]+)`\)", lambda m: repr(chemin.startswith(m.group(1))), expr)
    expr = re.sub(r"Path\(`([^`]+)`\)", lambda m: repr(chemin == m.group(1)), expr)
    expr = re.sub(r"Method\(`([^`]+)`\)", lambda m: repr(methode == m.group(1)), expr)
    expr = expr.replace("&&", " and ").replace("||", " or ")
    assert re.fullmatch(r"[\sA-Za-z()]*", expr), f"règle non reconnue : {regle}"
    return eval(expr)  # noqa: S307 — expression réduite à True/False/and/or/parenthèses (contrôlé ci-dessus)


def router(entree, hote, chemin, methode="GET", rts=None):
    candidats = []
    for nom, r in (rts or routeurs).items():
        if entree in r["entryPoints"] and evaluer(r["rule"], hote, chemin, methode):
            # Priorité Traefik : explicite, sinon longueur de la règle
            candidats.append((r.get("priority", len(r["rule"])), nom))
    return max(candidats)[1] if candidats else None


def chaine(nom, rts=None):
    return (rts or routeurs)[nom].get("middlewares", []) if nom else []


cas = [
    ("websecure", "wisal.ma", "/", "GET", "wisal-site"),
    ("websecure", "wisal.ma", "/api/revalidate", "POST", "wisal-site-revalidation"),
    ("websecure", "wisal.ma", "/api/revalidate/tag", "POST", "wisal-site-revalidation"),
    ("websecure", "wisal.ma", "/api/revalidatex", "GET", "wisal-site"),
    ("websecure", "www.wisal.ma", "/immo", "GET", "wisal-www"),
    ("websecure", "api.wisal.ma", "/api/immo/listings", "GET", "wisal-api"),
    ("websecure", "api.wisal.ma", "/api/immo/listings", "POST", "wisal-api-envois"),
    ("websecure", "api.wisal.ma", "/api/files/abc", "GET", "wisal-api"),
    ("websecure", "api.wisal.ma", "/api/admin/overview", "GET", "wisal-api-admin"),
    ("websecure", "api.wisal.ma", "/api/admin/users", "POST", "wisal-api-admin"),
    ("websecure", "api.wisal.ma", "/api/administrateur", "GET", "wisal-api"),
    ("websecure", "admin.wisal.ma", "/connexion", "GET", "wisal-admin"),
    ("websecure", "media.wisal.ma", "/immo/a.webp", "GET", "wisal-media"),
    ("websecure", "tiles.wisal.ma", "/current.pmtiles", "GET", "wisal-tuiles"),
    ("websecure", "stats.wisal.ma", "/websites", "GET", "wisal-stats"),
    ("websecure", "stats.wisal.ma", "/api/send", "POST", "wisal-stats-collecte"),
    ("websecure", "stats.wisal.ma", "/script.js", "GET", "wisal-stats-collecte"),
    ("websecure", "stats.wisal.ma", "/api/websites/x/stats", "GET", "wisal-stats"),
    ("websecure", "pirate.example", "/", "GET", None),
    ("web", "wisal.ma", "/", "GET", "wisal-http"),
    ("web", "tiles.wisal.ma", "/x", "GET", "wisal-http"),
]
for entree, hote, chemin, methode, attendu in cas:
    obtenu = router(entree, hote, chemin, methode)
    verifier(obtenu == attendu, f"{entree} {methode} {hote}{chemin} → {attendu} (obtenu {obtenu})")
verifier("wisal-interdit" in chaine("wisal-site-revalidation"), "revalidation refusée depuis Internet")
verifier("wisal-interdit" in chaine("wisal-stats-collecte"), "collecte directe d'Umami refusée depuis Internet (l'API collecte)")
verifier("wisal-panneau-cloudflare" in chaine("wisal-stats") and "wisal-noindex" in chaine("wisal-stats"), "tableau Umami : Cloudflare seulement (Access), jamais indexé")
verifier("wisal-admin-ip" in chaine("wisal-admin") and "wisal-admin-ip" in chaine("wisal-api-admin"), "liste d'IP sur admin.* et /api/admin/*")
verifier("wisal-admin-ip" not in chaine("wisal-api") and "wisal-admin-ip" not in chaine("wisal-site"), "liste d'IP absente du public")
verifier("wisal-debit-site" in chaine("wisal-site"), "limite de débit devant le site")
verifier("wisal-noindex" in chaine("wisal-admin"), "admin non indexé")
verifier("wisal-corps-api" in chaine("wisal-api-envois") and "wisal-corps-api" not in chaine("wisal-api"),
         "limite de taille sur les envois seulement (téléchargements en flux intacts)")
verifier(all("wisal-compression" not in chaine(n) for n in ("wisal-media", "wisal-tuiles")), "pas de compression sur media/tuiles (Range)")
verifier(all("wisal-securite" in chaine(n) for n, r in routeurs.items() if "websecure" in r["entryPoints"]), "en-têtes de sécurité sur tous les routeurs HTTPS")
verifier(chaine("wisal-http") == ["wisal-vers-https"], "HTTP redirigé vers HTTPS")

# ------------------------------------------------------------------ 3. Recette (test.wisal.ma) : même compose, autre instance
print("Recette (recette/env.exemple + traefik/wisal-recette.yml)")


rec = rendre_compose(os.path.join(DOK, "recette", "env.exemple"))
prod = c
if rec:
    rs, ps = rec["services"], prod["services"]
    sr = rs["supervision"]["environment"]
    verifier((sr["SUPERVISION_URL_SITE"], sr["SUPERVISION_URL_API"], sr["SUPERVISION_URL_ADMIN"], sr["SUPERVISION_URL_MEDIA"]) ==
             ("https://test.wisal.ma", "https://api-test.wisal.ma", "https://admin-test.wisal.ma", "https://media-test.wisal.ma"),
             "recette : la supervision sonde les adresses de recette, jamais la production")
    verifier(not ecarts_supervision(rs["supervision"], conf_sup, texte_conf_sup, dockerfile_sup), "recette : supervision durcie (mêmes contrôles)")
    for n in ("postgres", "api", "worker", "statique", "sauvegarde", "supervision"):
        verifier(rs[n]["image"].endswith("-test") and not ps[n]["image"].endswith("-test"), f"{n} : image distincte en recette ({rs[n]['image']}), inchangée en production ({ps[n]['image']})")
    al = lambda cfg, n: (cfg[n]["networks"].get("dokploy-network") or {}).get("aliases") or []
    verifier(al(rs, "api") == ["wisal-api-test"] and al(rs, "statique") == ["wisal-statique-test"], "recette : alias wisal-api-test et wisal-statique-test")
    verifier(not (set(al(rs, "api") + al(rs, "statique")) & set(al(ps, "api") + al(ps, "statique"))), "aucun alias réseau partagé entre production et recette")
    er, ep = rs["api"]["environment"], ps["api"]["environment"]
    verifier((er["WEB_URL"], er["ADMIN_URL"], er["API_PUBLIC_URL"], er["MEDIA_PUBLIC_URL"]) ==
             ("https://test.wisal.ma", "https://admin-test.wisal.ma", "https://api-test.wisal.ma", "https://media-test.wisal.ma"), "recette : adresses à un seul niveau (certificat Cloudflare *.wisal.ma)")
    verifier((ep["WEB_URL"], ep["ADMIN_URL"], ep["API_PUBLIC_URL"], ep["MEDIA_PUBLIC_URL"]) ==
             ("https://wisal.ma", "https://admin.wisal.ma", "https://api.wisal.ma", "https://media.wisal.ma"), "production : adresses inchangées (déduites de WISAL_DOMAIN)")
    verifier(bool(er.get("EMAIL_REDIRECT_TO")) and ep.get("EMAIL_REDIRECT_TO") == "", "e-mails redirigés en recette, jamais en production")
    verifier(er.get("DEMO_DATA_ALLOWED") == "true" and ep.get("DEMO_DATA_ALLOWED") == "false", "données d'exemple : autorisées en recette, interdites en production")
    verifier(er["DEMO_ACCOUNTS_FILE"].startswith("/tmp/"), "comptes de démonstration écrits en mémoire (/tmp, système en lecture seule)")
    verifier(er["CMI_TEST_MODE"] == "true" and "testpayment" in er["CMI_GATEWAY_URL"], "recette : CMI en mode test")
    verifier(er["CMI_ENABLED"] == "false" and ep["CMI_ENABLED"] == "false", "paiement par carte coupé par défaut, en recette comme en production")
    verifier(er["CMI_TEST_AUTORISE"] == "true" and ep["CMI_TEST_AUTORISE"] == "false", "CMI : mode test autorisé en recette seulement")
    verifier(not er.get("GOOGLE_CLIENT_ID"), "recette : connexion Google désactivée")
    verifier(er["SITE_REVALIDATE_URL"] == "http://wisal-front-test:3000/api/revalidate", "recette : revalidation du site de recette")
    src = [v.get("source") for v in rs["sauvegarde"]["volumes"] if v.get("target") == "/externe"]
    verifier(src == ["/srv/wisal/externe/recette"], "recette : dépôt de sauvegardes séparé (/srv/wisal/externe/recette)")
    brut_rec = open(os.path.join(DOK, "recette", "env.exemple"), encoding="utf-8").read()
    vars_rec = set(re.findall(r"^#?\s*([A-Z0-9_]+)=", brut_rec, re.M))
    manq = sorted(vars_compose - vars_rec - {"PHOTON_URL", "TILES_HOST_DIR"})
    verifier(not manq, "recette/env.exemple couvre les variables du compose" + (f" (manquantes : {manq})" if manq else ""))
    verifier(not re.search(r"re_[A-Za-z0-9]{20}|AIza[0-9A-Za-z_-]{30}", brut_rec), "recette/env.exemple sans secret réel")

tr = yaml.safe_load(open(os.path.join(DOK, "traefik", "wisal-recette.yml"), encoding="utf-8"))["http"]
fusion = dict(routeurs); fusion.update(tr["routers"])
verifier(not (set(tr["routers"]) & set(routeurs)) and not (set(tr["services"]) & set(services)), "recette : noms de routeurs et services distincts de la production")
for nom, r in tr["routers"].items():
    for m in r.get("middlewares", []):
        verifier(m in mws, f"{nom} : middleware {m} défini (wisal.yml)")
    verifier(r["service"] in tr["services"] or r["service"] == "noop@internal", f"{nom} : service {r['service']} défini")
    if "websecure" in r["entryPoints"]:
        verifier(r.get("tls", {}).get("certResolver") == "letsencrypt", f"{nom} : certificat Let's Encrypt")
        verifier("wisal-securite" in r["middlewares"], f"{nom} : en-têtes de sécurité")
        verifier("wisal-noindex" in r["middlewares"] or "wisal-interdit" in r["middlewares"], f"{nom} : jamais indexé")
hotes_rec = set(re.findall(r"Host\(`([^`]+)`\)", " ".join(r["rule"] for r in tr["routers"].values())))
verifier(hotes_rec == {"test.wisal.ma", "admin-test.wisal.ma", "api-test.wisal.ma", "media-test.wisal.ma", "stats-test.wisal.ma"} and not (hotes_rec & hotes), "5 noms de recette, aucun en commun avec la production")
verifier(all(h.count(".") == 2 for h in hotes_rec), "noms de recette à un seul niveau sous wisal.ma")
verifier({n: s["loadBalancer"]["servers"][0]["url"] for n, s in tr["services"].items()} ==
         {"wisal-test-site": "http://wisal-front-test:3000", "wisal-test-admin": "http://wisal-admin-test:3200",
          "wisal-test-api": "http://wisal-api-test:4000", "wisal-test-media": "http://wisal-statique-test:8080",
          "wisal-test-umami": "http://wisal-umami-test:3000"}, "recette : services vers les instances -test")
cas_rec = [
    ("websecure", "test.wisal.ma", "/", "GET", "wisal-test-site"),
    ("websecure", "test.wisal.ma", "/api/revalidate", "POST", "wisal-test-site-revalidation"),
    ("websecure", "admin-test.wisal.ma", "/connexion", "GET", "wisal-test-admin"),
    ("websecure", "api-test.wisal.ma", "/health", "GET", "wisal-test-api"),
    ("websecure", "api-test.wisal.ma", "/api/immo/listings", "POST", "wisal-test-api-envois"),
    ("websecure", "media-test.wisal.ma", "/immo/a.webp", "GET", "wisal-test-media"),
    ("web", "test.wisal.ma", "/", "GET", "wisal-test-http"),
    ("websecure", "wisal.ma", "/", "GET", "wisal-site"),
    ("websecure", "api.wisal.ma", "/api/admin/users", "GET", "wisal-api-admin"),
    ("web", "wisal.ma", "/", "GET", "wisal-http"),
]
for entree, hote, chemin, methode, attendu in cas_rec:
    obtenu = router(entree, hote, chemin, methode, fusion)
    verifier(obtenu == attendu, f"(fusion prod + recette) {entree} {methode} {hote}{chemin} → {attendu} (obtenu {obtenu})")
verifier("wisal-panneau-cloudflare" in chaine("wisal-test-site", fusion) and "wisal-panneau-cloudflare" in chaine("wisal-test-admin", fusion),
         "site et admin de recette : uniquement via Cloudflare (Access non contournable)")
verifier("wisal-interdit" in chaine("wisal-test-site-revalidation", fusion), "recette : revalidation refusée depuis Internet")

# ------------------------------------------------------------------ 4. Kit de déploiement et guide J0
print("Kit de déploiement et guide J0")
racine = RACINE
for f in ("scripts/wisal-doctor.sh", "scripts/generer-secrets.sh", "scripts/installer-runner-github.sh", "scripts/versions.sh", "scripts/preparer-api.sh"):
    chemin = os.path.join(racine, f)
    verifier(os.path.exists(chemin) and os.access(chemin, os.X_OK), f"{f} présent et exécutable")
    verifier(f in doc, f"{f} expliqué dans docs/09-deploiement.md")
partie = doc.split("## Mise en ligne en 10 étapes", 1)
verifier(len(partie) == 2, "docs/09 : page « Mise en ligne en 10 étapes »")
if len(partie) == 2:
    guide = partie[1].split("\n## ", 1)[0]
    etapes = re.split(r"\n### Étape (\d+) — ", guide)[1:]
    numeros = [int(n) for n in etapes[0::2]]
    completes = 0
    for n, corps in zip(numeros, etapes[1::2]):
        manque = [m for m in ("**Qui**", "**Temps**", "**Vérification**", "wisal-doctor") if m not in corps]
        verifier(not manque, f"étape {n} : qui, temps, vérification par wisal-doctor" + (f" (manque {manque})" if manque else ""))
        completes += not manque
    verifier(numeros == list(range(1, 11)) and completes == 10, "guide J0 : 10 étapes complètes")
    for mot in ("ssh-keygen -t ed25519", "Storage Space", "NFS", "2FA", "Cloudflare Access", "seed-legal", "stockage-reprise",
                "wisal-sauvegarde --verifier", "generer-secrets", "WISAL PRÊT", "PowerShell"):
        verifier(mot in partie[1], f"guide J0 : {mot}")

# ------------------------------------------------------------------ 5. Versions et construction depuis les dépôts applicatifs
print("Versions (versions.env) et construction depuis les dépôts applicatifs")
for n in ("api", "worker"):
    b = svc[n].get("build") or {}
    verifier(b.get("context") == "https://github.com/bicher20/wisal-backend.git#production",
             f"{n} : construit depuis le dépôt wisal-backend, branche d'environnement « production » (obtenu {b.get('context')})")
    verifier(b.get("dockerfile") == "Dockerfile", f"{n} : Dockerfile du dépôt de l'API (l'image se construit depuis le dépôt de l'appli)")
    verifier(str((b.get("args") or {}).get("BUILDKIT_CONTEXT_KEEP_GIT_DIR")) == "1", f"{n} : commit construit lisible par le Dockerfile (/app/VERSION)")
    verifier([x.get("source") for x in b.get("secrets", [])] == ["GIT_AUTH_TOKEN"], f"{n} : jeton de lecture passé en secret de construction (GIT_AUTH_TOKEN)")
    verifier(not any("GITHUB" in k or "GIT_AUTH" in k for k in svc[n].get("environment", {})), f"{n} : jeton GitHub absent de l'environnement d'exécution")
verifier((c.get("secrets") or {}).get("GIT_AUTH_TOKEN", {}).get("environment") == "WISAL_GITHUB_TOKEN", "secret GIT_AUTH_TOKEN lu dans WISAL_GITHUB_TOKEN (onglet Environment)")
if rec:
    verifier(rec["services"]["api"]["build"]["context"].endswith("#recette"), "recette : construite depuis la branche « recette »")
verifier(not re.search(r"wisal-backend\.git#[0-9a-f]{7,40}", brut), "aucune version en dur dans le compose (elle vit dans versions.env)")
for nom_fichier in ("versions.env", "versions-recette.env"):
    chemin = os.path.join(RACINE, nom_fichier)
    verifier(os.path.exists(chemin), f"{nom_fichier} présent")
    if not os.path.exists(chemin):
        continue
    lignes = [l for l in open(chemin, encoding="utf-8").read().splitlines() if l.strip() and not l.startswith("#")]
    valeurs = dict(l.split("=", 1) for l in lignes if "=" in l)
    verifier(set(valeurs) == {"WISAL_BACKEND_VERSION", "WISAL_FRONT_VERSION", "WISAL_ADMIN_VERSION"} and len(lignes) == 3,
             f"{nom_fichier} : exactement les 3 versions (backend, front, admin)")
    verifier(all(re.fullmatch(r"[0-9a-f]{40}", v) for v in valeurs.values()), f"{nom_fichier} : commits complets (SHA de 40 caractères), jamais une branche")
for mot in ("versions.sh proposer", "versions.sh pr", "versions.sh publier", "versions.sh retour", "WISAL_GITHUB_TOKEN", "bicher20/wisal-deploy"):
    verifier(mot in doc, f"guide : {mot}")

if erreurs:
    print(f"{len(erreurs)} échec(s)")
    sys.exit(1)
print("CONFIG_DOKPLOY_OK")
