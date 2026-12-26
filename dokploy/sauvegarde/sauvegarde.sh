#!/bin/bash
# Sauvegarde de Wisal (service « sauvegarde » du compose Dokploy) — sauvegardes INCRÉMENTALES et DÉDUPLIQUÉES (restic).
#
# Chaque nuit :
#  1. vidage cohérent des bases PostgreSQL « wisal », « openfga » et « umami » (mesure d'audience) (pg_dump, format personnalisé, sans compression :
#    restic compresse et déduplique mieux un flux non compressé), vérifié par pg_restore --list ;
#  2. UNE photographie (« snapshot ») restic contenant ces vidages et les fichiers (volume storage) SANS ce qui se
#    régénère ou ne sert plus : vignettes *-sm.webp, écritures interrompues *.tmp-*, dossier quarantaine/.
#    Seuls les morceaux nouveaux sont envoyés : une photo déjà sauvegardée n'est jamais recopiée ;
#  3. contrôle quotidien : la base sauvegardée est relue DEPUIS le dépôt (déchiffrement + lecture complète par pg_restore) ;
#  4. rotation GFS : BACKUP_KEEP_DAILY quotidiennes, BACKUP_KEEP_WEEKLY hebdomadaires, BACKUP_KEEP_MONTHLY mensuelles
#    (7 / 4 / 6 par défaut), puis récupération de la place (prune) ;
#  5. le jour BACKUP_CHECK_WEEKDAY (7 = dimanche) ou avec --verifier : restic check + relecture d'une part des données
#    (BACKUP_CHECK_SUBSET, 5 % par défaut) + restauration test d'un échantillon de fichiers comparés à l'original ;
#  (avant tout, et quoi qu'il arrive ensuite : occupation du disque du serveur et du stockage externe, un e-mail par jour au
#   plus à partir de 80 % ; jamais un motif d'arrêt)
#  6. fichier témoin .derniere-reussite (lu par l'automatisation « Contrôle des sauvegardes » et le healthcheck),
#    journal /sauvegardes/journal.log, alerte e-mail en cas d'échec ; puis appel de l'adresse de contrôle externe
#    BACKUP_PING_URL (facultative ici, exigée par wisal-doctor en production) : c'est ce service qui prévient si l'appel
#    ne vient plus, même quand le serveur ou Resend est en panne.
#
# Destinations (dépôts restic, chiffrés AES-256 + authentifiés, mot de passe BACKUP_RESTIC_PASSWORD) :
#  - netcup Storage Space (NFS monté sur /externe, fichier témoin .wisal-externe) → /externe/wisal-restic ;
#  - S3 compatible si BACKUP_S3_BUCKET est renseigné → s3:<endpoint>/<bucket>/<préfixe>-restic ;
#  - aucune destination externe : dépôt de secours sur le serveur (/sauvegardes/depot-local), code 3 et alerte ; refusé, code 1,
#    si le disque du serveur est à 90 % ou plus : le remplir arrêterait PostgreSQL et le site.
# Une destination en échec n'arrête pas l'autre, mais la nuit compte comme un échec (code 1, alerte, pas de témoin).
# Fichiers illisibles : échec aussi ; la photographie est gardée sous l'étiquette « incomplete », jamais sous « nocturne ».
# Codes de sortie : 0 réussite complète ; 1 échec ; 3 sauvegarde locale seulement (AUCUNE destination externe).
# Lancement manuel (Dokploy → service « sauvegarde » → Terminal) : wisal-sauvegarde [--verifier]
set -Eeuo pipefail
umask 077

RACINE="${SAUVEGARDE_RACINE:-/sauvegardes}"
STOCKAGE="${SAUVEGARDE_STOCKAGE:-/donnees/storage}"
EXTERNE="${SAUVEGARDE_EXTERNE:-/externe}"
BASES="${SAUVEGARDE_BASES:-wisal openfga umami}"
GARDE_J="${BACKUP_KEEP_DAILY:-7}"
GARDE_S="${BACKUP_KEEP_WEEKLY:-4}"
GARDE_M="${BACKUP_KEEP_MONTHLY:-6}"
JOUR_CONTROLE="${BACKUP_CHECK_WEEKDAY:-7}"
PART_CONTROLE="${BACKUP_CHECK_SUBSET:-5%}"
ECHANTILLON="${BACKUP_SAMPLE_FILES:-20}"
PREFIXE="${BACKUP_S3_PREFIX:-wisal}"
STAMP="$(date -u +%Y%m%d-%H%M%S)"
TRAVAIL="$RACINE/bases"
# Verrou du noyau (flock) sur un fichier : libéré tout seul si la sauvegarde est tuée (Deploy, redémarrage, mémoire)
VERROU="$RACINE/.verrou-sauvegarde"
URL_ALERTE="${SAUVEGARDE_URL_ALERTE:-https://api.resend.com/emails}"
JOURNAL="$RACINE/journal.log"
HOTE=wisal
ETIQUETTE=nocturne
INCOMPLETE=incomplete  # étiquette de départ : gardée s'il manque des fichiers illisibles, jamais prise pour une bonne
FORCER_CONTROLE=0
[ "${1:-}" = "--verifier" ] && FORCER_CONTROLE=1

mkdir -p "$RACINE"
log() { printf '%s sauvegarde %s\n' "$(date -u +%FT%TZ)" "$*" | tee -a "$JOURNAL" || true; }  # journal non écrit (disque plein) : pas un motif d'arrêt

# Valeur entre guillemets pour « curl --config - » : clé et adresse passent par l'entrée standard, jamais par les arguments,
# que la liste des processus du conteneur montre
pour_curl() { printf '%s' "$1" | sed 's/[\\"]/\\&/g'; }

alerte() {
  courriel "Sauvegarde $STAMP : $1" "La sauvegarde $STAMP du serveur Wisal a rencontré un problème : $1." "$1" || true
}

# E-mail facultatif (Resend), sans jamais inclure de secret ni de donnée : $1 objet, $2 texte, $3 motif au journal. 0 si accepté.
courriel() {
  [ -n "${BACKUP_ALERT_EMAIL:-}" ] && [ -n "${RESEND_API_KEY:-}" ] || return 1
  local corps code
  corps=$(printf '{"from":"%s","to":["%s"],"subject":"[Wisal] %s","text":"%s\\nConsulter /sauvegardes/journal.log ou les journaux du service « sauvegarde » dans Dokploy."}' \
    "${EMAIL_FROM:-Wisal <noreply@mail.wisal.ma>}" "$BACKUP_ALERT_EMAIL" "$1" "$2")
  # Le code HTTP est contrôlé : un refus (clé invalide, quota atteint) n'est pas une erreur pour curl
  code=$(printf 'header = "Authorization: Bearer %s"\n' "$(pour_curl "$RESEND_API_KEY")" \
    | curl -sS -m 20 -o /dev/null -w '%{http_code}' --config - -X POST "$URL_ALERTE" -H 'Content-Type: application/json' -d "$corps" 2>/dev/null) || true
  case "$code" in
    2??) log "alerte e-mail envoyée ($3)" ;;
    *) log "alerte e-mail non envoyée (réponse HTTP ${code:-000} de Resend) : $3"; return 1 ;;
  esac
}

# Stockage externe monté ? « oui », « non » ou « bloque » : un partage NFS qui ne répond plus fait attendre sans fin tout accès.
# Lu une seule fois ; bloqué, il compte ensuite comme absent (dépôt local, code 3 et alerte).
etat_externe() {
  local code=0
  timeout -k 5 20 test -f "$EXTERNE/.wisal-externe" 2>/dev/null || code=$?
  case "$code" in 0) echo oui ;; 1) echo non ;; *) echo bloque ;; esac
}

# Occupation d'un disque en %, rien si illisible. Délai : un partage NFS qui ne répond plus bloquerait df sans fin
occupation() { timeout -k 5 20 df -P "$1" 2>/dev/null | awk 'NR == 2 { v = $(NF - 1); sub(/%/, "", v); if (v ~ /^[0-9]+$/) print v }'; }

# Disques : avertissement à 80 %, alerte à 90 %, un seul e-mail par jour pour les deux. /sauvegardes est un volume Docker :
# df y donne l'occupation du disque du serveur qui porte Docker. /externe n'est mesuré que si le partage est monté.
disques() {
  local nom dossier pct pire=0 detail="" suite="" aujourdhui marque="$RACINE/.alerte-disque" objet
  for nom in "disque du serveur" "stockage externe"; do
    dossier="$RACINE"
    if [ "$nom" = "stockage externe" ]; then dossier="$EXTERNE"
      if [ "$EXTERNE_ETAT" = bloque ]; then log "$nom : ne répond pas (partage NFS bloqué ?)"; continue; fi
      [ "$EXTERNE_ETAT" = oui ] || continue
    fi
    pct=$(occupation "$dossier") || true
    if [ -z "$pct" ]; then log "$nom : occupation illisible"; continue; fi
    log "$nom : $pct % occupés"
    if [ "$pct" -ge 80 ]; then
      detail="$detail${detail:+, }$nom $pct %"
      if [ "$nom" = "stockage externe" ]; then suite="$suite Stockage externe plein : les prochaines sauvegardes échoueront."
      else suite="$suite Disque du serveur plein : PostgreSQL et le site s'arrêteront."; fi
    fi
    if [ "$pct" -gt "$pire" ]; then pire="$pct"; fi
  done
  [ "$pire" -ge 80 ] || return 0
  objet="Disque presque plein : $detail"; [ "$pire" -lt 90 ] || objet="Disque plein : $detail"
  aujourdhui=$(date -u +%F)
  [ "$(cat "$marque" 2>/dev/null)" != "$aujourdhui" ] || return 0
  if courriel "$objet" "$objet.$suite Marche à suivre : docs/09-deploiement.md, paragraphe 14.4." "$objet"; then echo "$aujourdhui" > "$marque"; fi
}

# Contrôle externe : appelé seulement après une réussite complète. L'adresse contient un identifiant : jamais journalisée.
battement() {
  [ -n "${BACKUP_PING_URL:-}" ] || return 0
  if printf 'url = "%s"\n' "$(pour_curl "$BACKUP_PING_URL")" | curl -fsS -m 20 --retry 3 -o /dev/null --config - 2>/dev/null; then log "contrôle externe prévenu de la réussite"
  else log "contrôle externe non joint (BACKUP_PING_URL) : il signalera une absence de sauvegarde"; fi
}

nettoyer() { rm -rf "$TRAVAIL" "$RACINE/.echantillon" 2>/dev/null || true; }

echec() {
  local ligne="$1"
  log "ÉCHEC (ligne $ligne)"
  nettoyer
  alerte "échec"
  exit 1
}
trap 'echec $LINENO' ERR

entier() { if ! { [[ "$2" =~ ^[0-9]+$ ]] && [ "$2" -le "$3" ]; }; then log "$1 invalide : « $2 » (entier de 0 à $3)"; alerte "réglage invalide"; exit 1; fi; }

# --- Disques, d'abord : même si la sauvegarde est refusée ou échoue ensuite, et sans jamais l'empêcher
EXTERNE_ETAT=$(etat_externe) || EXTERNE_ETAT=non
disques 2>/dev/null || true

# --- Contrôles préalables (rien n'est écrit tant qu'un réglage est faux)
if [ -z "${BACKUP_RESTIC_PASSWORD:-}" ]; then
  log "BACKUP_RESTIC_PASSWORD vide : sauvegarde refusée (jamais de dépôt sans chiffrement)"; alerte "mot de passe du dépôt absent"; exit 1
fi
if [ "${#BACKUP_RESTIC_PASSWORD}" -lt 24 ] || [[ "$BACKUP_RESTIC_PASSWORD" == *[Ff][Aa][Cc][Tt][Ii][Cc][Ee]* ]]; then
  log "BACKUP_RESTIC_PASSWORD trop court (24 caractères au moins) ou valeur d'exemple : sauvegarde refusée"; alerte "mot de passe du dépôt trop faible"; exit 1
fi
entier BACKUP_KEEP_DAILY "$GARDE_J" 365; entier BACKUP_KEEP_WEEKLY "$GARDE_S" 520; entier BACKUP_KEEP_MONTHLY "$GARDE_M" 240
[ $((GARDE_J + GARDE_S + GARDE_M)) -gt 0 ] || { log "rotation : au moins une sauvegarde doit être gardée"; alerte "réglage invalide"; exit 1; }
[[ "$JOUR_CONTROLE" =~ ^[1-7]$ ]] || { log "BACKUP_CHECK_WEEKDAY invalide : « $JOUR_CONTROLE » (1 = lundi … 7 = dimanche)"; alerte "réglage invalide"; exit 1; }
[[ "$PART_CONTROLE" =~ ^([0-9]{1,2}(\.[0-9]+)?%|100%|[0-9]+/[0-9]+)$ ]] || { log "BACKUP_CHECK_SUBSET invalide : « $PART_CONTROLE » (ex. 5% ou 1/10)"; alerte "réglage invalide"; exit 1; }
entier BACKUP_SAMPLE_FILES "$ECHANTILLON" 1000
# Le mot de passe passe à restic par l'environnement de ce processus seulement (jamais affiché, jamais sur disque)
export RESTIC_PASSWORD="$BACKUP_RESTIC_PASSWORD"
unset BACKUP_RESTIC_PASSWORD
export RESTIC_CACHE_DIR="$RACINE/.cache-restic" RESTIC_PROGRESS_FPS=0.016 GOMAXPROCS="${GOMAXPROCS:-2}"

exec 9>>"$VERROU"
if ! flock -n 9; then
  log "une sauvegarde ou une restauration est déjà en cours ; abandon"; alerte "une sauvegarde ou une restauration est déjà en cours"; exit 1
fi
# Ancien verrou (dossier, avant le 23/12/2026) : resté en place après un arrêt brutal, il bloquait toutes les nuits suivantes
rmdir "$RACINE/.verrou" 2>/dev/null || true

# --- Destinations
DEPOTS=(); ECHOUES=0
EXTERNES=0
if [ "$EXTERNE_ETAT" = bloque ]; then log "stockage externe : ne répond pas, sauvegarde sans lui"; alerte "le stockage externe ne répond pas"; fi
if [ "$EXTERNE_ETAT" = oui ]; then DEPOTS+=("$EXTERNE/wisal-restic"); EXTERNES=$((EXTERNES + 1)); fi
if [ -n "${BACKUP_S3_BUCKET:-}" ]; then
  if [ -z "${BACKUP_S3_ENDPOINT:-}" ] || [ -z "${BACKUP_S3_ACCESS_KEY:-}" ] || [ -z "${BACKUP_S3_SECRET_KEY:-}" ]; then
    log "BACKUP_S3_BUCKET renseigné sans BACKUP_S3_ENDPOINT, BACKUP_S3_ACCESS_KEY et BACKUP_S3_SECRET_KEY"; alerte "destination S3 mal réglée"; exit 1
  fi
  export AWS_ACCESS_KEY_ID="$BACKUP_S3_ACCESS_KEY" AWS_SECRET_ACCESS_KEY="$BACKUP_S3_SECRET_KEY" AWS_DEFAULT_REGION="${BACKUP_S3_REGION:-}"
  DEPOTS+=("s3:${BACKUP_S3_ENDPOINT%/}/$BACKUP_S3_BUCKET/$PREFIXE-restic"); EXTERNES=$((EXTERNES + 1))
fi
if [ "$EXTERNES" -eq 0 ]; then
  PCT_SERVEUR=$(occupation "$RACINE") || PCT_SERVEUR=""
  if [ "${PCT_SERVEUR:-0}" -ge 90 ]; then
    log "aucun stockage externe joignable et disque du serveur à $PCT_SERVEUR % : sauvegarde locale refusée (elle pourrait arrêter PostgreSQL)"
    alerte "aucune sauvegarde cette nuit : aucun stockage externe joignable et disque du serveur à $PCT_SERVEUR %. Rétablir le Storage Space, ou libérer le disque (docs/09-deploiement.md, paragraphe 14.4)"
    exit 1
  fi
  DEPOTS+=("$RACINE/depot-local")
fi

# Ouvre le dépôt, ou le crée s'il n'existe pas encore (jamais si le mot de passe est faux : code 12 de restic)
ouvrir_depot() {
  local depot="$1" code=0
  restic -r "$depot" cat config > /dev/null 2>&1 || code=$?
  case "$code" in
    0) ;;
    10) log "création du dépôt $depot (format 2, compression)"; restic -r "$depot" init --repository-version 2 > /dev/null ;;
    12) log "mot de passe refusé par le dépôt $depot (BACKUP_RESTIC_PASSWORD différent de celui du dépôt)"; alerte "mot de passe refusé par le dépôt"; return 1 ;;
    *) log "dépôt $depot injoignable (code restic $code)"; return 1 ;;
  esac
  # Verrous laissés par une sauvegarde interrompue (seuls les verrous périmés sont retirés)
  restic -r "$depot" unlock > /dev/null 2>&1 || true
}

# --- 1. Bases de données : vidage cohérent (instantané transactionnel de pg_dump) et vérification
rm -rf "$TRAVAIL"; mkdir -p "$TRAVAIL"
for base in $BASES; do
  log "vidage de la base $base"
  pg_dump -d "$base" -Fc -Z0 -f "$TRAVAIL/$base.dump"
  [ -s "$TRAVAIL/$base.dump" ]
  pg_restore --list "$TRAVAIL/$base.dump" > /dev/null
done

# --- 2-4. Pour chaque destination : photographie incrémentale, relecture, rotation
EXCLUSIONS=(--exclude '*-sm.webp' --exclude '*.tmp-*' --exclude "$STOCKAGE/quarantaine")
CONTROLE=0
{ [ "$FORCER_CONTROLE" -eq 1 ] || [ "$(date -u +%u)" = "$JOUR_CONTROLE" ]; } && CONTROLE=1
sauver() {
  local depot="$1" DEBUT code photo base f ECH COMPARES ERREURS
  ouvrir_depot "$depot"
  log "sauvegarde incrémentale vers $depot"
  DEBUT=$(date -u +%s)
  code=0
  # Naît « incomplete », devient « nocturne » une fois entière : un arrêt ou une coupure entre les deux ne laisse jamais une
  # photographie incomplète en tête, qui ferait effacer les fichiers manquants par « wisal-restauration fichiers »
  restic -r "$depot" backup --host "$HOTE" --tag "$INCOMPLETE" --no-scan "${EXCLUSIONS[@]}" "$TRAVAIL" "$STOCKAGE" > "$RACINE/.restic.log" 2>&1 || code=$?
  if [ "$code" -ne 0 ]; then
    # Code 3 : des fichiers n'ont pas pu être lus, mais restic garde la photographie, dont les bases restent utilisables
    if [ "$code" -eq 3 ]; then
      ERREURS=$(grep -c '^error: ' "$RACINE/.restic.log" || true)
      grep '^error: ' "$RACINE/.restic.log" | sed -n '1,500p' | tee -a "$JOURNAL"
      log "$ERREURS fichier(s) ou dossier(s) illisible(s) (ci-dessus, 500 au plus) : photographie étiquetée « $INCOMPLETE », bases comprises"
    else tail -n 20 "$RACINE/.restic.log" | tee -a "$JOURNAL"; fi
    false
  fi
  photo=$(sed -n 's/^snapshot \([0-9a-f]*\) saved.*/\1/p' "$RACINE/.restic.log")
  [ -n "$photo" ]
  restic -r "$depot" tag --set "$ETIQUETTE" "$photo" > /dev/null
  # L'identifiant change avec l'étiquette : celui de restic n'est pas recopié au journal
  grep -E '^(Files:|Dirs:|Added to the repository:|processed)' "$RACINE/.restic.log" | sed 's/^/    /' | tee -a "$JOURNAL"
  # Relecture quotidienne : la base sauvegardée est déchiffrée depuis le dépôt et relue EN ENTIER (pg_restore vers
  # /dev/null : structure et données), ce qui vérifie aussi les morceaux du dépôt qui la composent
  for base in $BASES; do
    restic -r "$depot" dump --host "$HOTE" --tag "$ETIQUETTE" latest "$TRAVAIL/$base.dump" | pg_restore -f /dev/null
  done
  log "relecture des bases depuis le dépôt : OK"
  log "rotation : $GARDE_J quotidiennes, $GARDE_S hebdomadaires, $GARDE_M mensuelles"
  # Deux étiquettes, deux groupes : les photographies incomplètes ne prennent la place d'aucune bonne
  restic -r "$depot" forget --host "$HOTE" --tag "$ETIQUETTE" --tag "$INCOMPLETE" --group-by host,tags \
    --keep-daily "$GARDE_J" --keep-weekly "$GARDE_S" --keep-monthly "$GARDE_M" --prune > "$RACINE/.restic.log" 2>&1 \
    || { tail -n 20 "$RACINE/.restic.log" | tee -a "$JOURNAL"; false; }
  log "photographies conservées : $(restic -r "$depot" snapshots --host "$HOTE" --tag "$ETIQUETTE" --compact | grep -c '^[0-9a-f]\{8\} ')"

  # --- 5. Vérification d'intégrité hebdomadaire
  if [ "$CONTROLE" -eq 1 ]; then
    log "vérification d'intégrité (structure + relecture de $PART_CONTROLE des données)"
    restic -r "$depot" check --read-data-subset="$PART_CONTROLE" > "$RACINE/.restic.log" 2>&1 \
      || { tail -n 20 "$RACINE/.restic.log" | tee -a "$JOURNAL"; false; }
    # Restauration test : un échantillon de fichiers est extrait du dépôt et comparé au fichier d'origine
    # (un fichier modifié ou supprimé depuis la sauvegarde est ignoré, il n'est pas comparable)
    ECH="$RACINE/.echantillon"; rm -rf "$ECH"; mkdir -p "$ECH"
    restic -r "$depot" ls --host "$HOTE" --tag "$ETIQUETTE" --long --recursive latest "$STOCKAGE" 2>/dev/null \
      | sed -n 's|^-[^/]*\(/.*\)$|\1|p' | shuf -n "$ECHANTILLON" > "$ECH/liste" || true
    COMPARES=0
    while IFS= read -r f; do
      if [ -z "$f" ] || [ ! -f "$f" ]; then continue; fi
      restic -r "$depot" dump --host "$HOTE" --tag "$ETIQUETTE" latest "$f" > "$ECH/fichier"
      if cmp -s "$ECH/fichier" "$f"; then COMPARES=$((COMPARES + 1));
      elif [ "$(stat -c %Y "$f")" -lt "$DEBUT" ]; then
        log "restauration test : contenu différent pour $f"; false
      fi
    done < "$ECH/liste"
    rm -rf "$ECH"
    log "vérification d'intégrité : OK ($COMPARES fichier(s) restauré(s) à l'identique)"
    date -u +%s > "$RACINE/.derniere-verification"
  fi
}
# Chaque destination à part : un dépôt abîmé ou plein n'empêche pas la copie vers l'autre
for depot in "${DEPOTS[@]}"; do
  trap - ERR; set +e
  ( set -e; trap 'log "ÉCHEC (ligne $LINENO) vers $depot"; exit 1' ERR; sauver "$depot" ); RESULTAT=$?
  set -e; trap 'echec $LINENO' ERR
  [ "$RESULTAT" -eq 0 ] || ECHOUES=$((ECHOUES + 1))
done
[ "$ECHOUES" -eq 0 ] || { log "$ECHOUES destination(s) en échec sur ${#DEPOTS[@]}"; false; }
rm -f "$RACINE/.restic.log"
nettoyer

# --- Ancien format (archives .age complètes d'avant le 20/12/2026) : expirent selon l'ancienne règle puis disparaissent
find "$RACINE" -mindepth 1 -maxdepth 1 -type d -name '20*' -mtime +"${BACKUP_RETENTION_DAYS:-14}" -exec rm -rf {} + 2>/dev/null || true
if [ "$EXTERNE_ETAT" != bloque ] && [ -d "$EXTERNE/wisal" ]; then
  find "$EXTERNE/wisal" -mindepth 1 -maxdepth 1 -type d -name '20*' -mtime +"${BACKUP_REMOTE_RETENTION_DAYS:-60}" -exec rm -rf {} + 2>/dev/null || true
fi

# Journal : les 5 000 dernières lignes
tail -n 5000 "$JOURNAL" > "$JOURNAL.tmp" && mv "$JOURNAL.tmp" "$JOURNAL"
trap - ERR
if [ "$EXTERNES" -eq 0 ]; then
  log "ATTENTION : aucune destination hors du serveur (ni netcup Storage Space ni BACKUP_S3_BUCKET) ; dépôt local seulement"
  alerte "aucune copie externe"
  exit 3
fi
date -u +%s > "$RACINE/.derniere-reussite"
log "terminée : $STAMP ($EXTERNES destination(s) externe(s))"
battement
