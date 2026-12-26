#!/bin/bash
# shellcheck disable=SC2015  # assertions « A && ok || ko » voulues : ko arrête le script
# Test de bout en bout des sauvegardes incrémentales (dokploy/sauvegarde/, restic) et de la restauration, hors
# Docker : vraie base PostgreSQL locale, vrai restic (même version que l'image : RESTIC_BIN ou restic du PATH),
# netcup Storage Space simulé par un dossier.
# Couvre : sauvegarde, incrémental (la 2e sauvegarde ne stocke que la différence), restauration exacte sur base vierge,
# exclusions, mauvais mot de passe refusé, rotation GFS, vérification hebdomadaire (dont corruption détectée), refus de
# configuration, santé ; sauvegarde tuée en route (kill -9) qui ne bloque pas la suivante, alerte refusée consignée, contrôle
# externe ; restauration par wisal-restauration sur une base déjà migrée plus loin (clés étrangères, PostGIS si disponible),
# rôle d'Umami, dépôt en lecture seule, refus tant que les services sont connectés ; avec Docker (CI) : image du service et
# commande « docker run » du guide.
# Prérequis : PostgreSQL 16 joignable (PGHOST, défaut /tmp ; utilisateur postgres), pg_dump 16, restic ≥ 0.17.
# Usage : tests/tester-sauvegarde.sh   → affiche SAUVEGARDE_TEST_OK si tout passe
set -euo pipefail
ICI="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="$ICI/../dokploy/sauvegarde/sauvegarde.sh"
SANTE="$ICI/../dokploy/sauvegarde/sante.sh"
PLANIF="$ICI/../dokploy/sauvegarde/planificateur.sh"
RESTAURER="$ICI/../dokploy/sauvegarde/restaurer.sh"
export PGHOST="${PGHOST:-/tmp}" PGUSER="${PGUSER:-postgres}"
T="$(mktemp -d)"
bases_de_test() { psql -At -d postgres -c "select datname from pg_database where datname ~ '^dokt_'"; }
nettoyer() {
  if [ -n "${IMG:-}" ]; then
    docker rm -f -v "wisal-sauv-test-$$-verrou" >/dev/null 2>&1 || true
    for v in fichiers sauvegardes externe; do docker volume rm -f "wisal-sauv-test-$$-$v" >/dev/null 2>&1 || true; done
    docker image rm -f "$IMG" >/dev/null 2>&1 || true
  fi
  [ -z "${PID_HTTP:-}" ] || kill "$PID_HTTP" 2>/dev/null || true
  [ -z "${PID_S3:-}" ] || kill "$PID_S3" 2>/dev/null || true
  chmod -R u+w "$T" 2>/dev/null || true; rm -rf "$T"
  for b in $(bases_de_test); do dropdb --if-exists --force "$b" >/dev/null 2>&1 || true; done
  psql -q -d postgres -c 'drop role if exists dokt_um' >/dev/null 2>&1 || true
}
trap nettoyer EXIT
ok() { printf '  ok  %s\n' "$*"; }
ko() { printf '  KO  %s\n' "$*" >&2; exit 1; }
mkdir -p "$T/bin"
if [ -n "${RESTIC_BIN:-}" ]; then ln -s "$RESTIC_BIN" "$T/bin/restic"; fi
export PATH="$T/bin:$PATH"
command -v restic >/dev/null || ko "restic introuvable (RESTIC_BIN ou PATH)"
echo "restic : $(restic version | cut -d' ' -f1-2)"

# --- Jeu de données : 2 bases, des photos (3 Mo), un document privé, et ce qui ne doit PAS être sauvegardé
for b in dokt_wisal dokt_openfga dokt_restaure; do dropdb --if-exists "$b" >/dev/null 2>&1 || true; done
createdb dokt_wisal; createdb dokt_openfga
psql -q -d dokt_wisal -c "create table annonces(id int primary key, titre text, cree timestamptz default now()); insert into annonces(id, titre) select g, 'annonce '||g from generate_series(1,5000) g;"
psql -q -d dokt_openfga -c "create table tuple(o text, r text, u text); insert into tuple select 'doc:'||g,'viewer','user:'||g from generate_series(1,50) g;"
S="$T/donnees/storage"
mkdir -p "$S/public/immo" "$S/private/finance" "$T/sauvegardes" "$T/externe"
for i in $(seq 1 15); do head -c 200000 /dev/urandom > "$S/public/immo/photo-$i-lg.webp"; done
head -c 20000 /dev/urandom > "$S/public/immo/photo-1-sm.webp"
echo "partiel" > "$S/public/immo/photo-2-lg.webp.tmp-12-1700000000000"
mkdir -p "$S/quarantaine/2026-12-01/private/finance"
echo "orphelin" > "$S/quarantaine/2026-12-01/private/finance/vieux.pdf"
echo "bilan confidentiel du cabinet" > "$S/private/finance/bilan.pdf"
chmod 640 "$S/private/finance/bilan.pdf"
touch "$T/externe/.wisal-externe"
MDP="$(head -c 32 /dev/urandom | base64 | tr -d '/+=' | head -c 40)"
# Contrôle hebdomadaire réglé sur un autre jour qu'aujourd'hui : il n'est lancé qu'à la demande (--verifier)
AUTRE_JOUR=$(( $(date -u +%u) % 7 + 1 ))
COMMUN=(env SAUVEGARDE_RACINE="$T/sauvegardes" SAUVEGARDE_STOCKAGE="$S" SAUVEGARDE_EXTERNE="$T/externe"
  SAUVEGARDE_BASES="dokt_wisal dokt_openfga" BACKUP_CHECK_WEEKDAY="$AUTRE_JOUR")
DEPOT="$T/externe/wisal-restic"
taille() { du -sb "$1" | cut -f1; }
r() { RESTIC_PASSWORD="$MDP" restic -r "$DEPOT" "$@"; }

echo "1. Première sauvegarde (netcup Storage Space simulé)"
"${COMMUN[@]}" BACKUP_RESTIC_PASSWORD="$MDP" "$SCRIPT" > "$T/sortie1.log" 2>&1 || { cat "$T/sortie1.log"; ko "sauvegarde en échec"; }
[ -f "$DEPOT/config" ] && ok "dépôt restic créé sur le stockage externe" || ko "dépôt absent"
[ "$(r snapshots --json | grep -o '"short_id"' | wc -l)" -eq 1 ] && ok "1 photographie" || ko "nombre de photographies"
grep -rq 'bilan confidentiel' "$DEPOT" && ko "contenu lisible en clair dans le dépôt" || ok "contenu illisible sans le mot de passe (chiffré)"
grep -q "$MDP" "$T/sortie1.log" "$T/sauvegardes/journal.log" && ko "mot de passe affiché" || ok "mot de passe jamais affiché"
[ -z "$(find "$T/sauvegardes" -name '*.dump')" ] && ok "aucun vidage en clair laissé sur le serveur" || ko "vidage en clair restant"
[ -s "$T/sauvegardes/.derniere-reussite" ] && ok "témoin de réussite écrit"
grep -q "relecture des bases depuis le dépôt : OK" "$T/sauvegardes/journal.log" && ok "journal clair (relecture quotidienne des bases)" || ko "journal"
[ -z "$(find "$DEPOT" -perm /077 -type f)" ] && ok "fichiers du dépôt en 600" || ko "droits du dépôt trop ouverts"
r ls latest > "$T/liste1"
grep -q 'photo-1-sm.webp\|\.tmp-\|quarantaine' "$T/liste1" && ko "fichiers régénérables sauvegardés" || ok "vignettes, temporaires et quarantaine exclus"
grep -q '/private/finance/bilan.pdf$' "$T/liste1" && grep -q '/bases/dokt_wisal.dump$' "$T/liste1" && ok "documents et vidages présents"
T1=$(taille "$DEPOT")

echo "2. Incrémental : 2e sauvegarde après modification"
head -c 150000 /dev/urandom > "$S/public/immo/photo-nouvelle-lg.webp"
psql -q -d dokt_wisal -c "update annonces set titre = titre || ' (modifiée)' where id <= 20; insert into annonces(id, titre) values (5001, 'nouvelle');"
"${COMMUN[@]}" BACKUP_RESTIC_PASSWORD="$MDP" "$SCRIPT" > "$T/sortie2.log" 2>&1 || { cat "$T/sortie2.log"; ko "2e sauvegarde"; }
T2=$(taille "$DEPOT"); AJOUT=$((T2 - T1))
echo "      dépôt : $T1 o puis $T2 o (+$AJOUT o ; données sources ≈ $(taille "$S") o)"
[ "$AJOUT" -lt $((150000 + 300000)) ] && ok "seule la différence est stockée (+$AJOUT o pour 150 ko de photo nouvelle)" || ko "2e sauvegarde trop grosse : $AJOUT o"
[ "$AJOUT" -gt 140000 ] && ok "la nouvelle photo est bien stockée" || ko "nouvelle photo absente"
grep -q 'Added to the repository' "$T/sauvegardes/journal.log" && ok "volume ajouté consigné au journal"

echo "3. Restauration sur base vierge (procédure de docs/09)"
createdb dokt_restaure
r dump latest "$T/sauvegardes/bases/dokt_wisal.dump" | pg_restore -d dokt_restaure --no-owner
diff <(psql -Atd dokt_wisal -c 'select * from annonces order by id') <(psql -Atd dokt_restaure -c 'select * from annonces order by id') >/dev/null \
  && ok "base restaurée à l'identique (5 001 annonces, modifications comprises)" || ko "restauration base"
mkdir -p "$T/restaure"
r restore latest --target "$T/restaure" --include "$S" >/dev/null
diff -r -x '*-sm.webp' -x '*.tmp-*' -x quarantaine "$S" "$T/restaure$S" && ok "fichiers restaurés à l'identique" || ko "restauration fichiers"
[ "$(stat -c %a "$T/restaure$S/private/finance/bilan.pdf")" = 640 ] && ok "droits des fichiers conservés"
r dump latest "$T/sauvegardes/bases/dokt_openfga.dump" | pg_restore -f /dev/null && ok "vidage OpenFGA lisible"
PREMIER=$(r snapshots --json | grep -o '"short_id":"[0-9a-f]*"' | head -1 | cut -d'"' -f4)
grep -q 'annonce 1	' < <(r dump "$PREMIER" "$T/sauvegardes/bases/dokt_wisal.dump" | pg_restore -f -) && ok "photographie précédente restaurable (état d'avant modification)"

echo "4. Mauvais mot de passe"
set +e
RESTIC_PASSWORD="mauvais-mot-de-passe-de-test-123456" restic -r "$DEPOT" snapshots >/dev/null 2>&1; [ $? -eq 12 ] && ok "lecture refusée avec un mauvais mot de passe" || ko "mauvais mot de passe accepté"
"${COMMUN[@]}" BACKUP_RESTIC_PASSWORD="mauvais-mot-de-passe-de-test-123456" "$SCRIPT" > "$T/sortie4.log" 2>&1; R=$?
[ $R -eq 1 ] && grep -q 'mot de passe refusé' "$T/sortie4.log" && ok "sauvegarde refusée (pas de nouveau dépôt écrasant l'ancien)" || ko "mauvais mot de passe : code $R"
[ "$(r snapshots --json | grep -o '"short_id"' | wc -l)" -eq 2 ] && ok "dépôt intact"
set -e

echo "5. Rotation GFS"
# 70 jours d'historique simulé (une photographie par jour, la plus récente hier)
for j in $(seq 70 -1 1); do
  r backup --host wisal --tag nocturne --time "$(date -u -d "-$j day" '+%Y-%m-%d 03:30:00')" "$S/private" >/dev/null
done
"${COMMUN[@]}" BACKUP_RESTIC_PASSWORD="$MDP" "$SCRIPT" > "$T/sortie5.log" 2>&1 || { cat "$T/sortie5.log"; ko "sauvegarde avec rotation"; }
DATES=$(r snapshots --json | grep -o '"time":"[0-9-]*' | cut -d'"' -f4 | sort -u)
N=$(echo "$DATES" | wc -l)
[ "$N" -le 17 ] && [ "$N" -ge 11 ] && ok "rotation 7/4/6 : $N photographies gardées sur 72" || ko "rotation : $N"
[ "$(echo "$DATES" | tail -7 | head -1)" = "$(date -u -d '-6 day' +%F)" ] && ok "7 quotidiennes consécutives" || ko "quotidiennes"
[ "$(echo "$DATES" | head -1)" \< "$(date -u -d '-45 day' +%F)" ] && ok "mensuelles conservées (plus ancienne : $(echo "$DATES" | head -1))" || ko "mensuelles"
"${COMMUN[@]}" BACKUP_RESTIC_PASSWORD="$MDP" BACKUP_KEEP_DAILY=2 BACKUP_KEEP_WEEKLY=0 BACKUP_KEEP_MONTHLY=0 "$SCRIPT" > "$T/sortie5b.log" 2>&1 || ko "rotation réglée"
[ "$(r snapshots --json | grep -o '"short_id"' | wc -l)" -eq 2 ] && ok "rotation réglable par variables (2/0/0 → 2)" || ko "rotation réglable"
r check >/dev/null 2>&1 && ok "dépôt cohérent après prune"

echo "6. Vérification hebdomadaire"
grep -q "vérification d'intégrité" "$T/sortie5.log" && ko "contrôle lancé un autre jour que BACKUP_CHECK_WEEKDAY" || ok "pas de contrôle complet les autres jours"
echo "cv" > "$S/private/cv nom é.pdf"; ATTENDUS=$(find "$S" -type f ! -name '*-sm.webp' ! -name '*.tmp-*' ! -path "$S/quarantaine/*" | wc -l)
"${COMMUN[@]}" BACKUP_RESTIC_PASSWORD="$MDP" BACKUP_CHECK_SUBSET=100% BACKUP_SAMPLE_FILES=1000 "$SCRIPT" --verifier > "$T/sortie6.log" 2>&1 || { cat "$T/sortie6.log"; ko "vérification"; }
grep -q "vérification d'intégrité : OK ([1-9][0-9]* fichier(s) restauré(s) à l'identique)" "$T/sortie6.log" && ok "check + restauration test d'un échantillon" || ko "échantillon"
grep -q "vérification d'intégrité : OK ($ATTENDUS fichier" "$T/sortie6.log" && ok "tous les fichiers comparés, nom avec espace compris" || ko "fichier ignoré par le contrôle ($ATTENDUS attendus)"
rm -f "$S/private/cv nom é.pdf"
[ -s "$T/sauvegardes/.derniere-verification" ] && ok "témoin de vérification écrit"
# Corruption d'un fichier de données du dépôt : la vérification doit échouer
PACK=$(find "$DEPOT/data" -type f -size +100k | head -1)
chmod u+w "$PACK"  # restic range ses fichiers en lecture seule (400) sous Linux
printf 'X' | dd of="$PACK" bs=1 seek=5000 conv=notrunc status=none
rm -f "$T/sauvegardes/.derniere-reussite"
set +e
"${COMMUN[@]}" BACKUP_RESTIC_PASSWORD="$MDP" BACKUP_CHECK_SUBSET=100% "$SCRIPT" --verifier > "$T/sortie6b.log" 2>&1; R=$?
set -e
[ $R -eq 1 ] && ok "corruption du dépôt détectée (code 1)" || ko "corruption non détectée (code $R)"
[ ! -e "$T/sauvegardes/.derniere-reussite" ] && ok "pas de témoin de réussite si la vérification échoue"
rm -rf "$DEPOT"

# « df » remplacé : occupations choisies ($T/disque/serveur et $T/disque/externe), quel que soit le disque de cette machine
mkdir -p "$T/disque"
cat > "$T/disque/df" <<'DF'
#!/bin/sh
for d; do :; done   # dernier argument : le dossier mesuré
n=serveur; case "$d" in */externe) n=externe ;; esac
v=$(cat "${0%/*}/$n"); [ "$v" = panne ] && exit 1
printf 'Filesystem 1024-blocks Used Available Capacity Mounted on\nnas:/mon partage 1000 1 1 %s%% %s\n' "$v" "$d"
DF
chmod +x "$T/disque/df"; echo 50 > "$T/disque/serveur"; echo 50 > "$T/disque/externe"

echo "7. Refus et cas d'erreur"
set +e
"${COMMUN[@]}" BACKUP_RESTIC_PASSWORD= "$SCRIPT" >/dev/null 2>&1; [ $? -eq 1 ] && ok "refus sans mot de passe" || ko "devait refuser sans mot de passe"
"${COMMUN[@]}" BACKUP_RESTIC_PASSWORD=court "$SCRIPT" >/dev/null 2>&1; [ $? -eq 1 ] && ok "refus d'un mot de passe court" || ko "mot de passe court accepté"
"${COMMUN[@]}" BACKUP_RESTIC_PASSWORD=FACTICE_mot_de_passe_de_depot_restic "$SCRIPT" >/dev/null 2>&1; [ $? -eq 1 ] && ok "refus de la valeur d'exemple" || ko "valeur d'exemple acceptée"
"${COMMUN[@]}" BACKUP_RESTIC_PASSWORD="$MDP" BACKUP_KEEP_DAILY=sept "$SCRIPT" >/dev/null 2>&1; [ $? -eq 1 ] && ok "rotation invalide refusée" || ko "rotation invalide acceptée"
[ ! -d "$DEPOT" ] && ok "rien d'écrit après un refus"
rm -f "$T/externe/.wisal-externe" "$T/sauvegardes/.derniere-reussite"
# Sans copie externe et disque presque plein : une première copie locale pourrait arrêter PostgreSQL (G7)
echo 90 > "$T/disque/serveur"; "${COMMUN[@]}" BACKUP_RESTIC_PASSWORD="$MDP" PATH="$T/disque:$PATH" "$SCRIPT" > "$T/sortie7.log" 2>&1; R=$?
[ $R -eq 1 ] && [ ! -e "$T/sauvegardes/depot-local" ] && [ ! -d "$T/sauvegardes/bases" ] && grep -q 'sauvegarde locale refusée' "$T/sortie7.log" && ok "sans destination externe, disque à 90 % : aucune copie locale, code 1" || { cat "$T/sortie7.log"; ko "copie locale sur un disque plein (code $R)"; }
echo 89 > "$T/disque/serveur"
"${COMMUN[@]}" BACKUP_RESTIC_PASSWORD="$MDP" PATH="$T/disque:$PATH" "$SCRIPT" >/dev/null 2>&1; [ $? -eq 3 ] && ok "code 3 sans destination externe" || ko "devait signaler l'absence de copie externe"
[ -f "$T/sauvegardes/depot-local/config" ] && [ ! -e "$T/sauvegardes/.derniere-reussite" ] && ok "dépôt de secours local, pas de témoin de réussite"
"${COMMUN[@]}" BACKUP_RESTIC_PASSWORD="$MDP" SAUVEGARDE_BASES="dokt_inexistante" "$SCRIPT" >/dev/null 2>&1; [ $? -eq 1 ] && ok "échec si la base est introuvable" || ko "échec non détecté"
[ ! -d "$T/sauvegardes/bases" ] && ( flock -n 9 ) 9>>"$T/sauvegardes/.verrou-sauvegarde" && ok "verrou libéré et vidages effacés après échec" || ko "verrou ou vidage resté"
BACKUP_TIME_UTC=25h "$PLANIF" >/dev/null 2>&1; [ $? -eq 2 ] && ok "heure de planification invalide refusée" || ko "heure invalide acceptée"
set -e

echo "8. Santé (healthcheck)"
mkdir -p "$T/sante"
sed -e "s#/sauvegardes/#$T/sante/#" -e "s#/tmp/.demarrage#$T/sante/.demarrage#" "$SANTE" > "$T/sante.sh"
date -u +%s > "$T/sante/.derniere-reussite"; bash "$T/sante.sh" && ok "sain après une réussite récente"
echo $(( $(date -u +%s) - 100000 )) > "$T/sante/.derniere-reussite"
if bash "$T/sante.sh" 2>/dev/null; then ko "aurait dû être malade (> 26 h)"; else ok "malade si dernière réussite > 26 h"; fi

echo "9. Sauvegarde interrompue, alertes et contrôle externe"
cat > "$T/faux-resend.py" <<'PY'
import http.server, sys
class H(http.server.BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def repondre(self):
        self.rfile.read(int(self.headers.get("Content-Length", 0) or 0))
        open(sys.argv[2], "a").write(self.path + "\n")
        self.send_response(int(self.path.rsplit("/", 1)[1])); self.end_headers()
    do_GET = do_POST = repondre
http.server.HTTPServer(("127.0.0.1", int(sys.argv[1])), H).serve_forever()
PY
PORT=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1])')
: > "$T/appels"; python3 "$T/faux-resend.py" "$PORT" "$T/appels" & PID_HTTP=$!
for _ in 1 2 3 4 5 6 7 8 9 10; do (exec 3<>"/dev/tcp/127.0.0.1/$PORT") 2>/dev/null && break; sleep 0.3; done
touch "$T/externe/.wisal-externe"
printf '#!/bin/sh\necho "$*" >> "%s/arguments-curl"\nexec "%s" "$@"\n' "$T" "$(command -v curl)" > "$T/bin/curl"; chmod +x "$T/bin/curl"
AVIS=(BACKUP_RESTIC_PASSWORD="$MDP" BACKUP_ALERT_EMAIL=alertes@exemple.ma RESEND_API_KEY=re_FACTICE_test_alerte)
mkdir -p "$T/lent"; printf '#!/bin/sh\nsleep 60\n' > "$T/lent/pg_dump"; chmod +x "$T/lent/pg_dump"
: > "$T/sauvegardes/journal.log"
set -m; PATH="$T/lent:$PATH" "${COMMUN[@]}" BACKUP_RESTIC_PASSWORD="$MDP" "$SCRIPT" >/dev/null 2>&1 & TUEE=$!; set +m
for _ in $(seq 1 40); do grep -q 'vidage de la base' "$T/sauvegardes/journal.log" && break; sleep 0.5; done
set +e
"${COMMUN[@]}" "${AVIS[@]}" SAUVEGARDE_URL_ALERTE="http://127.0.0.1:$PORT/429" "$SCRIPT" > "$T/sortie9.log" 2>&1; R=$?
[ $R -eq 1 ] && grep -q 'déjà en cours' "$T/sortie9.log" && ok "deuxième sauvegarde simultanée refusée" || ko "deux sauvegardes simultanées (code $R)"
grep -q '^/429$' "$T/appels" && grep -q 'alerte e-mail non envoyée (réponse HTTP 429' "$T/sauvegardes/journal.log" && ok "alerte refusée par Resend (429) consignée au journal" || ko "refus de l'alerte invisible"
grep -q 're_FACTICE_test_alerte' "$T/sauvegardes/journal.log" "$T/sortie9.log" && ko "clé affichée" || ok "clé d'envoi jamais affichée"
kill -9 -- "-$TUEE"; wait "$TUEE" 2>/dev/null
mkdir -p "$T/sauvegardes/.verrou"   # verrou de l'ancienne version, resté après un arrêt brutal
"${COMMUN[@]}" "${AVIS[@]}" BACKUP_PING_URL="http://127.0.0.1:$PORT/battement/200" "$SCRIPT" > "$T/sortie9b.log" 2>&1; R=$?
[ $R -eq 0 ] || { cat "$T/sortie9b.log"; ko "sauvegarde bloquée après un arrêt brutal (code $R)"; }
ok "après kill -9, et avec l'ancien verrou en place, la sauvegarde suivante réussit"
[ "$(grep -c '^/battement/200$' "$T/appels")" = 1 ] && ! grep -q "$PORT/battement" "$T/sauvegardes/journal.log" && ok "contrôle externe appelé une fois après la réussite, adresse absente du journal" || ko "contrôle externe"
"${COMMUN[@]}" "${AVIS[@]}" BACKUP_PING_URL="http://127.0.0.1:$PORT/battement/200" BACKUP_S3_BUCKET=incomplet SAUVEGARDE_URL_ALERTE="http://127.0.0.1:$PORT/200" "$SCRIPT" > "$T/sortie9c.log" 2>&1; R=$?
[ $R -eq 1 ] && grep -q 'alerte e-mail envoyée (destination S3 mal réglée)' "$T/sortie9c.log" && [ "$(grep -c '^/battement/200$' "$T/appels")" = 1 ] && ok "S3 incomplet : échec, alerte envoyée, contrôle externe non appelé" || ko "S3 incomplet (code $R)"
grep -q . "$T/arguments-curl" && ! grep -q 're_FACTICE_test_alerte\|/battement/' "$T/arguments-curl" && ok "clé d'envoi et adresse du contrôle externe absentes des arguments de curl" || { cat "$T/arguments-curl"; ko "secret visible dans la liste des processus"; }
"${COMMUN[@]}" "${AVIS[@]}" SAUVEGARDE_BASES=dokt_inexistante SAUVEGARDE_URL_ALERTE="http://127.0.0.1:1/injoignable" "$SCRIPT" > "$T/sortie9d.log" 2>&1; R=$?
[ $R -eq 1 ] && grep -q 'alerte e-mail non envoyée (réponse HTTP 000' "$T/sortie9d.log" && ok "Resend injoignable : échec consigné" || ko "Resend injoignable (code $R)"
set -e

echo "9 ter. Fichier illisible, une destination sur deux en panne"
if [ "$(id -u)" = 0 ]; then echo "      en root, tout fichier est lisible : essai du fichier illisible non lancé (couvert par la CI)"
else
  AVANT_ID=$(r snapshots --json --tag nocturne | grep -o '"short_id":"[0-9a-f]*"' | tail -n 1)
  echo "contrat signé" > "$S/private/finance/illisible.pdf"; chmod 000 "$S/private/finance/illisible.pdf"
  R=0; "${COMMUN[@]}" BACKUP_RESTIC_PASSWORD="$MDP" "$SCRIPT" > "$T/sortie9e.log" 2>&1 || R=$?
  [ $R -eq 1 ] && grep -q 'illisible.pdf' "$T/sortie9e.log" && ok "fichier illisible : échec, fichier nommé" || { cat "$T/sortie9e.log"; ko "fichier illisible (code $R)"; }
  [ "$(r snapshots --json --tag nocturne | grep -o '"short_id":"[0-9a-f]*"' | tail -n 1)" = "$AVANT_ID" ] && [ "$(r snapshots --json --tag incomplete | grep -o '"short_id"' | wc -l)" -eq 1 ] \
    && ok "photographie gardée à part (« incomplete »), « latest » reste la dernière bonne" || { r snapshots; ko "photographie incomplète prise pour une bonne"; }
  "${COMMUN[@]}" BACKUP_RESTIC_PASSWORD="$MDP" "$RESTAURER" liste | grep -q incomplete && ok "« liste » la montre avec son étiquette" || ko "photographie incomplète absente de la liste"
  mkdir -p "$T/cible-inc$S/private/finance"; echo "contrat signé" > "$T/cible-inc$S/private/finance/illisible.pdf"
  INC=$(r snapshots --json --tag incomplete | grep -o '"short_id":"[0-9a-f]*"' | cut -d'"' -f4)
  echo RESTAURER | "${COMMUN[@]}" BACKUP_RESTIC_PASSWORD="$MDP" RESTAURATION_CIBLE="$T/cible-inc" "$RESTAURER" fichiers --photographie "$INC" > "$T/sortie9f.log" 2>&1 || { cat "$T/sortie9f.log"; ko "restauration d'une photographie incomplète"; }
  grep -q 'INCOMPLÈTE' "$T/sortie9f.log" && [ -s "$T/cible-inc$S/private/finance/illisible.pdf" ] && [ -s "$T/cible-inc$S/private/finance/bilan.pdf" ] && ok "la restaurer le dit et n'efface pas le fichier manquant" || { cat "$T/sortie9f.log"; ko "fichier manquant effacé"; }
  # Le plus récent des deux, sans le dire, ferait perdre une nuit de saisies à qui restaure les bases avec « latest »
  "${COMMUN[@]}" BACKUP_RESTIC_PASSWORD="$MDP" "$RESTAURER" essai > "$T/sortie9h.log" 2>&1 || { cat "$T/sortie9h.log"; ko "essai avec « latest »"; }
  grep -q "ATTENTION : photographie incomplète plus récente, $INC " "$T/sortie9h.log" && ok "« latest » signale la photographie incomplète plus récente" || { cat "$T/sortie9h.log"; ko "photographie plus récente passée sous silence"; }
  # Coupure du dépôt juste après la photographie : le changement d'étiquette échoue
  mkdir -p "$T/coupe"
  # shellcheck disable=SC2016  # développé dans le faux restic
  printf '#!/bin/bash\nfor a; do [ "$a" != tag ] || exit 1; done\nexec "%s" "$@"\n' "$(command -v restic)" > "$T/coupe/restic"; chmod +x "$T/coupe/restic"
  for i in $(seq 30); do echo x > "$S/private/finance/ill-$i.pdf"; done; chmod 000 "$S"/private/finance/ill-*; R=0
  "${COMMUN[@]}" BACKUP_RESTIC_PASSWORD="$MDP" PATH="$T/coupe:$PATH" "$SCRIPT" > "$T/sortie9i.log" 2>&1 || R=$?
  [ $R -eq 1 ] && [ "$(r snapshots --json --tag nocturne | grep -o '"short_id":"[0-9a-f]*"' | tail -n 1)" = "$AVANT_ID" ] && ok "dépôt coupé après la photographie : elle ne passe pas pour une bonne" || { cat "$T/sortie9i.log"; ko "photographie incomplète étiquetée « nocturne » (code $R)"; }
  [ "$(grep -o 'ill-[0-9]*\.pdf' "$T/sortie9i.log" | sort -u | wc -l)" -eq 30 ] && ok "les 30 fichiers illisibles sont tous nommés" || ko "liste des fichiers illisibles tronquée"
  rm -f "$S"/private/finance/ill-*
  # Restauration en partie : un dossier de la cible refuse l'écriture
  rm -f "$T/cible-inc$S/private/finance/bilan.pdf"; chmod 500 "$T/cible-inc$S/private/finance"; R=0
  echo RESTAURER | "${COMMUN[@]}" BACKUP_RESTIC_PASSWORD="$MDP" RESTAURATION_CIBLE="$T/cible-inc" "$RESTAURER" fichiers --photographie "$INC" > "$T/sortie9j.log" 2>&1 || R=$?
  chmod 700 "$T/cible-inc$S/private/finance"
  [ $R -eq 1 ] && grep -q 'EN PARTIE' "$T/sortie9j.log" && ok "fichiers rétablis en partie : échec annoncé, relance conseillée" || { cat "$T/sortie9j.log"; ko "restauration partielle non annoncée (code $R)"; }
  chmod 640 "$S/private/finance/illisible.pdf"; rm -f "$S/private/finance/illisible.pdf"
fi
cat > "$T/faux-s3.py" <<'PY'
import http.server, sys
class H(http.server.BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def repondre(self):
        open(sys.argv[2], "a").write(self.path + "\n")
        self.send_response(403); self.send_header("Content-Length", "0"); self.end_headers()
    do_GET = do_HEAD = do_PUT = do_POST = repondre
http.server.HTTPServer(("127.0.0.1", int(sys.argv[1])), H).serve_forever()
PY
PORT_S3=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1])')
: > "$T/appels-s3"; python3 "$T/faux-s3.py" "$PORT_S3" "$T/appels-s3" & PID_S3=$!
mv "$DEPOT/config" "$T/config-garde"; head -c 155 /dev/zero > "$DEPOT/config"; rm -f "$T/sauvegardes/.derniere-reussite"; R=0
"${COMMUN[@]}" BACKUP_RESTIC_PASSWORD="$MDP" BACKUP_S3_ENDPOINT="http://127.0.0.1:$PORT_S3" BACKUP_S3_BUCKET=essai BACKUP_S3_ACCESS_KEY=a BACKUP_S3_SECRET_KEY=b timeout 120 "$SCRIPT" > "$T/sortie9g.log" 2>&1 || R=$?
mv -f "$T/config-garde" "$DEPOT/config"; kill "$PID_S3" 2>/dev/null || true
[ $R -eq 1 ] && grep -q '^/essai/' "$T/appels-s3" && [ ! -e "$T/sauvegardes/.derniere-reussite" ] && ok "Storage Space abîmé : la copie S3 est tentée quand même, la nuit reste un échec" || { cat "$T/sortie9g.log"; ko "une destination en panne prive de l'autre (code $R)"; }

echo "9 bis. Disques (df remplacé : occupations choisies)"
# Sans mot de passe, la sauvegarde est refusée tout de suite : la mesure des disques doit avoir lieu quand même
disques() { # $1 occupation du serveur, $2 de l'externe, $3 code HTTP de l'envoi → $T/sortie-disque, courriels « disque » partis
  echo "$1" > "$T/disque/serveur"; echo "$2" > "$T/disque/externe"; : > "$T/arguments-curl"
  "${COMMUN[@]}" "${AVIS[@]}" BACKUP_RESTIC_PASSWORD= PATH="$T/disque:$PATH" SAUVEGARDE_URL_ALERTE="http://127.0.0.1:$PORT/${3:-200}" "$SCRIPT" > "$T/sortie-disque" 2>&1 || true
  COURRIELS=$(grep -c 'Disque' "$T/arguments-curl" || true)
}
MARQUE="$T/sauvegardes/.alerte-disque"; rm -f "$MARQUE"
disques 79 12; [ "$COURRIELS" = 0 ] && grep -q 'disque du serveur : 79 %' "$T/sortie-disque" && grep -q 'stockage externe : 12 %' "$T/sortie-disque" && ok "sous 80 % : mesuré et journalisé, aucun e-mail" || { cat "$T/sortie-disque"; ko "disque à 79 %"; }
disques 80 12; [ "$COURRIELS" = 1 ] && grep -q 'Disque presque plein : disque du serveur 80 %' "$T/arguments-curl" && ok "80 % : avertissement" || { cat "$T/sortie-disque"; ko "disque à 80 % ($COURRIELS courriel)"; }
disques 95 95; [ "$COURRIELS" = 0 ] && ok "deuxième passage le même jour : aucun nouvel e-mail" || ko "plusieurs e-mails le même jour"
echo 2020-01-01 > "$MARQUE"; disques 85 90; [ "$COURRIELS" = 1 ] && grep -q 'Disque plein : disque du serveur 85 %, stockage externe 90 %' "$T/arguments-curl" && ok "90 % : alerte, un seul e-mail pour les deux disques" || { cat "$T/arguments-curl"; ko "disque à 90 % ($COURRIELS courriel)"; }
rm -f "$MARQUE"; disques 91 10 429; [ "$COURRIELS" = 1 ] && [ ! -e "$MARQUE" ] && grep -q 'non envoyée (réponse HTTP 429' "$T/sortie-disque" && ok "e-mail refusé : nouvel essai au passage suivant" || ko "refus de Resend pris pour un envoi"
disques panne 10; [ "$COURRIELS" = 0 ] && grep -q 'disque du serveur : occupation illisible' "$T/sortie-disque" && grep -q 'mot de passe\|BACKUP_RESTIC_PASSWORD' "$T/sortie-disque" && ok "mesure impossible : dit au journal, le script continue" || { cat "$T/sortie-disque"; ko "mesure impossible"; }
rm -f "$T/externe/.wisal-externe"; disques 10 99; [ "$COURRIELS" = 0 ] && ! grep -q 'stockage externe' "$T/sortie-disque" && ok "stockage externe non monté : pas mesuré (ce serait le disque du serveur)" || ko "dossier local pris pour le stockage externe"
touch "$T/externe/.wisal-externe"
rm -f "$MARQUE"; disques 10 95; [ "$COURRIELS" = 1 ] && grep -q 'les prochaines sauvegardes' "$T/arguments-curl" && ! grep -q 'PostgreSQL' "$T/arguments-curl" && ok "seul le stockage externe est plein : l'e-mail parle des sauvegardes" || { cat "$T/arguments-curl"; ko "texte de l'e-mail"; }
# Partage NFS qui ne répond plus : tout accès attend sans fin
# shellcheck disable=SC2016  # script écrit tel quel
printf '#!/bin/sh\ncase "$2" in */externe/*) sleep 300 ;; esac\nexec /usr/bin/test "$@"\n' > "$T/disque/test"; chmod +x "$T/disque/test"
rm -f "$MARQUE"; AVANT=$(date +%s); disques 95 10; DUREE=$(( $(date +%s) - AVANT ))
[ "$COURRIELS" = 1 ] && grep -q 'disque du serveur 95 %' "$T/arguments-curl" && grep -q 'stockage externe : ne répond pas' "$T/sortie-disque" && [ "$DUREE" -lt 120 ] && ok "stockage externe bloqué : dit au journal, l'alerte du serveur part ($DUREE s)" || { cat "$T/sortie-disque"; ko "stockage externe bloqué ($DUREE s)"; }
# Le même blocage, sauvegarde complète : pas de repli sur le disque du serveur s'il est à 95 %
mv "$T/sauvegardes/depot-local" "$T/depot-local-garde"; rm -f "$MARQUE" "$T/sauvegardes/.derniere-reussite"; : > "$T/arguments-curl"; R=0
"${COMMUN[@]}" "${AVIS[@]}" PATH="$T/disque:$PATH" SAUVEGARDE_URL_ALERTE="http://127.0.0.1:$PORT/200" "$SCRIPT" > "$T/sortie-disque" 2>&1 || R=$?
[ $R -eq 1 ] && [ ! -e "$T/sauvegardes/depot-local" ] && [ ! -e "$T/sauvegardes/.derniere-reussite" ] && grep -q 'aucune sauvegarde cette nuit' "$T/arguments-curl" && ok "stockage externe bloqué, disque du serveur à 95 % : aucune copie locale, alerte claire" || { cat "$T/sortie-disque"; ko "repli local sur un disque plein (code $R)"; }
mv "$T/depot-local-garde" "$T/sauvegardes/depot-local"
rm -f "$T/disque/test"
echo 97 > "$T/disque/serveur"; echo 97 > "$T/disque/externe"; rm -f "$MARQUE"
"${COMMUN[@]}" "${AVIS[@]}" PATH="$T/disque:$PATH" SAUVEGARDE_URL_ALERTE="http://127.0.0.1:$PORT/200" "$SCRIPT" > "$T/sortie-disque" 2>&1 && grep -q '1 destination(s) externe(s)' "$T/sortie-disque" && ok "disques à 97 % : alerte, et la sauvegarde se fait quand même" || { cat "$T/sortie-disque"; ko "sauvegarde empêchée par la mesure"; }

echo "10. Restauration sur une base migrée plus loin que la sauvegarde (wisal-restauration, docs/09 § 13.4)"
q() { local base="$1"; shift; psql -X -q -At -v ON_ERROR_STOP=1 -d "$base" "$@"; }
POSTGIS=0; [ "$(q postgres -c "select count(*) from pg_available_extensions where name = 'postgis'")" = 1 ] && POSTGIS=1
q dokt_wisal -c "create type statut as enum ('brouillon', 'publiee');
  create table comptes(id uuid primary key default gen_random_uuid(), nom text not null unique);
  insert into comptes(nom) select 'compte ' || g from generate_series(1, 300) g;
  alter table annonces add column compte uuid references comptes(id), add column etat statut not null default 'brouillon';
  update annonces set compte = (select id from comptes where nom = 'compte ' || (annonces.id % 300 + 1));
  alter table annonces alter column compte set not null;
  create schema drizzle; create table drizzle.migrations(id int primary key); insert into drizzle.migrations values (1), (2);
  create function journal_fige() returns trigger language plpgsql as 'begin raise exception ''ajout seul''; end';
  create table journal(id serial primary key, compte uuid references comptes(id)); insert into journal(compte) select id from comptes;
  create trigger fige before update or delete on journal for each row execute function journal_fige();"
if [ $POSTGIS = 1 ]; then
  q dokt_wisal -c "create extension postgis; alter table annonces add column lieu geography(point, 4326);
    update annonces set lieu = st_setsrid(st_makepoint(-7.5 + id * 0.0001, 33.5), 4326)::geography; create index on annonces using gist (lieu);" >/dev/null
  ok "jeu d'essai avec PostGIS (géographies et index GiST)"
else echo "      PostGIS absent de ce PostgreSQL : jeu d'essai sans géographie"; fi
q postgres -c "create role dokt_um login" -c "create database dokt_um owner dokt_um"
q dokt_um -c "set role dokt_um" -c "create table website(id int primary key, domaine text); insert into website values (1, 'wisal.ma'); create table visite(id serial primary key, site int references website(id)); insert into visite(site) select 1 from generate_series(1, 200)"
COMMUN=("${COMMUN[@]}" SAUVEGARDE_BASES="dokt_wisal dokt_openfga dokt_um" UMAMI_ROLE=dokt_um BACKUP_RESTIC_PASSWORD="$MDP"
  UMAMI_BASE_PRINCIPALE=dokt_wisal UMAMI_BASE_AUTORISATIONS=dokt_openfga)
"${COMMUN[@]}" "$SCRIPT" > "$T/sortie10.log" 2>&1 || { cat "$T/sortie10.log"; ko "sauvegarde avant migration"; }
empreinte() { q "$1" -c "select md5(string_agg(t::text, '|' order by t.id)) from $2 t"; }
AVANT="$(empreinte dokt_wisal annonces) $(empreinte dokt_wisal comptes) $(empreinte dokt_wisal journal)"
# Migration suivante, liée aux tables existantes, puis données saisies après la sauvegarde
MIGRATION="create type origine as enum ('photo', 'generee'); create table generations(id serial primary key, compte uuid not null references comptes(id), source origine not null default 'photo'); insert into drizzle.migrations values (3);"
q dokt_wisal -c "$MIGRATION" -c "insert into generations(compte) select id from comptes limit 5; update comptes set nom = nom || ' (après)'; delete from annonces where id > 4000"
q dokt_openfga -c "delete from tuple"
q dokt_um -c "truncate visite"
set +e
r dump latest "$T/sauvegardes/bases/dokt_wisal.dump" > "$T/ancienne.dump"
createdb -T dokt_wisal dokt_ancienne; pg_restore -d dokt_ancienne --clean --if-exists --no-owner "$T/ancienne.dump" >/dev/null 2>&1; R=$?
[ $R -ne 0 ] && [ "$(q dokt_ancienne -c "select count(*) from comptes where nom like '%(après)'")" = 300 ] && ok "témoin : l'ancienne commande « --clean --if-exists » échoue (code $R) et laisse les comptes d'après l'incident" || ko "témoin de l'ancienne procédure"
W() { printf '%s\n' "$MOT" | "${COMMUN[@]}" "$@"; }
MOT=RESTAURER
psql -X -q -d dokt_openfga -c "select pg_sleep(900)" >/dev/null 2>&1 & PID_CONNEXION=$!
for _ in $(seq 1 20); do [ "$(q postgres -c "select count(*) from pg_stat_activity where datname = 'dokt_openfga'")" = 1 ] && break; sleep 0.5; done
W "$RESTAURER" bases > "$T/sortie10a.log" 2>&1; R=$?
[ $R -eq 1 ] && grep -q 'bases encore utilisées' "$T/sortie10a.log" && ok "refus tant qu'un service est connecté" || { cat "$T/sortie10a.log"; ko "restauration sous des services actifs (code $R)"; }
q postgres -c "select pg_terminate_backend(pid) from pg_stat_activity where datname = 'dokt_openfga'" >/dev/null; wait "$PID_CONNEXION" 2>/dev/null
MOT=oui; W "$RESTAURER" bases > "$T/sortie10b.log" 2>&1; R=$?
[ $R -eq 1 ] && grep -q "rien n'a été modifié" "$T/sortie10b.log" && ok "sans la confirmation exacte, rien n'est modifié" || ko "confirmation (code $R)"
W "$RESTAURER" essai > "$T/sortie10c.log" 2>&1; R=$?
[ $R -eq 0 ] && grep -q 'essai de restauration réussi' "$T/sortie10c.log" && grep -q '> public.generations\|< public.generations 5' "$T/sortie10c.log" && [ "$(q dokt_wisal -c 'select count(*) from generations')" = 5 ] && ! grep -q _essai <<<"$(bases_de_test)" \
  && ok "« essai » : restauration réelle comparée à la production, qui n'est pas modifiée" || { cat "$T/sortie10c.log"; ko "essai (code $R)"; }
MOT=RESTAURER; W "$RESTAURER" bases --photographie 00000000 > "$T/sortie10d.log" 2>&1; R=$?
[ $R -ne 0 ] && [ "$(q dokt_wisal -c 'select count(*) from generations')" = 5 ] && ok "photographie inconnue : refus" || ko "photographie inconnue"
intacte() { [ "$(q dokt_wisal -c 'select count(*) from generations')" = 5 ] && ! grep -q '_avant_' <<<"$(bases_de_test)"; }
W "$RESTAURER" bases --bases dokt_wisal > "$T/sortie10g.log" 2>&1; R=$?
[ $R -ne 0 ] && grep -q -- '--separement' "$T/sortie10g.log" && intacte && ok "base principale sans les autorisations : refus sans l'option explicite" || { cat "$T/sortie10g.log"; ko "bases de deux dates différentes (code $R)"; }
VIEILLE=$(r snapshots --json --tag nocturne | sed 's/},{/}\n{/g' | grep -o '"short_id":"[0-9a-f]*"' | cut -d'"' -f4 | head -n 1)
W "$RESTAURER" bases --bases dokt_um --photographie "$VIEILLE" > "$T/sortie10h.log" 2>&1; R=$?
[ $R -ne 0 ] && grep -q 'aucune base à restaurer' "$T/sortie10h.log" && ! grep -q 'tapez' "$T/sortie10h.log" && ok "photographie sans la base demandée : refus avant toute confirmation" || { cat "$T/sortie10h.log"; ko "liste vide acceptée (code $R)"; }
W env RESTAURATION_PLACE_LIBRE_KO=1000 "$RESTAURER" bases > "$T/sortie10i.log" 2>&1; R=$?
[ $R -ne 0 ] && grep -q 'place libre insuffisante' "$T/sortie10i.log" && intacte && ok "disque trop plein : refus" || { cat "$T/sortie10i.log"; ko "place non contrôlée (code $R)"; }
W env RESTAURATION_PLACE_LIBRE_KO=1000 "$RESTAURER" essai > "$T/sortie10j.log" 2>&1; R=$?
[ $R -ne 0 ] && grep -q 'place libre insuffisante' "$T/sortie10j.log" && ok "disque trop plein : l'essai mensuel refuse aussi" || ko "place non contrôlée pour l'essai (code $R)"
# Service revenu pendant la restauration : pg_restore espionné, une connexion s'ouvre au milieu et reste, ou écrit puis part
mkdir -p "$T/revenant"; vrai_restore=$(command -v pg_restore)
printf '#!/bin/bash\nif [ ! -e "%s/fait" ]; then touch "%s/fait"; bash "%s/action" >/dev/null 2>&1 9>&- & sleep 3; fi\nexec "%s" "$@"\n' "$T/revenant" "$T/revenant" "$T/revenant" "$vrai_restore" > "$T/revenant/pg_restore"; chmod +x "$T/revenant/pg_restore"
echo "psql -X -q -d dokt_wisal -c 'select pg_sleep(900)'" > "$T/revenant/action"
W env PATH="$T/revenant:$PATH" RESTAURATION_ATTENTE_S=2 "$RESTAURER" bases > "$T/sortie10k.log" 2>&1; R=$?
[ $R -ne 0 ] && grep -q 'reconnecté' "$T/sortie10k.log" && intacte && ok "service revenu et resté connecté : refus avant la bascule, service nommé, production intacte" || { cat "$T/sortie10k.log"; ko "connexion non recontrôlée (code $R)"; }
q postgres -c "select pg_terminate_backend(pid) from pg_stat_activity where datname = 'dokt_wisal'" >/dev/null
# Restes d'un arrêt brutal (kill -9)
createdb dokt_wisal_restauration; createdb dokt_openfga_essai
MOT=non; W "$RESTAURER" purger > "$T/sortie10l.log" 2>&1
MOT=SUPPRIMER; W "$RESTAURER" purger >> "$T/sortie10l.log" 2>&1
! grep -q '_restauration\|_essai' <<<"$(bases_de_test)" && intacte && ok "« purger » retire aussi les copies de travail d'un arrêt brutal" || { cat "$T/sortie10l.log"; ko "restes d'un arrêt brutal"; }
MOT=RESTAURER; rm -f "$T/revenant/fait"
echo "psql -X -q -d dokt_wisal -c \"insert into comptes(nom) values ('arrivé pendant')\"" > "$T/revenant/action"
# Dépôt en lecture seule : comme le montage « :ro » du guide (sans effet pour root)
chmod -R a-w "$DEPOT"
W env PATH="$T/revenant:$PATH" "$RESTAURER" bases > "$T/sortie10e.log" 2>&1; R=$?
chmod -R u+w "$DEPOT"
[ $R -eq 0 ] || { cat "$T/sortie10e.log"; ko "restauration des bases (code $R)"; }
set -e
grep -E 'tables,|bases en place' "$T/sortie10e.log" | sed 's/^/      /'
grep -q 'ATTENTION.*dokt_wisal' "$T/sortie10e.log" && ok "écriture arrivée pendant la restauration : signalée, avec la base où la retrouver" || { cat "$T/sortie10e.log"; ko "écriture perdue sans avertissement"; }
[ "$(empreinte dokt_wisal annonces) $(empreinte dokt_wisal comptes) $(empreinte dokt_wisal journal)" = "$AVANT" ] && ok "dépôt en lecture seule : base principale identique à la sauvegarde" || ko "base principale différente"
[ "$(q dokt_wisal -c "select to_regclass('generations') is null and to_regtype('origine') is null")" = t ] && ok "table et type de la migration retirés" || ko "restes de la migration"
[ "$(q dokt_openfga -c 'select count(*) from tuple')" = 50 ] && ok "autorisations restaurées avec la base" || ko "autorisations"
q dokt_wisal -c "$MIGRATION" && ok "la migration se rejoue sans erreur" || ko "migration non rejouable"
q dokt_wisal -c "insert into annonces(id, compte) values (9999, gen_random_uuid())" >/dev/null 2>&1 && ko "clé étrangère perdue" || ok "clés étrangères actives"
q dokt_wisal -c "delete from journal" >/dev/null 2>&1 && ko "déclencheur perdu" || ok "journal toujours en ajout seul"
[ "$(psql -X -At -U dokt_um -d dokt_um -c 'select count(*) from visite' 2>&1)" = 200 ] && ok "mesure d'audience lisible par le rôle d'Umami" || ko "Umami ne lit plus ses tables"
[ "$(q postgres -c "select has_database_privilege('dokt_um', 'dokt_wisal', 'connect') or has_database_privilege('dokt_um', 'dokt_openfga', 'connect')")" = f ] && ok "le rôle d'Umami n'entre pas dans les autres bases" || ko "CONNECT resté ouvert"
[ "$(bases_de_test | grep -c '_avant_')" = 3 ] && ok "bases d'avant gardées" || ko "bases d'avant"
MOT=REVENIR; R=0; W "$RESTAURER" revenir --bases dokt_wisal > "$T/sortie10p.log" 2>&1 || R=$?
[ $R -ne 0 ] && grep -q -- '--separement' "$T/sortie10p.log" && [ "$(bases_de_test | grep -c '_avant_')" = 3 ] && ok "« revenir » pour la base principale seule : refus sans l'option explicite" || { cat "$T/sortie10p.log"; ko "revenir sur deux dates différentes (code $R)"; }
AVANT_FGA=$(bases_de_test | grep '^dokt_openfga_avant_')
psql -X -q -d "$AVANT_FGA" -c "select pg_sleep(900)" >/dev/null 2>&1 & PID_CONNEXION=$!
for _ in $(seq 1 20); do [ "$(q postgres -c "select count(*) from pg_stat_activity where datname = '$AVANT_FGA'")" = 1 ] && break; sleep 0.5; done
R=0; W "$RESTAURER" revenir > "$T/sortie10q.log" 2>&1 || R=$?
[ $R -ne 0 ] && grep -q "bases encore utilisées : $AVANT_FGA" "$T/sortie10q.log" && [ "$(bases_de_test | grep -c '_avant_')" = 3 ] && ok "« revenir » avec une session sur une base d'avant : refus qui la nomme" || { cat "$T/sortie10q.log"; ko "session sur une base d'avant (code $R)"; }
q postgres -c "select pg_terminate_backend(pid) from pg_stat_activity where datname = '$AVANT_FGA'" >/dev/null; wait "$PID_CONNEXION" 2>/dev/null || true
W "$RESTAURER" revenir > "$T/sortie10m.log" 2>&1 || { cat "$T/sortie10m.log"; ko "revenir"; }
[ "$(q dokt_wisal -c "select count(*) from comptes where nom = 'arrivé pendant'")" = 1 ] && [ "$(q dokt_openfga -c 'select count(*) from tuple')" = 0 ] && [ "$(bases_de_test | grep -c '_annulee_')" = 3 ] \
  && ok "« revenir » remet ensemble les bases d'avant la restauration" || ko "revenir : bases"
W "$RESTAURER" revenir > "$T/sortie10n.log" 2>&1 && ko "revenir sans base d'avant" || ok "« revenir » sans base d'avant : refus"
MOT=RESTAURER; W "$RESTAURER" bases > "$T/sortie10o.log" 2>&1 || { cat "$T/sortie10o.log"; ko "seconde restauration"; }
MOT=SUPPRIMER; W "$RESTAURER" purger > "$T/sortie10f.log" 2>&1 || { cat "$T/sortie10f.log"; ko "purger"; }
[ "$(bases_de_test | grep -c '_avant_\|_annulee_')" = 0 ] && [ "$(q dokt_openfga -c 'select count(*) from tuple')" = 50 ] && ok "« purger » les supprime, et elles seules" || ko "purge"

echo "11. Restauration des fichiers (dépôt en lecture seule)"
# restic rétablit aussi les dates des dossiers parents : en dehors de root, la cible est un dossier du test et non « / »
# (la vraie cible est essayée à la section 12). La copie de $S placée sous cette cible joue le rôle du volume.
mkdir -p "$T/cible$(dirname "$S")"; cp -a "$S" "$T/cible$S"; S="$T/cible$S"; export RESTAURATION_CIBLE="$T/cible"
rm -f "$S/public/immo/photo-3-lg.webp"; echo "ajouté après" > "$S/private/finance/apres.pdf"; echo "bilan modifié" > "$S/private/finance/bilan.pdf"
chmod -R a-w "$DEPOT"; MOT=RESTAURER
W "$RESTAURER" fichiers > "$T/sortie11.log" 2>&1 || { chmod -R u+w "$DEPOT"; cat "$T/sortie11.log"; ko "restauration des fichiers"; }
chmod -R u+w "$DEPOT"
grep -q 'quarantaine' "$T/sortie11.log" && grep -qi 'instantané netcup' "$T/sortie11.log" && ok "confirmation : quarantaine effacée et instantané rappelés" || ko "confirmation incomplète"
grep -q 'bilan confidentiel' "$S/private/finance/bilan.pdf" && [ -s "$S/public/immo/photo-3-lg.webp" ] && [ ! -e "$S/private/finance/apres.pdf" ] && ok "fichier supprimé et fichier modifié rétablis, fichier ajouté ensuite retiré" || ko "fichiers"
[ "$(stat -c %a "$S/private/finance/bilan.pdf")" = 640 ] && ok "droits rétablis"
R=0; "${COMMUN[@]}" "$RESTAURER" --inconnu >/dev/null 2>&1 || R=$?
[ $R -eq 2 ] && ok "mauvaise utilisation : code 2" || ko "mauvaise utilisation (code $R)"
unset RESTAURATION_CIBLE

echo "12. Image du service et commande « docker run » du guide (§ 13.4 étape 5)"
if [[ "$PGHOST" != /* ]] && command -v docker >/dev/null 2>&1 && docker info >/dev/null 2>&1; then
  IMG="wisal-sauvegarde:test-$$"; V="wisal-sauv-test-$$"
  docker build -q -t "$IMG" "$ICI/../dokploy/sauvegarde" >/dev/null && ok "image construite (restic vérifié par empreinte)" || ko "construction de l'image"
  export BACKUP_RESTIC_PASSWORD="$MDP" SAUVEGARDE_BASES="dokt_wisal dokt_openfga dokt_um" UMAMI_ROLE=dokt_um
  service() { docker run --rm --network host --read-only --tmpfs /tmp:uid=1000,gid=1000 --cap-drop ALL -e PGHOST -e PGPORT -e PGUSER -e BACKUP_RESTIC_PASSWORD \
    -e SAUVEGARDE_BASES -e UMAMI_ROLE -v "$V-fichiers:/donnees/storage:ro" -v "$V-sauvegardes:/sauvegardes" -v "$V-externe:/externe" "$IMG" "$@"; }
  fichiers() { docker run --rm --user 0:0 -v "$V-fichiers:/donnees/storage" -v "$V-externe:/externe" --entrypoint sh "$IMG" -ec "$1"; }
  fichiers 'mkdir -p /donnees/storage/public; cd /donnees/storage/public; echo avant > a.webp; echo perdue > b.webp; chown -R 1000:1000 /donnees/storage; touch /externe/.wisal-externe'
  service wisal-sauvegarde > "$T/sortie12.log" 2>&1 || { cat "$T/sortie12.log"; ko "sauvegarde dans le conteneur"; }
  ok "sauvegarde dans le conteneur durci (uid 1000, lecture seule, aucune capacité)"
  # Volume Docker : df doit voir le disque de l'hôte qui le porte, sans privilège
  HOTE_PCT=$(df -P "$(docker info -f '{{.DockerRootDir}}')" 2>/dev/null | awk 'NR == 2 { print $(NF - 1) + 0 }') || true
  VU_PCT=$(sed -n 's/.*disque du serveur : \([0-9]*\) %.*/\1/p' "$T/sortie12.log" | head -n 1)
  [ -n "$VU_PCT" ] && { [ -z "$HOTE_PCT" ] || { [ $((VU_PCT - HOTE_PCT)) -le 1 ] && [ $((HOTE_PCT - VU_PCT)) -le 1 ]; }; } && ok "occupation du disque de l'hôte lue depuis le conteneur ($VU_PCT %, hôte : ${HOTE_PCT:-illisible sans root} %)" || ko "disque vu du conteneur : ${VU_PCT:-rien}, hôte : $HOTE_PCT"
  service wisal-restauration essai > "$T/sortie12b.log" 2>&1 || { cat "$T/sortie12b.log"; ko "essai de restauration dans le conteneur"; }
  ok "wisal-restauration essai dans le conteneur"
  fichiers 'cd /donnees/storage/public; echo apres > a.webp; rm b.webp; echo ajoutee > c.webp'
  guide() { echo RESTAURER | docker run --rm -i --user 0:0 -e BACKUP_RESTIC_PASSWORD -v "$V-fichiers:/donnees/storage" -v "$V-externe:/externe:ro" "$@" \
    --entrypoint wisal-restauration "$IMG" fichiers; }
  guide > "$T/sortie12d.log" 2>&1 && ko "restauration sans le volume des sauvegardes acceptée" || { grep -q 'volume des sauvegardes' "$T/sortie12d.log" && ok "volume des sauvegardes non monté (pas de verrou commun) : refus" || { cat "$T/sortie12d.log"; ko "refus attendu"; }; }
  # Verrou tenu par une autre opération, dans un autre conteneur
  docker run -d --rm --name "$V-verrou" -v "$V-sauvegardes:/sauvegardes" --entrypoint bash "$IMG" -c 'exec 9>>/sauvegardes/.verrou-sauvegarde; flock 9; sleep 120' >/dev/null; sleep 2
  guide -v "$V-sauvegardes:/sauvegardes" > "$T/sortie12e.log" 2>&1 && ko "verrou commun ignoré" || { grep -q 'déjà en cours' "$T/sortie12e.log" && ok "sauvegarde en cours dans un autre conteneur : restauration des fichiers refusée" || { cat "$T/sortie12e.log"; ko "verrou commun"; }; }
  docker rm -f -v "$V-verrou" >/dev/null
  # Serveur neuf : verrou et journal pas encore créés, la commande tourne en root
  docker run --rm --user 0:0 -v "$V-sauvegardes:/sauvegardes" --entrypoint sh "$IMG" -c 'rm -f /sauvegardes/.verrou-sauvegarde /sauvegardes/journal.log'
  guide -v "$V-sauvegardes:/sauvegardes" > "$T/sortie12c.log" 2>&1 || { cat "$T/sortie12c.log"; ko "restauration des fichiers par la commande du guide"; }
  [ "$(fichiers 'cd /donnees/storage/public; cat a.webp b.webp; ls | wc -l; stat -c %u a.webp' | tr '\n' ' ')" = "avant perdue 2 1000 " ] \
    && ok "fichiers rétablis dans le volume, dépôt monté en lecture seule, propriétaire 1000" || ko "fichiers du volume"
  [ -z "$(docker run --rm --user 0:0 -v "$V-sauvegardes:/sauvegardes" --entrypoint find "$IMG" /sauvegardes ! -user 1000)" ] && ok "aucun fichier de root laissé dans le volume des sauvegardes" || ko "fichiers de root dans le volume des sauvegardes"
  service wisal-sauvegarde > "$T/sortie12f.log" 2>&1 && ok "la sauvegarde suivante réussit" || { cat "$T/sortie12f.log"; ko "sauvegarde bloquée après une restauration par root"; }
else echo "      Docker ou PostgreSQL par TCP absent : section non lancée ici (couverte par la CI)"; fi

echo SAUVEGARDE_TEST_OK
