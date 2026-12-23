#!/usr/bin/env bash
# Prépare la mise à jour de l'API SUR LE SERVEUR, pendant que l'ancienne API continue de répondre (docs/09 § 11.1).
#
#   bash ~/preparer-api.sh [--recette]             avant « Deploy » du Compose : garde l'image en service, construit la
#                                                  nouvelle, puis applique ses migrations. En cas d'échec, l'ancienne API
#                                                  reste en ligne et rien n'est à réparer
#   bash ~/preparer-api.sh --revenir [--recette]   après un Deploy raté : remet l'image gardée, sans rien reconstruire
#   Option : --migrations-verifiees  accepte une migration qui retire ou renomme quelque chose (l'ancienne API, encore en
#            ligne quelques minutes, peut alors répondre en erreur) : seulement si sa PR le dit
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
  docker tag "$GARDEE" "$IMAGE"
  compose up -d --no-build --no-deps api worker
  echo "✔ Image précédente remise en service (API et worker). La base n'a pas été modifiée."
  echo "À faire ensuite, sinon le prochain Deploy remettra la version retirée : versions.sh retour, pr, publier (docs/09 § 12)."
  echo "API_REVENUE"; exit 0
fi

ancienne="$(docker inspect -f '{{.Image}}' "$API")"
docker tag "$ancienne" "$GARDEE"
echo "✔ Image en service gardée sous le nom $GARDEE"
annuler() { docker tag "$GARDEE" "$IMAGE"; erreur "$1. L'ancienne API reste en ligne ; ne pas cliquer sur Deploy."; }
echo "Construction de la nouvelle API (5 à 10 minutes)…"
compose build api || annuler "construction en échec"
if [[ "$(docker image inspect -f '{{.Id}}' "$IMAGE")" == "$ancienne" ]]; then
  echo "La version publiée est déjà celle qui tourne : rien à préparer."; echo "API_INCHANGEE"; exit 0
fi

# Migrations nouvelles : lues dans les deux images, sans réseau. Une lecture en échec ou vide arrête tout : elle ne doit
# jamais passer pour « rien de nouveau » ou « aucun risque ».
lire_image() { docker run --rm --network none --entrypoint "$2" "$1" "${@:3}" | tr -d '\r'; }
liste() { local noms; noms="$(lire_image "$1" ls drizzle)" && grep '\.sql$' <<<"$noms" | sort; }
anciennes="$(liste "$GARDEE")" || annuler "liste des migrations de l'image en service illisible"
toutes="$(liste "$IMAGE")" || annuler "liste des migrations de la nouvelle image illisible"
nouvelles="$(comm -13 <(printf '%s\n' "$anciennes") <(printf '%s\n' "$toutes"))"
# Une instruction par ligne, espaces réduits : « DROP » et « COLUMN » peuvent être sur deux lignes ou séparés par un
# commentaire. Le texte est lu avec puis sans ses commentaires : dans le doute, le script s'arrête.
instructions() { { printf '%s\n' "$1"; echo ';'; printf '%s\n' "$1" | sed -e 's/--.*//' -e 's,/\*[^*]*\*/, ,g'; } | tr -s '[:space:]' ' ' | tr ';' '\n'; }
RISQUES='drop +(table|column|type|schema|materialized|view|")|rename +(to|column|value|")|set +not +null|set +data +type|alter +column +[^ ]+ +type|truncate '
if [[ -n "$nouvelles" ]]; then
  echo "Migrations à appliquer :"; printf '  %s\n' "$nouvelles"
  for m in $nouvelles; do
    sql="$(lire_image "$IMAGE" cat "drizzle/$m")" || annuler "migration $m illisible"
    [[ -n "${sql//[[:space:]]/}" ]] || annuler "migration $m illisible (vide)"
    lignes="$(instructions "$sql")"
    risque="$(grep -iE "$RISQUES" <<<"$lignes" || true)"
    # Colonne obligatoire sans valeur par défaut : l'ancienne API, qui ne la connaît pas, ne pourrait plus rien ajouter
    risque="$risque$(grep -iE 'add +column.* not +null' <<<"$lignes" | grep -viE ' default ' || true)"
    if [[ -n "$risque" && $VERIFIEES == 0 ]]; then
      cut -c1-200 <<<"$risque" | sed -n '1,5p'
      annuler "$m retire, renomme ou durcit quelque chose que l'ancienne API utilise peut-être : lire sa PR (sauvegarde, puis --migrations-verifiees ou Deploy direct)"
    fi
  done
fi
# Conteneur à usage unique de la nouvelle image : mêmes variables et réseaux que l'API, mais invisible de Traefik
compose run --rm --no-deps -T api node dist/src/db/migrate.js || annuler "migration en échec (annulée par la base)"
echo "✔ Migrations appliquées, l'ancienne API répond toujours ($(docker inspect -f '{{if .State.Health}}{{.State.Health.Status}}{{else}}{{.State.Status}}{{end}}' "$API"))"
echo "À faire maintenant : Dokploy → Compose « wisal$([[ -n "$SUFFIXE" ]] && echo '-recette') » → Deploy (la construction est déjà faite)."
echo "API_PREPAREE"
