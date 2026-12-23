#!/bin/bash
# Restauration de Wisal (service « sauvegarde » du compose Dokploy) — guide : docs/09-deploiement.md § 13.4 et 13.5.
#
#   wisal-restauration liste                                    photographies disponibles
#   wisal-restauration essai   [--photographie ID] [--bases …]  répétition mensuelle : restaure dans des bases temporaires,
#                                                               compare avec la production, supprime ; rien n'est modifié
#   wisal-restauration bases   [--photographie ID] [--bases …]  remplace les bases (wisal, openfga et umami par défaut)
#   wisal-restauration fichiers [--photographie ID]             remplace les photos et documents (volume en écriture, root)
#   wisal-restauration purger                                   supprime les bases d'avant la restauration, une fois tout vérifié
#   Options : --photographie ID (défaut : latest), --bases "wisal openfga", --depot s3 (copie S3 au lieu du Storage Space)
#
# « bases » ne touche à la production qu'à la fin. Chaque base est restaurée À CÔTÉ, dans une base neuve et vide (jamais
# « pg_restore --clean » : il garde les objets créés par une migration plus récente et laisse un mélange de deux dates),
# contrôlée, puis toutes prennent leur place en UNE transaction. Un échec avant ce moment laisse la production intacte.
# L'ancienne base est gardée sous le nom <base>_avant_<date> jusqu'à « purger ».
# Propriétaires : wisal et openfga appartiennent au rôle wisal (--no-owner) ; umami garde les siens (rôle umami), sinon
# Umami ne peut plus lire ses tables. CONNECT est retiré à PUBLIC sur wisal et openfga, comme le fait umami-init.
# Codes de sortie : 0 réussite, 1 refus ou échec, 2 mauvaise utilisation.
# Listes de bases séparées par des espaces, noms contrôlés plus bas : découpage voulu
# shellcheck disable=SC2086
set -Eeuo pipefail
umask 077

RACINE="${SAUVEGARDE_RACINE:-/sauvegardes}"
STOCKAGE="${SAUVEGARDE_STOCKAGE:-/donnees/storage}"
EXTERNE="${SAUVEGARDE_EXTERNE:-/externe}"
CIBLE="${RESTAURATION_CIBLE:-/}"
BASES="${SAUVEGARDE_BASES:-wisal openfga umami}"
AUDIENCE="${UMAMI_ROLE:-umami}"
PREFIXE="${BACKUP_S3_PREFIX:-wisal}"
JOURNAL="$RACINE/journal.log"
STAMP="$(date -u +%Y%m%d_%H%M%S)"
PHOTO=latest; CHOIX_DEPOT=externe

aide() { sed -n '2,10p' "$0" | sed 's/^# \{0,1\}//'; }
log() { printf '%s restauration %s\n' "$(date -u +%FT%TZ)" "$*" | tee -a "$JOURNAL"; }
refus() { log "REFUS : $*" >&2; exit 1; }

ACTION="${1:-}"; [ $# -gt 0 ] && shift
while [ $# -gt 0 ]; do
  case "$1" in
    --photographie|--bases|--depot) [ -n "${2:-}" ] || { aide; exit 2; } ;;
    *) echo "option inconnue : $1" >&2; aide; exit 2 ;;
  esac
  case "$1" in
    --photographie) PHOTO="$2" ;;
    --bases) BASES="$2" ;;
    --depot) CHOIX_DEPOT="$2" ;;
  esac
  shift 2
done
case "$ACTION" in liste|essai|bases|fichiers|purger) ;; -h|--aide|aide) aide; exit 0 ;; *) aide; exit 2 ;; esac
[[ "$PHOTO" =~ ^(latest|[0-9a-f]{8,64})$ ]] || { echo "--photographie : identifiant donné par « wisal-restauration liste »" >&2; exit 2; }
for base in $BASES; do [[ "$base" =~ ^[a-z][a-z0-9_]{0,30}$ ]] || { echo "--bases : nom invalide « $base »" >&2; exit 2; }; done
mkdir -p "$RACINE"

sql() { psql -X -v ON_ERROR_STOP=1 -At -d postgres -c "$1"; }
existe() { [ "$(sql "select count(*) from pg_database where datname = '$1'")" = 1 ]; }
confirmer() { # $1 : mot à taper ; $2 : ce qui va se passer
  local saisie=""
  printf '%s\nPour confirmer, tapez exactement : %s\n> ' "$2" "$1"
  read -r saisie || true
  [ "$saisie" = "$1" ] || { echo "Annulé : rien n'a été modifié."; exit 1; }
}
verrouiller() { # même verrou que wisal-sauvegarde : jamais de sauvegarde pendant une restauration
  exec 9>>"$RACINE/.verrou-sauvegarde"
  flock -n 9 || refus "une sauvegarde ou une restauration est déjà en cours"
}

# ------------------------------------------------------------------ Bases d'avant, à supprimer après vérification
if [ "$ACTION" = purger ]; then
  verrouiller
  motif="^($(printf '%s' "$BASES" | tr -s ' ' '|'))_avant_[0-9]{8}_[0-9]{6}\$"
  anciennes=$(sql "select datname from pg_database where datname ~ '$motif' order by 1")
  [ -n "$anciennes" ] || { echo "Aucune base d'avant restauration."; exit 0; }
  confirmer SUPPRIMER "Bases d'avant la restauration, supprimées définitivement :
$anciennes"
  for base in $anciennes; do dropdb "$base"; log "base $base supprimée"; done
  exit 0
fi

# ------------------------------------------------------------------ Dépôt et photographie
[ -n "${BACKUP_RESTIC_PASSWORD:-}" ] || refus "BACKUP_RESTIC_PASSWORD absent (mot de passe du dépôt, copie hors ligne)"
export RESTIC_PASSWORD="$BACKUP_RESTIC_PASSWORD" RESTIC_CACHE_DIR="$RACINE/.cache-restic" RESTIC_PROGRESS_FPS=0.016
unset BACKUP_RESTIC_PASSWORD
case "$CHOIX_DEPOT" in
  externe) DEPOT="$EXTERNE/wisal-restic" ;;
  s3)
    [ -n "${BACKUP_S3_ENDPOINT:-}" ] && [ -n "${BACKUP_S3_BUCKET:-}" ] || refus "variables BACKUP_S3_* absentes"
    export AWS_ACCESS_KEY_ID="${BACKUP_S3_ACCESS_KEY:-}" AWS_SECRET_ACCESS_KEY="${BACKUP_S3_SECRET_KEY:-}" AWS_DEFAULT_REGION="${BACKUP_S3_REGION:-}"
    DEPOT="s3:${BACKUP_S3_ENDPOINT%/}/$BACKUP_S3_BUCKET/$PREFIXE-restic" ;;
  *) echo "--depot : externe ou s3" >&2; exit 2 ;;
esac
# --no-lock : la lecture n'écrit aucun verrou, le dépôt peut donc être monté en lecture seule
r() { restic -r "$DEPOT" --no-lock "$@"; }
FILTRE=(--host wisal --tag nocturne)
if [ "$ACTION" = liste ]; then r snapshots "${FILTRE[@]}" --compact; exit 0; fi

# « latest » est remplacé tout de suite par un identifiant : la même photographie sert du début à la fin
if [ "$PHOTO" = latest ]; then photos=$(r snapshots "${FILTRE[@]}" --json); else photos=$(r snapshots --json "$PHOTO"); fi
# Une photographie par ligne, la plus récente en dernier (chaque objet commence par sa date)
photos=$(printf '%s' "$photos" | sed -e 's/^\[//' -e 's/},{"time"/}\n{"time"/g' | sort | tail -n 1)
ID=$(printf '%s' "$photos" | sed -n 's/.*"short_id":"\([0-9a-f]*\)".*/\1/p')
DATE=$(printf '%s' "$photos" | sed -n 's/.*"time":"\([0-9T:-]*\).*/\1/p')
[ -n "$ID" ] || refus "photographie « $PHOTO » introuvable dans $DEPOT"
verrouiller

# ------------------------------------------------------------------ Fichiers
if [ "$ACTION" = fichiers ]; then
  if ! ( : > "$STOCKAGE/.essai-ecriture" ) 2>/dev/null; then refus "$STOCKAGE est en lecture seule ici : utiliser la commande « docker run » du guide (§ 13.4)"; fi
  rm -f "$STOCKAGE/.essai-ecriture"
  # --delete retire ce qui n'est pas dans la photographie : jamais à partir d'une photographie sans fichiers
  contenu=$(r ls "$ID" "$STOCKAGE" --recursive --long | awk '$1 ~ /^-/' | wc -l | tr -d ' ')
  [ "$contenu" -gt 0 ] || refus "la photographie $ID ne contient aucun fichier de $STOCKAGE"
  confirmer RESTAURER "Les photos et documents vont revenir à l'état du $DATE (photographie $ID, $contenu fichiers). Ce qui a été ajouté depuis est retiré."
  DEBUT=$SECONDS
  r restore "$ID" --target "$CIBLE" --include "$STOCKAGE" --delete > /dev/null
  if [ "$(id -u)" = 0 ]; then chown -R 1000:1000 "$STOCKAGE"; fi
  log "fichiers restaurés depuis $ID ($DATE) : $contenu fichiers en $((SECONDS - DEBUT)) s"
  exit 0
fi

# ------------------------------------------------------------------ Bases
SUFFIXE=_restauration; [ "$ACTION" = essai ] && SUFFIXE=_essai
fin() {
  local code=$?
  nettoyer
  [ "$code" -eq 0 ] || log "ÉCHEC (code $code) : bases de production inchangées"
}
nettoyer() { local base; for base in $BASES; do dropdb --if-exists --force "$base$SUFFIXE" >/dev/null 2>&1 || true; done; }

# Lignes par table (hors extensions), pour comparer deux bases
COMPTE="select n.nspname || '.' || c.relname || ' ' || (xpath('/row/c/text()', query_to_xml(format('select count(*) as c from %I.%I', n.nspname, c.relname), false, true, '')))[1]::text
  from pg_class c join pg_namespace n on n.oid = c.relnamespace
  where c.relkind = 'r' and n.nspname !~ '^(pg_|information_schema)' and not exists (select from pg_depend d where d.classid = 'pg_class'::regclass and d.objid = c.oid and d.deptype = 'e') order by 1"
compter() { psql -X -v ON_ERROR_STOP=1 -At -d "$1" -c "$COMPTE"; }

presentes=$(r ls "$ID" "$RACINE/bases")
a_restaurer=""
for base in $BASES; do
  if grep -q "/bases/$base\.dump\$" <<<"$presentes"; then a_restaurer="$a_restaurer $base"
  elif [ "$base" = "$AUDIENCE" ]; then log "$base absente de la photographie $ID (antérieure à la mesure d'audience) : base laissée telle quelle"
  else refus "$base absente de la photographie $ID"; fi
done
BASES="${a_restaurer# }"
case " $BASES " in *" $AUDIENCE "*)
  [ "$(sql "select count(*) from pg_roles where rolname = '$AUDIENCE'")" = 1 ] || refus "rôle « $AUDIENCE » absent : lancer d'abord umami-init (docs/09 § 13.4)" ;;
esac
if [ "$ACTION" = bases ]; then
  liste_sql=$(printf "'%s'\n" $BASES | paste -sd, -)
  ouvertes() { sql "select distinct datname || ' (' || coalesce(nullif(application_name, ''), usename::text) || ')' from pg_stat_activity where datname in ($liste_sql) and backend_type = 'client backend' and pid <> pg_backend_pid()"; }
  connexions=$(ouvertes)
  [ -z "$connexions" ] || refus "bases encore utilisées : $(tr '\n' ' ' <<<"$connexions"): arrêter worker, api, umami et openfga"
  confirmer RESTAURER "Les bases « $BASES » vont revenir à l'état du $DATE UTC (photographie $ID). Tout ce qui a été saisi depuis ne sera plus visible."
fi
trap fin EXIT

for base in $BASES; do
  DEBUT=$SECONDS; neuve="$base$SUFFIXE"
  proprietaire="${PGUSER:-wisal}"; options=(--exit-on-error --no-owner)
  if [ "$base" = "$AUDIENCE" ]; then proprietaire="$AUDIENCE"; options=(--exit-on-error); fi
  dropdb --if-exists --force "$neuve" 2>/dev/null
  createdb -T template0 -O "$proprietaire" "$neuve"
  r dump "$ID" "$RACINE/bases/$base.dump" | pg_restore -d "$neuve" "${options[@]}"
  psql -X -q -v ON_ERROR_STOP=1 -d "$neuve" -c 'analyze'
  if [ "$base" = "$AUDIENCE" ]; then
    etrangeres=$(psql -X -At -d "$neuve" -c "select count(*) from pg_class c where relnamespace = 'public'::regnamespace and relkind in ('r', 'p', 'S', 'v', 'm') and pg_get_userbyid(relowner) <> '$AUDIENCE' and not exists (select from pg_depend d where d.objid = c.oid and d.deptype = 'e')")
    [ "$etrangeres" = 0 ] || refus "$base : $etrangeres table(s) n'appartiennent pas au rôle $AUDIENCE"
  else sql "revoke connect on database $neuve from public" > /dev/null; fi
  compter "$neuve" > "$RACINE/.compte-restauration"
  log "$base : $(wc -l < "$RACINE/.compte-restauration" | tr -d ' ') tables, $(awk '{ n += $2 } END { print n + 0 }' "$RACINE/.compte-restauration") lignes, restaurée en $((SECONDS - DEBUT)) s depuis $ID ($DATE)"
  if [ "$ACTION" = essai ] && existe "$base"; then
    ecarts=$(compter "$base" | diff - "$RACINE/.compte-restauration" | grep '^[<>]' || true)
    if [ -z "$ecarts" ]; then log "$base : mêmes nombres de lignes qu'en production"
    else log "$base : écarts avec la production (normaux pour ce qui a changé depuis la sauvegarde ; < production, > sauvegarde)"; printf '%s\n' "$ecarts" | head -n 20; fi
  fi
  rm -f "$RACINE/.compte-restauration"
done
if [ "$ACTION" = essai ]; then log "essai de restauration réussi (rien n'a été modifié)"; exit 0; fi

# Mise en place de toutes les bases en une transaction : wisal et openfga ne peuvent pas être de deux dates différentes
{
  echo "begin;"
  for base in $BASES; do
    if existe "$base"; then echo "alter database $base rename to ${base}_avant_$STAMP;"; fi
    echo "alter database $base$SUFFIXE rename to $base;"
  done
  echo "commit;"
} > "$RACINE/.bascule.sql"
psql -X -q -v ON_ERROR_STOP=1 -d postgres -f "$RACINE/.bascule.sql"
rm -f "$RACINE/.bascule.sql"
trap - EXIT
log "bases en place : $BASES (état du $DATE UTC). Anciennes bases gardées : *_avant_$STAMP"
echo "Suite (docs/09 § 13.4) : fichiers, umami-init, Redis, puis Deploy. Une fois tout vérifié : wisal-restauration purger"
