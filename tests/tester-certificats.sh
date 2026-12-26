#!/bin/bash
# shellcheck disable=SC2015,SC2016  # adresses entre apostrophes inversées, telles que Traefik les écrit ; assertions « A && ok || ko » voulues : ko arrête le script
# Certificats HTTPS et routage public, pour de vrai mais sans Internet : un vrai Traefik charge les fichiers dokploy/traefik/*.yml tels
# quels et demande ses certificats à Pebble, l'autorité d'essai de Let's Encrypt (défi HTTP sur le port 80, comme sur le serveur).
# Délivrance pour chaque nom, renouvellement, redémarrage, autorité en panne, redirections, refus, tailles, adresse du visiteur, débit.
# Usage : tests/tester-certificats.sh   → CERTIFICATS_TEST_OK   (Docker, curl, openssl ; environ deux minutes, dont l'attente d'un renouvellement)
set -euo pipefail
ICI="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# Traefik 3.6 : la branche qu'installe Dokploy
TRAEFIK="traefik:v3.6@sha256:31267173a15b4944e797a76ffd9c419707c8d8b32fe5b610f80cd0cfa05f372d"
PEBBLE="ghcr.io/letsencrypt/pebble@sha256:0c81f05db371f436c97fb894bd6d2ab8fc9c8e2ce40f8bef8a8e15941bcd75ef"
NODE="node:22-bookworm-slim"
command -v docker >/dev/null 2>&1 && docker info >/dev/null 2>&1 || { echo "Docker est nécessaire" >&2; exit 2; }
P="wisal-certif-$$"; T="$(mktemp -d)"
nettoyer() {
  docker rm -f "$P-traefik" "$P-pebble" "$P-applis" >/dev/null 2>&1 || true
  docker network rm "$P" >/dev/null 2>&1 || true
  rm -rf "$T"
}
trap nettoyer EXIT
ok() { printf '  ok  %s\n' "$*"; }
ko() { printf '  KO  %s\n' "$*" >&2; docker logs "$P-traefik" 2>&1 | tail -n 8 >&2; exit 1; }

noms="$(sed -n 's/^ *rule: *//p' "$ICI"/../dokploy/traefik/*.yml | grep -oE 'Host\(`[^`]+`\)' | sed 's/^Host(`//;s/`)$//' | sort -u)"
[ "$(wc -w <<<"$noms")" -ge 12 ] || ko "moins de 12 noms trouvés dans dokploy/traefik"
services="$(sed -n 's#.*url: "http://\([a-z-]*\):[0-9]*".*#\1#p' "$ICI"/../dokploy/traefik/*.yml | sort -u)"

echo "Mise en place : Traefik, Pebble et de fausses applications, sur un réseau sans accès au serveur réel"
docker network create "$P" >/dev/null
# Certificats de 15 minutes : Traefik, réglé sur des certificats d'une heure, renouvelle sous 20 minutes restantes et vérifie chaque minute
cat > "$T/pebble.json" <<'J'
{"pebble":{"listenAddress":"0.0.0.0:14000","managementListenAddress":"0.0.0.0:15000","certificate":"test/certs/localhost/cert.pem","privateKey":"test/certs/localhost/key.pem","httpPort":80,"tlsPort":443,"ocspResponderURL":"","externalAccountBindingRequired":false,"retryAfter":{"authz":1,"order":1},"profiles":{"default":{"description":"essai","validityPeriod":900}}}}
J
docker create --name "$P-pebble" --network "$P" --network-alias pebble -e PEBBLE_VA_NOSLEEP=1 -e PEBBLE_WFE_NONCEREJECT=0 -p 127.0.0.1::15000 "$PEBBLE" -config /pebble.json >/dev/null
docker cp -q "$T/pebble.json" "$P-pebble:/pebble.json"
docker cp -q "$P-pebble:/test/certs/pebble.minica.pem" "$T/minica.pem"
docker start "$P-pebble" >/dev/null

# Répond pour toutes les applications : nom de l'hôte, adresse du visiteur vue, taille reçue
cat > "$T/applis.js" <<'J'
const http = require('node:http');
for (const port of [3000, 3200, 4000, 8080, 8081]) http.createServer((q, r) => { let n = 0; q.on('data', (d) => { n += d.length; }); q.on('end', () => { r.setHeader('X-Powered-By', 'essai'); r.end(JSON.stringify({ port, hote: q.headers.host, xff: q.headers['x-forwarded-for'], proto: q.headers['x-forwarded-proto'], chemin: q.url, recu: n }) + '\n'); }); }).listen(port);
J
alias=(); for s in $services; do alias+=(--network-alias "$s"); done
docker create --name "$P-applis" --network "$P" "${alias[@]}" "$NODE" node /applis.js >/dev/null
docker cp -q "$T/applis.js" "$P-applis:/applis.js"; docker start "$P-applis" >/dev/null

# Points d'entrée et résolveur comme ceux de Dokploy (entrées « web » et « websecure », « letsencrypt », défi HTTP)
cat > "$T/traefik.yml" <<'J'
entryPoints: { web: { address: ":80" }, websecure: { address: ":443" } }
providers: { file: { directory: /dynamic, watch: true } }
log: { level: INFO }
certificatesResolvers:
  letsencrypt:
    acme: { email: essai@wisal.test, storage: /acme/acme.json, caServer: "https://pebble:14000/dir", certificatesDuration: 1, httpChallenge: { entryPoint: web } }
J
alias=(); for n in $noms; do alias+=(--network-alias "$n"); done
docker create --name "$P-traefik" --network "$P" "${alias[@]}" -e LEGO_CA_CERTIFICATES=/minica.pem -v /acme -p 127.0.0.1::80 -p 127.0.0.1::443 "$TRAEFIK" --configFile=/traefik.yml >/dev/null
docker cp -q "$T/traefik.yml" "$P-traefik:/traefik.yml"; docker cp -q "$T/minica.pem" "$P-traefik:/minica.pem"
mkdir "$T/dynamic"; cp "$ICI"/../dokploy/traefik/*.yml "$T/dynamic/"; docker cp -q "$T/dynamic" "$P-traefik:/dynamic"
docker start "$P-traefik" >/dev/null
port() { docker port "$1" "$2" | head -1 | sed 's/.*://'; }
ports() { H="$(port "$P-traefik" 80)"; S="$(port "$P-traefik" 443)"; }
ports; G="$(port "$P-pebble" 15000)"
for _ in $(seq 1 30); do curl -fsSk "https://127.0.0.1:$G/roots/0" -o "$T/racine.pem" 2>/dev/null && break; sleep 0.5; done
[ -s "$T/racine.pem" ] || ko "Pebble ne répond pas"

# Certificat contrôlé contre l'autorité d'essai, jamais « -k » : un certificat par défaut de Traefik échoue
c() { local hote=$1 chemin=$2; shift 2; curl -sS -m 60 --cacert "$T/racine.pem" --connect-to "$hote:443:127.0.0.1:$S" --connect-to "$hote:80:127.0.0.1:$H" "$@" "https://$hote$chemin"; }
code() { c "$@" -o /dev/null -w '%{http_code}' 2>/dev/null || true; }
serie() { { openssl s_client -connect "127.0.0.1:$S" -servername "$1" </dev/null 2>/dev/null | openssl x509 -noout -serial 2>/dev/null; } || true; }

echo "Certificats"
for n in $noms; do
  fait=0; for _ in $(seq 1 60); do [ "$(code "$n" /)" != 000 ] && [ -n "$(code "$n" /)" ] && { fait=1; break; }; sleep 1; done
  [ $fait = 1 ] || ko "aucun certificat valide pour $n"
done; ok "un certificat valide pour chacun des $(wc -w <<<"$noms" | tr -d ' ') noms, production et recette"
curl -sS -m 10 --cacert "$T/racine.pem" --connect-to "inconnu.wisal.ma:443:127.0.0.1:$S" https://inconnu.wisal.ma/ >/dev/null 2>&1 && ko "un nom inconnu a reçu un certificat valide" || ok "nom inconnu : aucun certificat"
avant="$(serie api.wisal.ma)"; [ -n "$avant" ] || ko "numéro de série illisible"

echo "Redirections, refus et en-têtes"
r="$(curl -sS -o /dev/null -w '%{http_code} %{redirect_url}' -H 'Host: wisal.ma' "http://127.0.0.1:$H/immo?ville=Rabat")"
[ "$r" = "301 https://wisal.ma/immo?ville=Rabat" ] || [ "$r" = "308 https://wisal.ma/immo?ville=Rabat" ] && ok "HTTP vers HTTPS, adresse gardée" || ko "HTTP vers HTTPS : $r"
[ "$(c www.wisal.ma /immo -o /dev/null -w '%{redirect_url}')" = https://wisal.ma/immo ] && ok "www vers le domaine nu" || ko "www"
grep -q '"port":3000' <<<"$(c wisal.ma /)" && grep -q '"port":4000' <<<"$(c api.wisal.ma /health/live)" && grep -q '"port":3200' <<<"$(c admin.wisal.ma /)" && grep -q '"port":8080' <<<"$(c media.wisal.ma /a.webp)" && ok "site, API, admin et photos : chacun son application" || ko "aiguillage"
[ "$(code wisal.ma /api/revalidate)$(code wisal.ma /api/revalidate/x)" = 403403 ] && ok "renouvellement du cache refusé depuis Internet" || ko "/api/revalidate ouvert"
[ "$(code stats.wisal.ma /)$(code stats.wisal.ma /api/send)" = 403403 ] && ok "statistiques refusées hors de Cloudflare" || ko "stats ouvert"
e="$(c wisal.ma / -D - -o /dev/null | tr -d '\r')"
grep -qi '^strict-transport-security: max-age=31536000; includeSubDomains' <<<"$e" && grep -qi '^x-content-type-options: nosniff' <<<"$e" && ! grep -qi '^x-powered-by' <<<"$e" && ok "HSTS, nosniff, technologie masquée" || ko "en-têtes : $e"
grep -qi '^x-robots-tag: noindex' <<<"$(c admin.wisal.ma / -D - -o /dev/null)" && ok "admin jamais indexé" || ko "admin indexable"
x="$(c api.wisal.ma / -H 'X-Forwarded-For: 6.6.6.6')"
grep -q '"proto":"https"' <<<"$x" && ! grep -q '6\.6\.6\.6' <<<"$x" && ok "adresse du visiteur : celle de la connexion, jamais celle qu'il annonce" || ko "X-Forwarded-For accepté du visiteur : $x"

echo "Envois"
head -c 104857600 /dev/zero > "$T/100"; head -c 120586240 /dev/zero > "$T/115"
grep -q '"recu":104857600' <<<"$(c api.wisal.ma /envoi -X POST -H 'Expect:' --data-binary "@$T/100")" && ok "100 Mo : reçus en entier" || ko "envoi de 100 Mo"
[ "$(code api.wisal.ma /envoi -X POST -H 'Expect:' --data-binary "@$T/115")" = 413 ] && ok "115 Mo : refusés (413)" || ko "envoi de 115 Mo accepté"

echo "Débit"
curl -s --parallel --parallel-max 60 --cacert "$T/racine.pem" --connect-to "wisal.ma:443:127.0.0.1:$S" -o /dev/null -w '%{http_code}\n' "https://wisal.ma/?n=[1-600]" > "$T/debit" 2>/dev/null || true
trop="$(grep -c 429 "$T/debit" || true)"; passe="$(grep -c 200 "$T/debit" || true)"
[ "$trop" -gt 0 ] && [ "$passe" -ge 150 ] && ok "600 requêtes d'un coup : $passe servies, $trop refusées (429)" || ko "débit : $passe servies, $trop refusées"
sleep 3; [ "$(code wisal.ma /)" = 200 ] && ok "le visiteur retrouve le site aussitôt après" || ko "toujours bloqué"

echo "Renouvellement, puis autorité en panne"
apres="$avant"; for _ in $(seq 1 100); do apres="$(serie api.wisal.ma)"; [ -n "$apres" ] && [ "$apres" != "$avant" ] && break; sleep 1.5; done
[ "$apres" != "$avant" ] && [ "$(code api.wisal.ma /)" = 200 ] && ok "renouvelé tout seul, sans redémarrage" || ko "aucun renouvellement en 150 s"
docker stop -t 2 "$P-pebble" >/dev/null; docker restart -t 5 "$P-traefik" >/dev/null; ports
for _ in $(seq 1 30); do [ "$(code api.wisal.ma /)" = 200 ] && break; sleep 0.5; done
rate=""; for n in $noms; do [ "$(code "$n" /)" != 000 ] || rate="$rate $n"; done
[ -z "$rate" ] && ok "Traefik redémarré, autorité injoignable : les certificats gardés servent encore" || ko "certificats perdus :$rate"
echo CERTIFICATS_TEST_OK
