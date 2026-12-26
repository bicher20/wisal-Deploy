#!/bin/bash
# shellcheck disable=SC2015  # assertions « A && ok || ko » voulues : ko arrête le script
# Test fonctionnel du serveur statique (dokploy/statique/Caddyfile) avec un vrai Caddy 2.10, hors Docker :
# media (en-têtes, zone privée inaccessible), tuiles (Range 206, CORS limité aux origines Wisal, lien current.pmtiles,
# fichiers de travail refusés, méthodes), sonde de santé.
# Avec Docker : l'image est construite et lancée avec le durcissement du compose, et son Caddy sert aux autres contrôles
# si CADDY n'est pas donné (Linux).
# Usage : [CADDY=/chemin/vers/caddy] tests/tester-statique.sh   → STATIQUE_TEST_OK
set -euo pipefail
ICI="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
T="$(mktemp -d)"; PID=""; IMG="wisal-statique:test-$$"; C="wisal-statique-test-$$"; DOCKER=0
if command -v docker >/dev/null 2>&1 && docker info >/dev/null 2>&1; then DOCKER=1; fi
nettoyer() {
  [ -z "$PID" ] || kill "$PID" 2>/dev/null || true
  [ $DOCKER = 0 ] || { docker rm -f "$C" >/dev/null 2>&1 || true; docker image rm -f "$IMG" >/dev/null 2>&1 || true; }
  rm -rf "$T"
}
trap nettoyer EXIT
ok() { printf '  ok  %s\n' "$*"; }
ko() { printf '  KO  %s\n' "$*" >&2; exit 1; }

echo "Image, avec le durcissement du compose (service « statique »)"
if [ $DOCKER = 1 ]; then
  docker build -q -t "$IMG" "$ICI/../dokploy/statique" >/dev/null && ok "image construite, Caddyfile valide" || ko "construction de l'image"
  docker run -d --name "$C" --user 1000:1000 --read-only --cap-drop ALL --security-opt no-new-privileges:true --memory 128m \
    --tmpfs /tmp:size=16m --tmpfs /data:size=16m,uid=1000,gid=1000 --tmpfs /config:size=16m,uid=1000,gid=1000 \
    -e WISAL_DOMAIN=wisal.ma "$IMG" >/dev/null 2>"$T/docker.log" || { cat "$T/docker.log"; ko "le conteneur durci ne démarre pas"; }
  pret=0; for _ in $(seq 1 20); do docker exec "$C" wget -q -O /dev/null http://127.0.0.1:8082/sante 2>/dev/null && { pret=1; break; }; sleep 0.5; done
  [ $pret = 1 ] && ok "Caddy démarre sans root ni capacité, sonde de santé verte" || { docker logs "$C" 2>&1 | tail -n 5; ko "Caddy ne démarre pas sous le durcissement du compose"; }
  [ "$(docker exec "$C" wget -q -O - http://127.0.0.1:8080/sante)" = ok ] && ok "media répond dans le conteneur" || ko "media dans le conteneur"
  if [ -z "${CADDY:-}" ] && [ "$(uname)" = Linux ]; then docker cp -q "$C:/usr/bin/caddy" "$T/caddy"; CADDY="$T/caddy"; fi
else echo "      Docker absent : image non essayée ici (couverte par la CI)"; fi
CADDY="${CADDY:-caddy}"

mkdir -p "$T/storage/public/immo" "$T/storage/private" "$T/maps"
echo "photo" > "$T/storage/public/immo/a.webp"
echo "avif" > "$T/storage/public/immo/a-lg.avif"
mkdir -p "$T/storage/public/cms"; printf 'WEBVTT\n' > "$T/storage/public/cms/v.vtt"; echo "video" > "$T/storage/public/cms/v.mp4"
echo "secret" > "$T/storage/private/cv.pdf"
head -c 4096 /dev/urandom > "$T/maps/morocco-20261201.pmtiles"
ln -s morocco-20261201.pmtiles "$T/maps/current.pmtiles"
echo '{}' > "$T/maps/style.json"; echo x > "$T/maps/travail.tmp"
echo "partiel" > "$T/storage/public/immo/a.webp.tmp-12-1700000000000"
python3 -c "import json; print(json.dumps({'version': 8, 'layers': [{'id': f'couche-{i}', 'type': 'line'} for i in range(200)]}))" > "$T/maps/style-20261201.json"
# Git Bash sous Windows (poste sans Docker ni droits administrateur, caddy.exe portable) : chemins au format C:/…
RT="$T"; if command -v cygpath >/dev/null 2>&1; then RT="$(cygpath -m "$T")"; fi
sed -e "s#/srv/storage/public#$RT/storage/public#" -e "s#/srv/maps#$RT/maps#" \
    -e 's#^:8080 {#:18080 {#' -e 's#^:8081 {#:18081 {#' -e 's#^:8082 {#:18082 {#' \
    "$ICI/../dokploy/statique/Caddyfile" > "$T/Caddyfile"
WISAL_DOMAIN=wisal.ma "$CADDY" validate --config "$T/Caddyfile" --adapter caddyfile >/dev/null 2>&1 && ok "Caddyfile valide" || ko "Caddyfile invalide"
WISAL_DOMAIN=wisal.ma "$CADDY" run --config "$T/Caddyfile" --adapter caddyfile > "$T/caddy.log" 2>&1 & PID=$!
for _ in $(seq 1 30); do curl -s -o /dev/null http://127.0.0.1:18082/sante && break; sleep 0.3; done

code() { curl -s -o /dev/null -w '%{http_code}' "$@"; }
entete() { curl -s -D - -o /dev/null "$@" | tr -d '\r'; }

echo "Média"
[ "$(code http://127.0.0.1:18080/immo/a.webp)" = 200 ] && ok "photo publique 200" || ko "photo publique"
H="$(entete http://127.0.0.1:18080/immo/a.webp)"
grep -qi '^content-security-policy: default-src .none.; img-src .self.; style-src .none.; sandbox' <<<"$H" && ok "CSP sandbox" || ko "CSP"
grep -qi '^cache-control: public, max-age=31536000, immutable' <<<"$H" && ok "cache immuable" || ko "cache"
grep -qi '^server:' <<<"$H" && ko "en-tête Server présent" || ok "pas d'en-tête Server"
[ "$(code --path-as-is http://127.0.0.1:18080/../private/cv.pdf)" = 404 ] && ok "zone privée inaccessible (../)" || ko "zone privée exposée"
[ "$(code http://127.0.0.1:18080/private/cv.pdf)" = 404 ] && ok "zone privée inaccessible (chemin direct)" || ko "zone privée exposée"
[ "$(code -X POST http://127.0.0.1:18080/immo/a.webp)" = 405 ] && ok "POST refusé (405)" || ko "POST accepté"
[ "$(code http://127.0.0.1:18080/immo/a.webp.tmp-12-1700000000000)" = 404 ] && ok "écriture interrompue jamais servie" || ko "fichier .tmp- servi"
H="$(entete -H 'Origin: https://wisal.ma' http://127.0.0.1:18080/cms/v.vtt)"
grep -qi '^access-control-allow-origin: https://wisal.ma' <<<"$H" && ok "sous-titres : CORS pour https://wisal.ma" || ko "CORS sous-titres"
grep -qi '^content-type: text/vtt' <<<"$H" && ok "sous-titres en text/vtt" || ko "type des sous-titres"
H="$(entete -H 'Origin: https://test.wisal.ma' -H 'Range: bytes=0-2' http://127.0.0.1:18080/cms/v.mp4)"
grep -qi '^access-control-allow-origin: https://test.wisal.ma' <<<"$H" && ok "vidéo : CORS pour la recette (https://test.wisal.ma)" || ko "CORS vidéo recette"
grep -qi '^content-type: video/mp4' <<<"$H" && ok "vidéo en video/mp4" || ko "type de la vidéo"
head -n1 <<<"$H" | grep -q ' 206' && ok "vidéo : Range → 206" || ko "Range vidéo"
grep -qi '^access-control-allow-origin: https://admin-test.wisal.ma' <<<"$(entete -H 'Origin: https://admin-test.wisal.ma' http://127.0.0.1:18080/cms/v.vtt)" && ok "sous-titres : CORS pour l'admin de recette" || ko "CORS sous-titres admin recette"
grep -qi '^content-type: image/avif' <<<"$(entete http://127.0.0.1:18080/immo/a-lg.avif)" && ok "variante AVIF en image/avif" || ko "type AVIF"
grep -qi '^access-control-allow-origin' <<<"$(entete -H 'Origin: https://pirate.example' http://127.0.0.1:18080/cms/v.mp4)" && ko "CORS vidéo accordé à une origine tierce" || ok "pas de CORS vidéo pour une origine tierce"
grep -qi '^access-control-allow-origin' <<<"$(entete -H 'Origin: https://wisal.ma' http://127.0.0.1:18080/immo/a.webp)" && ko "CORS sur les photos" || ok "pas de CORS sur les photos"
[ "$(curl -s http://127.0.0.1:18080/sante)" = ok ] && ok "sonde publique media /sante (supervision)" || ko "sonde media /sante"
[ "$(code -X POST http://127.0.0.1:18080/sante)" = 405 ] && ok "sonde media : POST refusé (405)" || ko "sonde media : POST accepté"

echo "Tuiles"
[ "$(code -H 'Range: bytes=0-99' http://127.0.0.1:18081/current.pmtiles)" = 206 ] && ok "Range → 206 via current.pmtiles" || ko "Range"
H="$(entete -H 'Range: bytes=0-99' -H 'Origin: https://wisal.ma' http://127.0.0.1:18081/morocco-20261201.pmtiles)"
grep -qi '^access-control-allow-origin: https://wisal.ma' <<<"$H" && ok "CORS pour https://wisal.ma" || ko "CORS wisal.ma"
grep -qi '^content-type: application/octet-stream' <<<"$H" && ok "type octet-stream" || ko "type pmtiles"
grep -qi '^cache-control: public, max-age=31536000, immutable' <<<"$H" && ok "archive versionnée immuable" || ko "cache archive"
grep -qi '^content-encoding' <<<"$(entete -H 'Accept-Encoding: gzip, zstd' http://127.0.0.1:18081/morocco-20261201.pmtiles)" && ko "compression active" || ok "jamais compressé (Range intact)"
H="$(entete -H 'Origin: https://pirate.example' http://127.0.0.1:18081/style.json)"
grep -qi '^access-control-allow-origin' <<<"$H" && ko "CORS accordé à une origine tierce" || ok "pas de CORS pour une origine tierce"
grep -qi '^cache-control: public, max-age=300' <<<"$H" && ok "style.json cache court"
[ "$(code -X OPTIONS -H 'Origin: https://admin.wisal.ma' http://127.0.0.1:18081/current.pmtiles)" = 204 ] && ok "pré-vérification 204" || ko "preflight"
[ "$(code http://127.0.0.1:18081/travail.tmp)" = 404 ] && ok "fichier de travail 404" || ko "fichier .tmp servi"
[ "$(code -X DELETE http://127.0.0.1:18081/style.json)" = 405 ] && ok "DELETE refusé (405)" || ko "DELETE"
[ "$(code http://127.0.0.1:18081/)" = 404 ] && ok "pas de listage de répertoire" || ko "listage"

H="$(entete -H 'Accept-Encoding: gzip' http://127.0.0.1:18081/style-20261201.json)"
grep -qi '^content-encoding: gzip' <<<"$H" && grep -qi 'immutable' <<<"$H" && ok "style versionné : gzip + immutable" || ko "style JSON non compressé"
grep -qi '^content-encoding: zstd' <<<"$(entete -H 'Accept-Encoding: zstd, gzip' http://127.0.0.1:18081/style-20261201.json)" && ok "zstd si le navigateur l'accepte" || ko "zstd"
grep -qi '^content-encoding' <<<"$(entete -H 'Accept-Encoding: gzip, zstd' http://127.0.0.1:18080/immo/a.webp)" && ko "photo recompressée" || ok "photos jamais recompressées"

echo "Santé"
[ "$(curl -s http://127.0.0.1:18082/sante)" = ok ] && ok "sonde /sante" || ko "sonde"
echo STATIQUE_TEST_OK
