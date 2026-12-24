#!/bin/bash
# shellcheck disable=SC2015  # assertions « A && ok || ko » voulues : ko arrête le script
# Test du service « supervision » (Gatus, dokploy/supervision/) avec un vrai démon Docker (CI) :
#   - construction de l'image (versions épinglées par digest) ;
#   - démarrage avec le durcissement du compose : lecture seule, cap_drop ALL, no-new-privileges, utilisateur 65534 ;
#   - sonde de santé du compose (busybox wget /health), 10 sondes chargées (dont /health/ready et l'antivirus), variables ${…} remplacées ;
#   - historique SQLite écrit sur le volume ;
#   - alertes e-mail actives avec un destinataire, ignorées sans destinataire (contrôle négatif).
# Les adresses sondées sont en .invalid : aucune requête ne sort, aucun e-mail n'est envoyé (seuil de 3 échecs à
# 1 minute d'intervalle jamais atteint pendant le test).
# Usage : bash tests/tester-supervision.sh   → SUPERVISION_TEST_OK
set -euo pipefail
ICI="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SUFFIXE="$$"
IMAGE="wisal-supervision:test-$SUFFIXE"
VOL="wisal-supervision-test-$SUFFIXE"
C1="wisal-supervision-test-$SUFFIXE-a"
C2="wisal-supervision-test-$SUFFIXE-b"
ok() { printf '  ok  %s\n' "$*"; }
ko() { printf '  KO  %s\n' "$1" >&2; [ -n "${2:-}" ] && journal; exit 1; }  # 2e argument : afficher les journaux
journal() { for c in "$C1" "$C2"; do docker logs "$c" 2>&1 | tail -n 20 >&2 || true; done; }
nettoyer() {
  docker rm -f "$C1" "$C2" "wisal-supervision-test-$SUFFIXE-c" "wisal-supervision-test-$SUFFIXE-api" >/dev/null 2>&1 || true
  docker network rm "wisal-supervision-test-$SUFFIXE" >/dev/null 2>&1 || true
  docker volume rm -f "$VOL" "$VOL-c" >/dev/null 2>&1 || true
  docker image rm -f "$IMAGE" >/dev/null 2>&1 || true
}
trap nettoyer EXIT

# Poste sans Docker (aucun droit administrateur) : contrôles statiques seulement, et ce qui n'est PAS couvert.
# Repli seulement si la commande docker est absente (ou WISAL_SANS_DOCKER=1) : en CI, un démon en panne reste un échec.
if [[ "${WISAL_SANS_DOCKER:-}" == 1 ]] || ! command -v docker >/dev/null 2>&1; then
  echo "⚠  MODE SANS DOCKER : contrôles statiques seulement (tests/verifier-config.py, partie « supervision »)."
  echo "   Non couvert ici (couvert par la CI avec Docker) : construction de l'image, durcissement à l'exécution, chargement"
  echo "   de config.yaml par Gatus, sonde de santé, historique SQLite, activation des alertes e-mail."
  PY="$(command -v python3 || command -v python)" || { echo "python introuvable" >&2; exit 1; }
  if sortie="$("$PY" "$ICI/verifier-config.py" 2>&1)"; then code=0; else code=$?; fi
  printf '%s\n' "$sortie" | grep -iE 'supervision|MODE SANS DOCKER' || true
  [[ $code == 0 ]] || { echo "verifier-config.py en échec" >&2; exit 1; }
  echo SUPERVISION_STATIQUE_OK
  exit 0
fi
command -v docker >/dev/null 2>&1 && docker info >/dev/null 2>&1 || { echo "démon Docker indisponible : test à lancer en CI" >&2; exit 1; }

echo "Image"
docker build -q -t "$IMAGE" "$ICI/../dokploy/supervision" >/dev/null && ok "image construite (Gatus et busybox épinglés par digest)" || ko "construction de l'image"
grep -qE '^FROM twinproduction/gatus:v[0-9]+\.[0-9]+\.[0-9]+@sha256:[0-9a-f]{64}$' "$ICI/../dokploy/supervision/Dockerfile" && ok "Gatus : version et digest épinglés" || ko "Gatus non épinglé"

# Même durcissement que le service « supervision » de dokploy/docker-compose.yml
lancer() { # $1 conteneur, $2 destinataire des alertes (vide = aucune alerte)
  docker run -d --name "$1" ${RESEAU:+--network "$RESEAU"} --read-only --cap-drop ALL --security-opt no-new-privileges:true --user 65534:65534 \
    --tmpfs /tmp:size=16m,uid=65534,gid=65534 --memory 128m \
    -e SUPERVISION_URL_SITE=https://site.wisal.invalid -e SUPERVISION_URL_ADMIN=https://admin.wisal.invalid \
    -e SUPERVISION_URL_API=https://api.wisal.invalid -e SUPERVISION_URL_MEDIA=https://media.wisal.invalid \
    -e "SUPERVISION_ALERT_EMAIL=$2" -e "SUPERVISION_EMAIL_FROM=Wisal <noreply@mail.wisal.ma>" \
    -e RESEND_API_KEY=re_FACTICE_test -e GATUS_LOG_LEVEL=INFO \
    -v "${VOLUME:-$VOL}:/data" "$IMAGE" >/dev/null
}
sante() { docker exec "$1" /usr/local/bin/busybox wget -q -O /dev/null http://127.0.0.1:8080/health; }
attendre() { # $1 conteneur : santé puis au moins un résultat par sonde
  local _
  for _ in $(seq 1 90); do
    if sante "$1" 2>/dev/null && [ "$(statuts "$1" | python3 -c 'import json,sys; d=json.load(sys.stdin); print(sum(1 for e in d if e.get("results")))' 2>/dev/null)" = 10 ]; then
      return 0
    fi
    sleep 1
  done
  return 1
}
statuts() { docker exec "$1" /usr/local/bin/busybox wget -q -O - http://127.0.0.1:8080/api/v1/endpoints/statuses; }

echo "Démarrage durci, alertes actives"
lancer "$C1" "alertes@exemple.ma"
attendre "$C1" && ok "en bonne santé (/health) et 10 sondes exécutées" || ko "démarrage" x
J="$(statuts "$C1")"
noms="$(python3 -c 'import json,sys; print(" ".join(sorted(e["group"] + "/" + e["name"] for e in json.load(sys.stdin))))' <<<"$J")"
[ "$noms" = "interne/antivirus interne/api-interne interne/api-pret interne/droits interne/openfga interne/worker public/admin public/api public/media public/site" ] && ok "sondes : $noms" || ko "sondes inattendues : $noms" x
for h in site.wisal.invalid admin.wisal.invalid api.wisal.invalid media.wisal.invalid "api:4000"; do
  grep -q "$h" <<<"$J" && ok "variable remplacée : $h sondé" || ko "adresse $h absente des résultats" x
done
# API absente ou muette : jamais de vert par défaut
python3 -c 'import json,sys; d={e["name"]: e["results"][-1]["success"] for e in json.load(sys.stdin)}; sys.exit(1 if d["worker"] or d["droits"] or d["openfga"] or d["api-pret"] or d["antivirus"] else 0)' <<<"$J" \
  && ok "API absente : worker, droits, openfga, api-pret et antivirus rouges" || ko "une sonde reste verte sans API" x
grep -q '[$][{]' <<<"$J" && ko "variable \${…} non remplacée" x || ok "aucune variable \${…} restée telle quelle"
# Journaux lus en entier avant la recherche : avec « set -o pipefail », « docker logs | grep -q » échoue au hasard
# (grep -q s'arrête au premier résultat, docker logs reçoit SIGPIPE, le pipeline vaut 141).
journaux() { docker logs "$1" 2>&1 || true; }
grep -q 'configuredProviders=\[email\]' <<<"$(journaux "$C1")" && ok "alerte e-mail configurée (SMTP Resend)" || ko "fournisseur e-mail non configuré" x
[ "$(docker exec "$C1" /usr/local/bin/busybox id -u)" = 65534 ] && ok "utilisateur non root (65534)" || ko "utilisateur"
docker exec "$C1" /usr/local/bin/busybox touch /essai 2>/dev/null && ko "système de fichiers inscriptible" || ok "système de fichiers en lecture seule"
[ "$(docker exec "$C1" /usr/local/bin/busybox grep -c '^CapEff:[[:space:]]*0*$' /proc/1/status)" = 1 ] && ok "aucune capacité Linux" || ko "capacités présentes"
docker exec "$C1" /usr/local/bin/busybox test -s /data/gatus.db && ok "historique SQLite écrit sur le volume (/data/gatus.db)" || ko "base SQLite absente" x
printf '  info  mémoire au repos : %s\n' "$(docker stats --no-stream --format '{{.MemUsage}}' "$C1")"
docker rm -f "$C1" >/dev/null

echo "Réponses de /health/ready (format de wisal-backend)"
RES="wisal-supervision-test-$SUFFIXE"; C3="$RES-c"; API="$RES-api"
docker network create "$RES" >/dev/null
etats() { # $1 code HTTP, $2 corps → « api-pret worker droits openfga » (vrai ou faux) lus par un Gatus neuf
  docker rm -f "$C3" "$API" >/dev/null 2>&1 || true
  docker run -d --name "$API" --network "$RES" --network-alias api python:3-alpine python3 -c '
import http.server, sys
class H(http.server.BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def do_GET(self):
        self.send_response(int(sys.argv[1])); self.end_headers(); self.wfile.write(sys.argv[2].encode())
http.server.HTTPServer(("", 4000), H).serve_forever()' "$1" "$2" >/dev/null
  docker volume rm -f "$VOL-c" >/dev/null 2>&1 || true; RESEAU="$RES" VOLUME="$VOL-c" lancer "$C3" ""; attendre "$C3" || return 1
  statuts "$C3" | python3 -c 'import json,sys; d={e["name"]: str(e["results"][-1]["success"]) for e in json.load(sys.stdin)}; print(d["api-pret"], d["worker"], d["droits"], d["openfga"])'
}
cas() { # $1 intitulé, $2 attendu, $3 code, $4 corps
  local vu; vu="$(etats "$3" "$4")" || true
  [ "$vu" = "$2" ] && ok "$1 : $vu" || ko "$1 : $vu au lieu de $2" x
}
corps() { # $1 status, puis database redis outbox outbox_echecs worker openfga
  printf '{"status":"%s","checks":{"database":"%s","redis":"%s","outbox":"%s","outbox_echecs":"%s","worker":"%s","openfga":"%s"}}' "$@"
}
cas "tout va bien (api-pret, worker, droits, openfga)" "True True True True" 200 "$(corps ok ok ok ok ok ok ok)"
cas "PostgreSQL coupé" "False True False True" 503 "$(corps degraded ko ok ko ko ok ok)"
cas "Redis coupé" "False False True True" 503 "$(corps degraded ok ko ok ok ko ok)"
cas "OpenFGA coupé, aucun droit en attente" "True True True False" 200 "$(corps ok ok ok ok ok ok ko)"
cas "OpenFGA coupé, droit en attente depuis 5 minutes" "False True True False" 503 "$(corps degraded ok ok en_retard ok ok ko)"
cas "worker arrêté ou bloqué" "True False True True" 200 "$(corps ok ok ok ok ok ko ok)"
cas "message d'outbox en échec définitif" "True True False True" 200 "$(corps ok ok ok ok a_traiter ok ok)"
cas "API sans l'état openfga : rouge, jamais vert par défaut" "True True True False" 200 '{"status":"ok","checks":{"database":"ok","redis":"ok","outbox":"ok","outbox_echecs":"ok","worker":"ok"}}'
docker rm -f "$C3" "$API" >/dev/null

echo "Contrôle négatif : sans destinataire, aucune alerte"
lancer "$C2" ""
attendre "$C2" && ok "redémarre sur le même volume" || ko "redémarrage" x
DEBUT="$(docker inspect -f '{{.State.StartedAt}}' "$C2")"
statuts "$C2" | python3 -c 'import json,sys; d=json.load(sys.stdin); sys.exit(0 if any(r["timestamp"][:19] < sys.argv[1][:19] for e in d for r in e.get("results", [])) else 1)' "$DEBUT" \
  && ok "historique conservé (résultats antérieurs au redémarrage relus dans SQLite)" || ko "historique perdu au redémarrage" x
grep -q 'Ignoring provider=email' <<<"$(journaux "$C2")" && ok "fournisseur e-mail ignoré sans SUPERVISION_ALERT_EMAIL" || ko "alerte e-mail active sans destinataire" x
echo SUPERVISION_TEST_OK
