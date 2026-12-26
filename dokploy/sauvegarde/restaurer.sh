#!/bin/bash
# Restauration de Wisal (service « sauvegarde » du compose Dokploy) — guide : docs/09-deploiement.md § 13.4 et 13.5.
#
#   wisal-restauration liste                                    photographies disponibles
#   wisal-restauration essai   [--photographie ID] [--bases …]  répétition mensuelle : restaure dans des bases temporaires,
#                                                               compare avec la production, supprime ; rien n'est modifié
#   wisal-restauration bases   [--photographie ID] [--bases …]  remplace les bases (wisal, openfga et umami par défaut)
#   wisal-restauration fichiers [--photographie ID]             remplace les photos et documents (volume en écriture, root)
#   wisal-restauration revenir                                  annule la dernière restauration des bases (remet *_avant_*)
#   wisal-restauration purger                                   supprime les bases d'avant et les restes, une fois tout vérifié
#   Options : --photographie ID (défaut : latest), --bases "wisal openfga", --depot s3 (copie S3 au lieu du Storage Space),
#             --separement (accepte wisal sans openfga, ou l'inverse : comptes et droits seront de deux dates)
#
# « bases » ne touche à la production qu'à la fin. Chaque base est restaurée À CÔTÉ, dans une base neuve et vide (jamais
# « pg_restore --clean » : il garde les objets créés par une migration plus récente et laisse un mélange de deux dates),
# contrôlée, puis toutes prennent leur place en UNE transaction. Un échec avant ce moment laisse la production intacte.
# L'ancienne base est gardée sous le nom <base>_avant_<date> jusqu'à « purger ». Place libre contrôlée avant de commencer.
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
# Noms réglables pour les tests seulement (mêmes variables que dokploy/umami/base.sh)
PRINCIPALE="${UMAMI_BASE_PRINCIPALE:-wisal}"; AUTORISATIONS="${UMAMI_BASE_AUTORISATIONS:-openfga}"
ATTENTE="${RESTAURATION_ATTENTE_S:-60}"
PREFIXE="${BACKUP_S3_PREFIX:-wisal}"
JOURNAL="$RACINE/journal.log"
STAMP="$(date -u +%Y%m%d_%H%M%S)"
PHOTO=latest; CHOIX_DEPOT=externe; SEPAREMENT=0

aide() { sed -n '2,12p' "$0" | sed 's/^# \{0,1\}//'; }
log() { printf '%s restauration %s\n' "$(date -u +%FT%TZ)" "$*" | tee -a "$JOURNAL"; }
refus() { log "REFUS : $*" >&2; exit 1; }

ACTION="${1:-}"; [ $# -gt 0 ] && shift
while [ $# -gt 0 ]; do
  if [ "$1" = --separement ]; then SEPAREMENT=1; shift; continue; fi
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
case "$ACTION" in liste|essai|bases|fichiers|revenir|purger) ;; -h|--aide|aide) aide; exit 0 ;; *) aide; exit 2 ;; esac
[[ "$PHOTO" =~ ^(latest|[0-9a-f]{8,64})$ ]] || { echo "--photographie : identifiant donné par « wisal-restauration liste »" >&2; exit 2; }
for base in $BASES; do [[ "$base" =~ ^[a-z][a-z0-9_]{0,30}$ ]] || { echo "--bases : nom invalide « $base »" >&2; exit 2; }; done
mkdir -p "$RACINE"
if [ "$(id -u)" = 0 ]; then
  # « fichiers » tourne en root dans le volume des sauvegardes : un verrou ou un journal laissé à root bloquerait la
  # sauvegarde suivante (utilisateur 1000)
  for f in "$JOURNAL" "$RACINE/.verrou-sauvegarde"; do [ -e "$f" ] || : > "$f"; chown 1000:1000 "$f"; done
fi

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

# Services encore connectés aux bases données
ouvertes() {
  local noms; noms=$(printf "'%s'\n" $1 | paste -sd, -)
  sql "select distinct datname || ' (' || coalesce(nullif(application_name, ''), usename::text) || ')' from pg_stat_activity where datname in ($noms) and backend_type = 'client backend' and pid <> pg_backend_pid()"
}
# Dernier contrôle avant de renommer : laisse un court délai à un service qui se ferme, sinon refuse
sans_connexion() {
  local reste fin=$((SECONDS + ATTENTE)) dit=0
  while reste=$(ouvertes "$1"); [ -n "$reste" ]; do
    [ $dit = 1 ] || { log "service reconnecté : $(tr '\n' ' ' <<<"$reste"): l'arrêter maintenant (docker stop), attente de $ATTENTE s"; dit=1; }
    [ $SECONDS -lt $fin ] || refus "service toujours reconnecté : $(tr '\n' ' ' <<<"$reste"): l'arrêter, puis recommencer"
    sleep 1
  done
}

# ------------------------------------------------------------------ Bases d'avant : y revenir, ou les supprimer
alternatives=$(printf '%s' "$BASES" | tr -s ' ' '|')
if [ "$ACTION" = revenir ]; then
  verrouiller
  MARQUE=$(sql "select max(substring(datname from '_avant_([0-9]{8}_[0-9]{6})\$')) from pg_database where datname ~ '^($alternatives)_avant_[0-9]{8}_[0-9]{6}\$'")
  [ -n "$MARQUE" ] || refus "aucune base d'avant restauration"
  retour=""; for base in $BASES; do if existe "${base}_avant_$MARQUE"; then retour="$retour $base"; fi; done
  retour="${retour# }"
  # Restaurées ensemble, elles reviennent ensemble ; une restauration faite avec --separement s'annule seule
  if [ $SEPAREMENT = 0 ]; then
    for base in "$PRINCIPALE" "$AUTORISATIONS"; do
      if existe "${base}_avant_$MARQUE"; then case " $retour " in *" $base "*) ;; *)
        refus "$PRINCIPALE et $AUTORISATIONS reviennent ensemble (comptes et droits de la même date) : retirer --bases, ou --separement en connaissance de cause" ;; esac; fi
    done
  fi
  concernees="$retour"; for base in $retour; do concernees="$concernees ${base}_avant_$MARQUE"; done
  connexions=$(ouvertes "$concernees")
  [ -z "$connexions" ] || refus "bases encore utilisées : $(tr '\n' ' ' <<<"$connexions"): arrêter worker, api, umami et openfga, et fermer toute session ouverte sur une base *_avant_*"
  confirmer REVENIR "Les bases « $retour » vont reprendre l'état d'avant la restauration du $MARQUE UTC. Ce qui a été saisi depuis cette restauration ne sera plus visible (bases gardées : *_annulee_$STAMP). Les fichiers ne changent pas."
  sans_connexion "$concernees"
  {
    echo "begin;"
    for base in $retour; do
      if existe "$base"; then echo "alter database $base rename to ${base}_annulee_$STAMP;"; fi
      echo "alter database ${base}_avant_$MARQUE rename to $base;"
    done
    echo "commit;"
  } | psql -X -q -v ON_ERROR_STOP=1 -d postgres -f - || refus "renommage refusé par PostgreSQL (raison ci-dessus) : aucune base n'a changé"
  log "restauration du $MARQUE annulée : $retour. Bases retirées gardées : *_annulee_$STAMP"
  echo "Suite : umami-init, Redis, puis Deploy (docs/09 § 13.4). Une fois tout vérifié : wisal-restauration purger"
  exit 0
fi
if [ "$ACTION" = purger ]; then
  verrouiller
  anciennes=$(sql "select datname from pg_database where datname ~ '^($alternatives)_((avant|annulee)_[0-9]{8}_[0-9]{6}|restauration|essai)\$' order by 1")
  [ -n "$anciennes" ] || { echo "Aucune base d'avant restauration."; exit 0; }
  confirmer SUPPRIMER "Bases d'avant la restauration et restes d'opérations interrompues, supprimés définitivement :
$anciennes"
  for base in $anciennes; do dropdb "$base"; log "base $base supprimée"; done
  exit 0
fi

# ------------------------------------------------------------------ Dépôt et photographie
[ -n "${BACKUP_RESTIC_PASSWORD:-}" ] || refus "BACKUP_RESTIC_PASSWORD absent (mot de passe du dépôt, copie hors ligne)"
export RESTIC_PASSWORD="$BACKUP_RESTIC_PASSWORD" RESTIC_CACHE_DIR="$RACINE/.cache-restic" RESTIC_PROGRESS_FPS=0.016
# En root, cache à part : des fichiers de root dans celui des sauvegardes le rendraient illisible à la nuit suivante
[ "$(id -u)" != 0 ] || export RESTIC_CACHE_DIR=/tmp/.cache-restic
unset BACKUP_RESTIC_PASSWORD
case "$CHOIX_DEPOT" in
  externe) DEPOT="$EXTERNE/wisal-restic" ;;
  s3)
    if [ -z "${BACKUP_S3_ENDPOINT:-}" ] || [ -z "${BACKUP_S3_BUCKET:-}" ]; then refus "variables BACKUP_S3_* absentes"; fi
    export AWS_ACCESS_KEY_ID="${BACKUP_S3_ACCESS_KEY:-}" AWS_SECRET_ACCESS_KEY="${BACKUP_S3_SECRET_KEY:-}" AWS_DEFAULT_REGION="${BACKUP_S3_REGION:-}"
    DEPOT="s3:${BACKUP_S3_ENDPOINT%/}/$BACKUP_S3_BUCKET/$PREFIXE-restic" ;;
  *) echo "--depot : externe ou s3" >&2; exit 2 ;;
esac
# --no-lock : la lecture n'écrit aucun verrou, le dépôt peut donc être monté en lecture seule
r() { restic -r "$DEPOT" --no-lock "$@"; }
FILTRE=(--host wisal --tag nocturne)
# « incomplete » : des fichiers n'avaient pas pu être lus cette nuit-là. Montrée, jamais choisie par « latest »
if [ "$ACTION" = liste ]; then r snapshots "${FILTRE[@]}" --tag incomplete --compact; exit 0; fi

# « latest » est remplacé tout de suite par un identifiant : la même photographie sert du début à la fin
if [ "$PHOTO" = latest ]; then photos=$(r snapshots "${FILTRE[@]}" --json); else photos=$(r snapshots --json "$PHOTO"); fi
# Une photographie par ligne, la plus récente en dernier (chaque objet commence par sa date)
derniere() { sed -e 's/^\[//' -e 's/},{"time"/}\n{"time"/g' | sort | tail -n 1; }
identifiant() { sed -n 's/.*"short_id":"\([0-9a-f]*\)".*/\1/p'; }
horodatage() { sed -n 's/.*"time":"\([0-9T:-]*\).*/\1/p'; }
photos=$(derniere <<<"$photos"); ID=$(identifiant <<<"$photos"); DATE=$(horodatage <<<"$photos")
[ -n "$ID" ] || refus "photographie « $PHOTO » introuvable dans $DEPOT"
if [ "$PHOTO" = latest ]; then
  autre=$(r snapshots --host wisal --tag incomplete --json); autre=$(derniere <<<"$autre")
  # Un seul fichier illisible, et « latest » recule d'une nuit à chaque échec : le dire, les bases plus récentes sont entières
  [[ ! "$(horodatage <<<"$autre")" > "$DATE" ]] || log "ATTENTION : photographie incomplète plus récente, $(identifiant <<<"$autre") ($(horodatage <<<"$autre")). Ses bases sont entières ; pour elles : --photographie $(identifiant <<<"$autre")"
fi
verrouiller

# ------------------------------------------------------------------ Fichiers
if [ "$ACTION" = fichiers ]; then
  if [ "$RACINE" = /sauvegardes ] && ! grep -q ' /sauvegardes ' /proc/mounts; then
    refus "volume des sauvegardes non monté ici : une sauvegarde pourrait tourner en même temps ; utiliser la commande complète du guide (§ 13.4)"
  fi
  if ! ( : > "$STOCKAGE/.essai-ecriture" ) 2>/dev/null; then refus "$STOCKAGE est en lecture seule ici : utiliser la commande « docker run » du guide (§ 13.4)"; fi
  rm -f "$STOCKAGE/.essai-ecriture"
  # --delete retire ce qui n'est pas dans la photographie : jamais à partir d'une photographie sans fichiers
  contenu=$(r ls "$ID" "$STOCKAGE" --recursive --long | awk '$1 ~ /^-/' | wc -l | tr -d ' ')
  [ "$contenu" -gt 0 ] || refus "la photographie $ID ne contient aucun fichier de $STOCKAGE"
  quarantaine=$(find "$STOCKAGE/quarantaine" -type f 2>/dev/null | wc -l | tr -d ' ') || true
  retrait=(--delete)
  if grep -q '"tags":\[[^]]*"incomplete"' <<<"$photos"; then
    retrait=()  # un fichier absent de la photographie a pu être seulement illisible : ne rien effacer
    confirmer RESTAURER "Photographie INCOMPLÈTE $ID ($DATE) : des fichiers n'avaient pas pu être lus, ou la sauvegarde s'est arrêtée avant la fin. Ses $contenu fichiers vont être rétablis ; aucun fichier ajouté depuis n'est retiré, et la liste des manquants est dans le journal de cette nuit-là."
  else confirmer RESTAURER "Les photos et documents vont revenir à l'état du $DATE (photographie $ID, $contenu fichiers).
Effacés définitivement : tout ce qui a été ajouté depuis, les vignettes (à recréer ensuite) et le dossier quarantaine/ ($quarantaine fichier(s)).
AUCUNE copie des fichiers actuels n'est gardée : seul un instantané netcup permet de revenir en arrière. Ne continuer que s'il vient d'être fait."; fi
  DEBUT=$SECONDS
  code=0; r restore "$ID" --target "$CIBLE" --include "$STOCKAGE" ${retrait[@]+"${retrait[@]}"} > /dev/null || code=$?
  if [ "$(id -u)" = 0 ]; then chown -R 1000:1000 "$STOCKAGE"; fi
  [ "$code" -eq 0 ] || refus "fichiers rétablis EN PARTIE seulement (code restic $code) : relancer la même commande, ou choisir une autre photographie. Ne pas redémarrer le site avant"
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
[ -n "$BASES" ] || refus "aucune base à restaurer dans la photographie $ID"
# Comptes et droits doivent être de la même date : un droit d'un compte disparu, ou un compte sans ses droits, sinon
contient() { case " $BASES " in *" $1 "*) return 0 ;; *) return 1 ;; esac; }
if [ "$ACTION" = bases ] && [ $SEPAREMENT = 0 ]; then
  ensemble=0; for base in "$PRINCIPALE" "$AUTORISATIONS"; do if contient "$base"; then ensemble=$((ensemble + 1)); fi; done
  if [ $ensemble = 1 ]; then
    refus "$PRINCIPALE et $AUTORISATIONS se restaurent ensemble (comptes et droits de la même date) ; pour une seule, en connaissance de cause : --separement"
  fi
fi
# Place libre sur le disque de PostgreSQL, lue par PostgreSQL lui-même (ce conteneur ne voit pas son volume). Besoin : pour
# chaque base, le plus grand entre sa taille actuelle et deux fois son vidage (index), plus 1 Go pour les journaux.
place_libre_ko() {
  [ -z "${RESTAURATION_PLACE_LIBRE_KO:-}" ] || { echo "$RESTAURATION_PLACE_LIBRE_KO"; return 0; }
  sql "create temp table e(l text); do \$\$ begin execute format('copy e from program %L', 'df -Pk ' || quote_literal(current_setting('data_directory')) || ' | tail -n 1'); end \$\$; select (regexp_split_to_array(trim(l), '\\s+'))[4] from e limit 1" | grep -E '^[0-9]+$'
}
besoin=$((1024 * 1024)); noms_sql=$(printf "'%s'\n" $BASES | paste -sd, -)
tailles=$(sql "select datname || ' ' || pg_database_size(datname) / 1024 from pg_database where datname in ($noms_sql)")
vidages=$(r ls "$ID" "$RACINE/bases" --long)
for base in $BASES; do
  actuelle=$(awk -v b="$base" '$1 == b { print $2 }' <<<"$tailles")
  vidage=$(awk -v f="/bases/$base.dump" 'index($NF, f) && substr($NF, length($NF) - length(f) + 1) == f { printf "%d", $4 / 512 }' <<<"$vidages")
  [ "${actuelle:-0}" -ge "${vidage:-0}" ] || actuelle=$vidage
  besoin=$((besoin + ${actuelle:-0}))
done
libre=$(place_libre_ko) || refus "place libre du disque de PostgreSQL illisible : la vérifier (df -h) avant de continuer"
[ "$libre" -ge "$besoin" ] || refus "place libre insuffisante sur le disque de PostgreSQL : $((libre / 1024)) Mo libres, $((besoin / 1024)) Mo nécessaires (un disque plein arrête la base). Faire de la place, ou « purger » d'anciennes bases"
case " $BASES " in *" $AUDIENCE "*)
  [ "$(sql "select count(*) from pg_roles where rolname = '$AUDIENCE'")" = 1 ] || refus "rôle « $AUDIENCE » absent : lancer d'abord umami-init (docs/09 § 13.4)" ;;
esac
if [ "$ACTION" = bases ]; then
  connexions=$(ouvertes "$BASES")
  [ -z "$connexions" ] || refus "bases encore utilisées : $(tr '\n' ' ' <<<"$connexions"): arrêter worker, api, umami et openfga"
  confirmer RESTAURER "Les bases « $BASES » vont revenir à l'état du $DATE UTC (photographie $ID). Tout ce qui a été saisi depuis ne sera plus visible."
fi
trap fin EXIT
# Lignes écrites depuis toujours dans chaque base : comparé juste avant la bascule, pour voir ce qui serait arrivé entre-temps
ecritures() {
  local base
  for base in $BASES; do
    if existe "$base"; then echo "$base $(psql -X -v ON_ERROR_STOP=1 -At -d "$base" -c 'select coalesce(sum(n_tup_ins + n_tup_upd + n_tup_del), 0) from pg_stat_user_tables')"; fi
  done
}
[ "$ACTION" = essai ] || ECRITURES=$(ecritures)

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

sans_connexion "$BASES"
changees=$(ecritures | diff - <(printf '%s\n' "$ECRITURES") | sed -n 's/^< \([^ ]*\) .*/\1/p' | paste -sd' ' -) || true
[ -z "$changees" ] || log "ATTENTION : écriture arrivée pendant la restauration dans : $changees. Elle n'est plus que dans la base *_avant_$STAMP ; chercher quel service n'était pas arrêté"
sans_connexion "$BASES"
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
echo "Mauvaise photographie ? « wisal-restauration revenir » remet les bases d'avant, services arrêtés."
