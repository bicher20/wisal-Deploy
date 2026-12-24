#!/usr/bin/env bash
# Prépare la mise à jour de l'API SUR LE SERVEUR, pendant que l'ancienne API continue de répondre (docs/09 § 11.1).
#
#   bash ~/preparer-api.sh [--recette]             avant « Deploy » du Compose : garde l'image en service, construit la
#                                                  nouvelle, puis applique ses migrations. En cas d'échec, l'ancienne API
#                                                  reste en ligne et rien n'est à réparer
#   bash ~/preparer-api.sh --revenir [--recette]   après un Deploy raté : remet l'image gardée, sans rien reconstruire
#   Option : --migrations-verifiees  accepte une migration qui contient autre chose que de simples ajouts (l'ancienne API,
#            encore en ligne quelques minutes, peut alors répondre en erreur) : seulement si sa PR le dit
#
# Pourquoi : au Deploy, Docker arrête l'ancienne API avant que la nouvelle ne lance ses migrations. Une migration ou une
# construction en échec laisserait donc l'API coupée. Ici, les deux sont faites avant d'y toucher.
# Le dépôt lu est celui du dernier Deploy ; la version de l'API est celle de la branche d'environnement (versions.sh publier).
# Utilisateur : wisal (groupe docker). Codes : 0 prêt, 1 échec (ancienne API intacte), 2 mauvaise utilisation.
# Tests : tests/tester-versions.sh (faux Docker).
set -euo pipefail

SUFFIXE=""; REVENIR=0; VERIFIEES=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    --recette) SUFFIXE="-test" ;;
    --revenir) REVENIR=1 ;;
    --migrations-verifiees) VERIFIEES=1 ;;
    -h|--aide) sed -n '2,17p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "option inconnue : $1 (voir --aide)" >&2; exit 2 ;;
  esac
  shift
done
IMAGE="wisal-backend:dokploy$SUFFIXE"
GARDEE="wisal-backend:precedente$SUFFIXE"
erreur() { printf '✘ %s\n' "$*" >&2; exit 1; }
command -v docker >/dev/null 2>&1 || erreur "Docker introuvable : ce script se lance sur le serveur"

# Conteneur « api » de cette instance : reconnu par le nom de son image (production ou recette)
API=""
for id in $(docker ps -aq --filter label=com.docker.compose.service=api); do
  if [[ "$(docker inspect -f '{{.Config.Image}}' "$id")" == "$IMAGE" ]]; then API="$id"; break; fi
done
[[ -n "$API" ]] || erreur "aucune API $IMAGE sur ce serveur : première installation, utiliser directement Deploy dans Dokploy"
etiquette() { docker inspect -f "{{index .Config.Labels \"com.docker.compose.$1\"}}" "$API"; }
PROJET="$(etiquette project)"; FICHIER="$(etiquette project.config_files)"
[[ -n "$PROJET" && -r "$FICHIER" ]] || erreur "fichier du Compose illisible (${FICHIER:-inconnu}) : lancer avec sudo"
compose() { docker compose -p "$PROJET" -f "$FICHIER" "$@"; }

if [[ $REVENIR == 1 ]]; then
  docker image inspect "$GARDEE" >/dev/null 2>&1 || erreur "aucune image gardée ($GARDEE) : revenir par versions.sh retour (docs/09 § 12)"
  [[ "$(docker image inspect -f '{{.Id}}' "$GARDEE")" != "$(docker inspect -f '{{.Image}}' "$API")" ]] \
    || erreur "l'image gardée est déjà celle qui tourne : revenir plus loin par versions.sh retour (docs/09 § 12)"
  docker tag "$GARDEE" "$IMAGE"
  compose up -d --no-build --no-deps api worker
  echo "✔ Image précédente remise en service (API et worker). La base n'a pas été modifiée."
  echo "À faire ensuite, sinon le prochain Deploy remettra la version retirée : versions.sh retour, pr, publier (docs/09 § 12)."
  echo "API_REVENUE"; exit 0
fi

ancienne="$(docker inspect -f '{{.Image}}' "$API")"
sante() { docker inspect -f '{{if .State.Health}}{{.State.Health.Status}}{{else}}{{.State.Status}}{{end}}' "$API"; }
# État lu maintenant, avant la construction et la migration, qui peuvent ralentir l'API en service sans la mettre en cause
depart="$(sante)"
annuler() { docker tag "$ancienne" "$IMAGE"; erreur "$1. Rien n'a changé pour l'API en service ; ne pas cliquer sur Deploy."; }
echo "Construction de la nouvelle API (5 à 10 minutes)…"
compose build api || annuler "construction en échec"
if [[ "$(docker image inspect -f '{{.Id}}' "$IMAGE")" == "$ancienne" ]]; then
  echo "La version publiée est déjà celle qui tourne : rien à préparer."; echo "API_INCHANGEE"; exit 0
fi

# Migrations : comparées entre l'image en service et la nouvelle, sans réseau. Une lecture en échec ou vide arrête tout :
# elle ne doit jamais passer pour « rien de nouveau » ou « aucun risque ». Un retour chariot seul finit une ligne, comme pour
# PostgreSQL : l'effacer collerait l'instruction suivante au commentaire qui précède.
lire_image() { docker run --rm --network none --entrypoint "$2" "$1" "${@:3}" | tr '\r' '\n'; }
# Une ligne « nom empreinte » par migration
liste() {
  local lignes; lignes="$(lire_image "$1" sh -c 'cd drizzle && sha256sum -- *.sql')" || return 1
  awk 'NF == 2 && $1 ~ /^[0-9a-f]+$/ { sub(/^\*/, "", $2); print $2, $1; n++ } END { exit n ? 0 : 1 }' <<<"$lignes" | LC_ALL=C sort
}
anciennes="$(liste "$ancienne")" || annuler "liste des migrations de l'image en service illisible"
toutes="$(liste "$IMAGE")" || annuler "liste des migrations de la nouvelle image illisible"
modifiees="$(awk 'NR == FNR { e[$1] = $2; next } ($1 in e) && e[$1] != $2 { print $1 }' <(printf '%s\n' "$anciennes") <(printf '%s\n' "$toutes"))"
nouvelles="$(awk 'NR == FNR { e[$1] = 1; next } !($1 in e) { print $1 }' <(printf '%s\n' "$anciennes") <(printf '%s\n' "$toutes"))"
if [[ -n "$modifiees" && $VERIFIEES == 0 ]]; then
  annuler "migration déjà appliquée dont le contenu a changé, elle ne sera pas rejouée : $(tr '\n' ' ' <<<"$modifiees")(lire sa PR)"
fi

# Instructions d'une migration qui ne sont PAS de simples ajouts sans effet sur l'ancienne API ; rien si tout est sûr.
# Liste courte de ce qui est accepté, tout le reste est montré : CREATE TABLE, CREATE TYPE … AS ENUM, index non unique,
# de colonnes ou de champs JSON, ADD COLUMN facultative ou avec valeur par défaut, ADD VALUE, COMMENT ON ; sur une table
# créée par la même migration, toute contrainte et tout index ; sur une colonne ajoutée par elle, la clé étrangère seulement.
# Commentaires et textes sont écartés avant lecture.
# shellcheck disable=SC2016  # programme awk
ANALYSE='
function cle(x) { gsub(/"/, "", x); sub(/^public\./, "", x); return x }
function masque(x) { gsub(/"[^"]*"/, "\"\"", x); return x }
function mot(x) { match(x, /^[^ (]+/); return substr(x, 1, RLENGTH) }
function sauter(x) { x = substr(x, RLENGTH + 1); sub(/^ /, "", x); return x }
function action_sure(t, a,   m, c, k, i, l, x, d) {
  m = masque(a)
  if ((t in neuve) && m ~ /^add /) return 1
  if (m ~ /^add column /) {
    k = (m ~ /^add column if not exists /); sub(/^add column (if not exists )?/, "", a); c = cle(mot(a))
    m = masque(a) " "
    if (m ~ /[^a-z0-9_](unique|check|primary|generated|exclude)[^a-z0-9_]/) return 0
    # Un défaut non vide sur une clé étrangère : chaque ajout de l ancienne API viserait une ligne qui n existe pas.
    # Drizzle écrit la clé étrangère à part : une colonne qui a un tel défaut n est donc pas notée comme ajoutée
    d = (m ~ / default / && m !~ / default null /)
    if (d && m ~ /[^a-z0-9_]references[^a-z0-9_]/) return 0
    # Valeur obligatoire : il faut un défaut simple (texte, nombre, booléen, date du jour, identifiant). Une expression
    # peut donner une valeur vide : null::text, nullif, fonction
    if (m ~ /[^a-z0-9_]not null[^a-z0-9_]/) {
      if (m !~ / not null /) return 0
      gsub(/ not null /, " ", m)
      gsub(APOS APOS, "~", m)
      if (m !~ / default +(~|-?[0-9]+(\.[0-9]+)?|true|false|now\(\)|gen_random_uuid\(\)|current_timestamp|current_date) *(::[^ ]+ *)*$/) return 0
    } else if (m !~ / default / || m ~ / default (.*[^a-z0-9_])?null[^a-z0-9_]/) {
      # Type maison sans défaut, ou vide : un « domain » peut interdire le vide. Types courants et énumérations de cette migration
      mot(a); x = sauter(a); match(x, /^[^ (\[]+/); x = cle(substr(x, 1, RLENGTH))
      if (!(x in enumeration) && x !~ TYPES) return 0
    }
    if (!k && !d) ajoutee[t, c] = 1
    return 1
  }
  if (m ~ /^add constraint [^ ]+ foreign key ?\(/) {
    sub(/^add constraint [^ ]+ foreign key ?\(/, "", a); a = substr(a, 1, index(a, ")") - 1); k = split(a, l, ",")
    for (i = 1; i <= k; i++) { c = l[i]; gsub(/ /, "", c); if (!((t, cle(c)) in ajoutee)) return 0 }
    return k > 0
  }
  return 0
}
# Index : colonnes simples (avec tri ou classe d opérateur) ou champ JSON lu en texte, et condition sans fonction ni conversion.
# Une expression comme note::int ferait refuser les écritures de l ancienne API. Libre sur une table neuve.
function index_sur(x,   m, p, i, c, k, l) {
  sub(/^create index (concurrently )?(if not exists )?/, "", x)
  if (x !~ /^on /) { mot(x); x = sauter(x) }
  if (x !~ /^on /) return 0
  sub(/^on (only )?/, "", x); if (cle(mot(x)) in neuve) return 1
  mot(x); m = masque(sauter(x)); gsub(APOS APOS, "~", m); sub(/^using [a-z]+ ?/, "", m)
  if (substr(m, 1, 1) != "(") return 0
  p = 0; for (i = 1; i <= length(m); i++) { c = substr(m, i, 1); if (c == "(") p++; if (c == ")" && --p == 0) break }
  c = substr(m, i + 1); if (c !~ /^ *$/ && c !~ /^ ?where [a-z0-9_"~<>= .]+$/) return 0
  k = split(substr(m, 2, i - 2), l, ",")
  for (i = 1; i <= k; i++) if (l[i] !~ /^ *([a-z0-9_]+|"")( [a-z0-9_]+)* *$/ && l[i] !~ /^ *\( ?([a-z0-9_]+|"") ?->> ?~ ?\) *$/) return 0
  return k > 0
}
function sure(x,   m, t, i, c, p, a) {
  m = masque(x)
  if (m ~ /^create table (if not exists )?[^ (]+ ?\(/) {
    # Rien après la parenthèse des colonnes : ni « as select », qui exécute du code, ni inherits, partition…
    p = 0; for (i = index(m, "("); i <= length(m); i++) { c = substr(m, i, 1); if (c == "(") p++; if (c == ")" && --p == 0) break }
    if (substr(m, i + 1) !~ /^ *$/) return 0
    if (m !~ /^create table if not exists /) { sub(/^create table /, "", x); neuve[cle(mot(x))] = 1 }
    return 1
  }
  if (m ~ /^create type [^ ]+ as enum ?\(/) { sub(/^create type /, "", x); enumeration[cle(mot(x))] = 1; return 1 }
  if (m ~ /^create index /) return index_sur(x)
  if (m ~ /^alter type [^ ]+ add value / || m ~ /^comment on /) return 1
  if (m ~ /^create unique index /) {
    sub(/^create unique index (concurrently )?(if not exists )?/, "", x); mot(x); x = sauter(x)
    if (x !~ /^on /) return 0
    sub(/^on (only )?/, "", x); return cle(mot(x)) in neuve
  }
  if (m ~ /^alter table /) {
    sub(/^alter table (if exists )?(only )?/, "", x); t = cle(mot(x)); x = sauter(x); p = 0; a = ""
    for (i = 1; i <= length(x); i++) {
      c = substr(x, i, 1); if (c == "(") p++; if (c == ")") p--
      if (c == "," && p == 0) { sub(/^ /, "", a); if (!action_sure(t, a)) return 0; a = "" } else a = a c
    }
    sub(/^ /, "", a); return action_sure(t, a)
  }
  return 0
}
BEGIN { TYPES = "^(uuid|text|citext|varchar|char|character|bpchar|int|int2|int4|int8|integer|smallint|bigint|numeric|decimal|real|float|float4|float8|double|bool|boolean|date|time|timetz|timestamp|timestamptz|interval|json|jsonb|bytea|inet|cidr|tsvector|geometry|geography)$" }
{ texte = texte $0 "\n" }
END {
  n = length(texte); i = 1; sortie = ""; mauvais = 0
  while (i <= n) {
    c = substr(texte, i, 1); d = substr(texte, i, 2)
    if (d == "--") { while (i <= n && substr(texte, i, 1) != "\n") i++; sortie = sortie " "; continue }
    if (d == "/*") {
      p = 1; i += 2
      while (i <= n && p > 0) { d = substr(texte, i, 2); if (d == "/*") { p++; i += 2 } else if (d == "*/") { p--; i += 2 } else i++ }
      if (p) mauvais = 1; sortie = sortie " "; continue
    }
    if (c == APOS) {
      echap = (tolower(substr(texte, i - 1, 1)) == "e" && substr(texte, i - 2, 1) !~ /[A-Za-z0-9_"]/); i++; ok = 0
      while (i <= n) {
        c = substr(texte, i, 1)
        if (c == "\\" && echap) { i += 2; continue }
        if (c == APOS) { if (substr(texte, i + 1, 1) == APOS) { i += 2; continue } ok = 1; i++; break }
        i++
      }
      if (!ok) mauvais = 1; sortie = sortie " " APOS APOS " "; continue
    }
    if (c == "\"") {
      p = index(substr(texte, i + 1), "\""); if (!p) { mauvais = 1; break }
      c = substr(texte, i, p + 1)
      # Nom inhabituel (espace, point, guillemet doublé…) : il pourrait être pris pour un autre
      if (c !~ /^"[A-Za-z0-9_-]+"$/ || substr(sortie, length(sortie)) == "\"") { mauvais = 1; break }
      sortie = sortie c; i += p + 1; continue
    }
    if (c == "$" && match(substr(texte, i), /^\$[A-Za-z0-9_]*\$/)) {
      # Collé à un nom, « $ » en fait partie et n ouvre pas de bloc : trop trompeur pour être accepté
      if (i > 1 && index(" \t\r\n(),;=.:|<>+*/-[]", substr(texte, i - 1, 1)) == 0) { mauvais = 1; break }
      match(substr(texte, i), /^\$[A-Za-z0-9_]*\$/); marque = substr(texte, i, RLENGTH); i += RLENGTH; p = index(substr(texte, i), marque)
      if (!p) { mauvais = 1; break }
      i += p - 1 + length(marque); sortie = sortie " $$ "; continue
    }
    sortie = sortie tolower(c); i++
  }
  if (mauvais) { print "texte, commentaire ou bloc non terminé, nom inhabituel, ou « $ » collé à un nom"; exit }
  gsub(/[ \t\r\n\f\013]+/, " ", sortie); k = split(sortie, instr, ";")
  for (j = 1; j <= k; j++) {
    x = instr[j]; sub(/^ /, "", x); sub(/ $/, "", x)
    if (x != "" && !sure(x)) print substr(x, 1, 200)
  }
}'
if [[ -n "$nouvelles" ]]; then
  echo "Migrations à appliquer :"; printf '  %s\n' "$nouvelles"
  # Lignes que la base refuserait après une migration qui ajoute des contraintes : comptées avec la nouvelle image, en
  # lecture seule, sur la base actuelle. Contrôle fourni par l'API ; une image qui ne l'a pas répond « non ». Le code de
  # sortie ne suffit pas : seule une réponse qui dit « total 0 » laisse continuer.
  controle="$(lire_image "$IMAGE" sh -c 'if [ -f dist/scripts/controle-durcissement.js ]; then echo oui; else echo non; fi')" || annuler "contenu de la nouvelle image illisible"
  if [[ "$controle" == oui ]]; then
    echo "Contrôle des données avant migration :"
    code=0; rapport="$(compose run --rm --no-deps -T api node dist/scripts/controle-durcissement.js)" || code=$?
    [[ -z "$rapport" ]] || printf '%s\n' "$rapport"
    totaux="$(grep -oE '"total"[[:space:]]*:[[:space:]]*[0-9]+' <<<"$rapport" | grep -oE '[0-9]+$' | sort -u)" || true
    if [[ $code != 0 || "$totaux" =~ [1-9] ]]; then
      annuler "des lignes seraient refusées par la base, ou le contrôle n'a pas pu se faire : corriger chaque ligne citée à la main dans l'admin, puis relancer"
    fi
    [[ "$totaux" == 0 ]] || annuler "réponse du contrôle des données vide ou sans total : impossible de savoir si des lignes seraient refusées ; relancer, puis demander de l'aide si cela se répète"
  elif [[ "$controle" == non ]]; then
    echo "⚠ contrôle des données absent de cette image : les lignes que de nouvelles contraintes refuseraient ne sont pas comptées. La base annulera la migration s'il y en a, sans toucher à l'API en service."
  else
    annuler "contenu de la nouvelle image illisible (réponse « ${controle:-vide} » au lieu de oui ou non)"
  fi
  for m in $nouvelles; do
    sql="$(lire_image "$IMAGE" cat "drizzle/$m")" || annuler "migration $m illisible"
    [[ -n "${sql//[[:space:]]/}" ]] || annuler "migration $m illisible (vide)"
    risque="$(LC_ALL=C awk -v APOS="'" "$ANALYSE" <<<"$sql")" || annuler "migration $m : analyse impossible"
    if [[ -n "$risque" && $VERIFIEES == 0 ]]; then
      sed -n '1,8s/^/    /p' <<<"$risque"
      annuler "$m contient autre chose que de simples ajouts ; l'ancienne API, encore en ligne, pourrait répondre en erreur : lire sa PR (sauvegarde, puis --migrations-verifiees ou Deploy direct)"
    fi
  done
fi
# Conteneur à usage unique de la nouvelle image : mêmes variables et réseaux que l'API, mais invisible de Traefik
compose run --rm --no-deps -T api node dist/src/db/migrate.js || annuler "migration en échec (annulée par la base)"
# L'image gardée est le secours de « --revenir » : remplacée seulement maintenant qu'une image différente est prête, et
# seulement par une image qui fonctionnait au lancement du script. Relancer le script sans nouveauté, ou un échec, ne la change pas.
etat="$(sante)"
if [[ "$depart" == healthy ]]; then
  docker tag "$ancienne" "$GARDEE"; echo "✔ Image en service gardée sous le nom $GARDEE"
  [[ "$etat" == healthy ]] || echo "⚠ L'API en service ne va plus bien ($etat) depuis la préparation : lire ses journaux avant de cliquer sur Deploy."
elif docker image inspect "$GARDEE" >/dev/null 2>&1; then
  echo "⚠ L'API en service n'est pas en bonne santé ($depart) : l'image gardée auparavant est conservée, « --revenir » la remettra."
else
  echo "⚠ L'API en service n'est pas en bonne santé ($depart) et aucune image n'est gardée : « --revenir » ne sera pas possible."
fi
echo "✔ Migrations appliquées, l'API en service n'a pas été touchée ($etat)"
echo "À faire maintenant : Dokploy → Compose « wisal$([[ -n "$SUFFIXE" ]] && echo '-recette') » → Deploy (la construction est déjà faite)."
echo "API_PREPAREE"
