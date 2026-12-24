#!/usr/bin/env bash
# Versions déployées de Wisal : une seule source de vérité, versions.env (production) et versions-recette.env (recette).
#
# Chaque environnement suit une BRANCHE D'ENVIRONNEMENT dans chacun des 3 dépôts applicatifs :
#   production → branche « production » ; recette → branche « recette ».
# Dokploy (ou tout autre outil de déploiement) construit chaque application depuis cette branche. Ce script place
# la branche exactement sur le commit noté dans le fichier de versions : déployer une version, c'est donc
#   1) l'écrire dans le fichier (proposer), 2) la faire entrer dans main de wisal-deploy par une PR (pr), 3) publier,
#   4) « Deploy » dans Dokploy. main est protégée : aucune action ne pousse directement dessus.
#
# Usage (depuis le dossier wisal-deploy, sur le poste de Marouane ; nécessite git et la commande gh connectée) :
#   bash scripts/versions.sh etat      [--recette]                      compare le fichier et les branches sur GitHub
#   bash scripts/versions.sh proposer  [--recette] [backend=REF] [front=REF] [admin=REF]
#                                       écrit le fichier : les 3 applications sur main, ou seulement celles qui sont nommées
#                                       (étiquette, branche ou SHA acceptés ; les autres ne changent pas)
#   bash scripts/versions.sh proposer  --depuis-recette                  production = exactement ce qui est publié en recette
#   bash scripts/versions.sh pr        [--recette]                      envoie le fichier modifié dans une branche et ouvre la PR
#                                       (vos autres fichiers et votre branche ne sont pas touchés)
#   bash scripts/versions.sh publier   [--recette] [--sans-controle-ci]   place les branches sur les commits du fichier
#   bash scripts/versions.sh publier   [--recette] --simulation           mêmes contrôles, affiche ce qui serait publié,
#                                                                         n'écrit RIEN sur GitHub (code 0 si publiable)
#   bash scripts/versions.sh retour    [--recette] [COMMIT]               remet le fichier tel qu'au déploiement précédent
#                                                                         (ou tel qu'au COMMIT indiqué) ; ensuite : pr
# Garde-fous de « publier » : fichier identique à celui de main sur GitHub (l'état déployé est toujours tracé),
# commits complets (40 caractères), en production commits présents sur main, et CI verte : contrôles « qualite »,
# « secrets » et « dependances » de GitHub Actions tous réussis, ou statut exact « ci-locale » ; un contrôle en échec,
# quel qu'il soit, fait toujours refuser. Codes de sortie : 0 succès, 1 refus ou erreur, 2 mauvaise utilisation.
# Outils : bash, git et gh (connecté par « gh auth login ») ; ni jq ni curl (gh filtre lui-même avec --jq).
# Windows sans droits administrateur : scripts/versions.ps1 (Git portable + gh).
# Guide : docs/09-deploiement.md § 11 (publier) et § 12 (retour arrière). Tests : tests/tester-versions.sh.
set -uo pipefail

RACINE="$(cd "$(dirname "$0")/.." && pwd)"
PROPRIETAIRE="${WISAL_GITHUB_PROPRIETAIRE:-bicher20}"
DEPOT_DEPLOIEMENT="${WISAL_DEPOT_DEPLOIEMENT:-wisal-Deploy}"
APPLIS=(backend front admin)
# Contrôles exigés sur chaque commit publié (application GitHub Actions) ; à défaut, le seul statut de la CI locale
CONTROLES_REQUIS="qualite secrets dependances"
CONTEXTE_CI_LOCALE="ci-locale"

aide() { sed -n '2,31p' "$0" | sed 's/^# \{0,1\}//'; }
erreur() { printf '✘ %s\n' "$*" >&2; }

ACTION="${1:-}"; [[ $# -gt 0 ]] && shift
ENV_NOM=production; FICHIER_NOM=versions.env; BRANCHE=production
SANS_CI=0; DEPUIS_RECETTE=0; SIMULATION=0; ARGS=()
while [[ $# -gt 0 ]]; do
  case "$1" in
    --recette) ENV_NOM=recette; FICHIER_NOM=versions-recette.env; BRANCHE=recette ;;
    --sans-controle-ci) SANS_CI=1 ;;
    --simulation) SIMULATION=1 ;;
    --depuis-recette) DEPUIS_RECETTE=1 ;;
    -h|--aide) aide; exit 0 ;;
    -*) erreur "option inconnue : $1"; exit 2 ;;
    *) ARGS+=("$1") ;;
  esac
  shift
done
FICHIER="$RACINE/$FICHIER_NOM"

depot() { echo "wisal-$1"; }
variable() { echo "WISAL_$(echo "$1" | tr '[:lower:]' '[:upper:]')_VERSION"; }
lire() { sed -n "s/^$(variable "$1")=//p" "$FICHIER" | tr -d '\r' | head -n 1; }
option_env() { if [[ $ENV_NOM == recette ]]; then echo ' --recette'; fi; }
actualiser_main() {
  git -C "$RACINE" fetch -q origin main 2>/dev/null || { erreur "impossible de lire origin/main de wisal-deploy (git fetch)"; exit 1; }
}
# Écrit les 3 versions (API, site, admin) d'un seul coup : à côté, relues, puis renommées. Une coupure laisse l'ancien
# fichier ou le nouveau, jamais un mélange de versions qui n'ont pas été essayées ensemble.
ecrire_versions() {
  local tmp; tmp="$(mktemp "$FICHIER.XXXXXX")" || { erreur "écriture impossible dans $RACINE"; exit 1; }
  if cp -p "$FICHIER" "$tmp" && awk -v b="$(variable backend)" -v vb="$1" -v f="$(variable front)" -v vf="$2" -v a="$(variable admin)" -v va="$3" \
      'BEGIN { FS = "="; v[b] = vb; v[f] = vf; v[a] = va } $1 in v { print $1 "=" v[$1]; next } { print }' "$FICHIER" >"$tmp" \
    && [[ "$(grep -cE "^WISAL_(BACKEND|FRONT|ADMIN)_VERSION=($1|$2|$3)\$" "$tmp")" == 3 ]] && mv -f "$tmp" "$FICHIER"; then return 0; fi
  rm -f "$tmp"; erreur "écriture de $FICHIER_NOM impossible : fichier laissé tel quel"; exit 1
}
sha_valide() { [[ "$1" =~ ^[0-9a-f]{40}$ ]]; }
# En cas d'erreur HTTP (404…), « gh api » écrit le corps JSON de l'erreur sur la sortie standard, même avec --jq :
# on ne le renvoie jamais à l'appelant (sinon une branche absente passait pour un SHA « {"message":… »).
# Code 4 : GitHub a répondu que l'élément n'existe pas (404, 422). Code 1 : pas de réponse utilisable (réseau, session gh
# expirée, droits, panne) ; ne jamais en conclure qu'une branche ou un commit est absent.
api() {
  local sortie journal code=0; journal="$(mktemp)"
  sortie="$(gh api "$@" 2>"$journal")" || code=1
  if [[ $code != 0 ]] && grep -qE 'HTTP (404|422)' "$journal"; then code=4; fi
  rm -f "$journal"
  if [[ $code == 0 && -n "$sortie" ]]; then printf '%s\n' "$sortie"; fi
  return $code
}
injoignable() { # $1 dépôt lu, $2 ce qui n'a pas été changé
  erreur "GitHub ne répond pas pour $1 (réseau, session gh expirée ou panne). $2 Vérifier avec « gh auth status », puis relancer la même commande"
  exit 1
}

# Les 3 versions d'un état du fichier (commit), sur une ligne ; vide si l'état est illisible ou incomplet
trois() {
  local a v ligne="" contenu; contenu="$(git -C "$RACINE" show "$1:$FICHIER_NOM" 2>/dev/null | tr -d '\r')"
  for a in "${APPLIS[@]}"; do v="$(sed -n "s/^$(variable "$a")=//p" <<<"$contenu" | head -n 1)"; sha_valide "$v" || return 0; ligne="$ligne$v "; done
  echo "$ligne"
}
# Refuse un dossier dont le fichier de versions est antérieur à celui de main : la PR ramènerait en arrière, sans que
# personne ne l'ait demandé, les versions publiées entre-temps.
clone_partiel() { [[ "$(git -C "$RACINE" rev-parse --is-shallow-repository 2>/dev/null)" == true ]] && erreur "ce dossier ne contient qu'une partie de l'historique : git fetch --unshallow, puis recommencer"; return 0; }
exiger_a_jour() {
  local base; base="$(git -C "$RACINE" merge-base HEAD origin/main 2>/dev/null)" || { erreur "ce dossier n'a pas d'historique commun avec main de wisal-deploy"; clone_partiel; exit 1; }
  git -C "$RACINE" diff --quiet "$base" origin/main -- "$FICHIER_NOM" && return 0
  erreur "ce dossier est en retard : $FICHIER_NOM a changé sur main depuis votre dernier « git pull »"
  if git -C "$RACINE" diff --quiet HEAD -- "$FICHIER_NOM"; then erreur "faire : git pull, puis recommencer"
  else erreur "faire : git checkout -- $FICHIER_NOM && git pull, puis refaire votre modification (proposer ou retour)"; fi
  exit 1
}

verifier_gh() {
  command -v gh >/dev/null 2>&1 || { erreur "la commande gh (GitHub CLI) est requise : https://cli.github.com puis « gh auth login »"; exit 1; }
}
verifier_fichier() {
  [[ -f "$FICHIER" ]] || { erreur "$FICHIER_NOM introuvable dans $RACINE"; exit 1; }
  local a; for a in "${APPLIS[@]}"; do
    sha_valide "$(lire "$a")" || { erreur "$FICHIER_NOM : $(variable "$a") doit être un commit complet (40 caractères hexadécimaux)"; exit 1; }
  done
}

# SHA actuel d'une branche sur GitHub ($2, par défaut celle de l'environnement) ; vide si elle n'existe pas encore, code 1 si
# GitHub ne répond pas
sha_branche() {
  local s code=0; s="$(api "repos/$PROPRIETAIRE/$(depot "$1")/git/ref/heads/${2:-$BRANCHE}" --jq .object.sha)" || code=$?
  [[ $code != 4 ]] || return 0
  sha_valide "$s" || return 1
  echo "$s"
}

cmd_etat() {
  verifier_gh; verifier_fichier
  echo "Environnement : $ENV_NOM (fichier $FICHIER_NOM, branche « $BRANCHE »)"
  local a ok=1 voulu actuel refus code
  for a in "${APPLIS[@]}"; do
    voulu="$(lire "$a")"; actuel="$(sha_branche "$a")" || injoignable "$(depot "$a")" "État inconnu, rien n'a été changé."
    if [[ "$actuel" == "$voulu" ]]; then echo "✔ $(depot "$a") : ${voulu:0:12} (branche à jour)"
    elif [[ -z "$actuel" ]]; then echo "✘ $(depot "$a") : branche « $BRANCHE » absente → bash scripts/versions.sh publier$(option_env)"; ok=0
    else echo "✘ $(depot "$a") : fichier ${voulu:0:12}, branche ${actuel:0:12} → bash scripts/versions.sh publier$(option_env)"; ok=0; fi
    code=0; refus="$(refus_ci "$(depot "$a")" "$voulu")" || code=$?
    [[ $code != 1 ]] || injoignable "$(depot "$a")" "Contrôles non lus, rien n'a été changé."
    [[ $code != 4 ]] || refus="commit introuvable dans ce dépôt"
    [[ -z "$refus" ]] || echo "⚠ $(depot "$a") : ${voulu:0:12} non publiable en l'état, $refus"
  done
  echo "ℹ Branches GitHub seulement. Ce qui tourne vraiment se vérifie sur le serveur : bash ~/wisal-doctor.sh --seulement services$(option_env)"
  [[ $ok == 1 ]] && echo "VERSIONS_A_JOUR" || return 1
}

# Version d'une application en recette, telle que notée dans main sur GitHub
version_recette() { git -C "$RACINE" show origin/main:versions-recette.env 2>/dev/null | sed -n "s/^$(variable "$1")=//p" | tr -d '\r' | head -n 1; }

cmd_proposer() {
  verifier_gh; verifier_fichier; actualiser_main; exiger_a_jour
  local a ref sha ancien change=0 code publiee inchange="$FICHIER_NOM n'a pas été modifié."
  # bash 3.2 (macOS) : pas de tableau associatif, une variable ref_<appli> par application
  # shellcheck disable=SC2034  # lues par indirection (${!nom})
  local ref_backend=main ref_front=main ref_admin=main nom non_essayees=""
  if [[ $DEPUIS_RECETTE == 1 ]]; then
    [[ $ENV_NOM == production ]] || { erreur "--depuis-recette s'utilise pour la production"; exit 2; }
    # Référence : versions-recette.env de main, et la branche « recette » que Dokploy a construite ; jamais le fichier de ce
    # poste, qui peut contenir un essai non publié
    for a in "${APPLIS[@]}"; do
      sha="$(version_recette "$a")"; sha_valide "$sha" || { erreur "versions-recette.env de main : $(variable "$a") illisible"; exit 1; }
      publiee="$(sha_branche "$a" recette)" || injoignable "$(depot "$a")" "$inchange"
      if [[ "$publiee" != "$sha" ]]; then
        erreur "$(depot "$a") : la recette de main (${sha:0:12}) n'est pas celle qui est publiée : bash scripts/versions.sh publier --recette, Deploy et essai en recette, puis recommencer"; exit 1
      fi
      printf -v "ref_$a" '%s' "$sha"
    done
  fi
  # Une application nommée : les autres gardent leur version (une correction du site n'embarque pas une API non essayée)
  if [[ ${#ARGS[@]} -gt 0 && $DEPUIS_RECETTE == 0 ]]; then for a in "${APPLIS[@]}"; do printf -v "ref_$a" '%s' ""; done; fi
  for arg in ${ARGS[@]+"${ARGS[@]}"}; do
    [[ "$arg" =~ ^(backend|front|admin)=(.+)$ ]] || { erreur "argument attendu : backend=REF, front=REF ou admin=REF (reçu : $arg)"; exit 2; }
    printf -v "ref_${BASH_REMATCH[1]}" '%s' "${BASH_REMATCH[2]}"
  done
  # Les 3 commits d'abord, l'écriture ensuite
  local -a cibles=() anciennes=()
  for a in "${APPLIS[@]}"; do
    nom="ref_$a"; ref="${!nom}"; ancien="$(lire "$a")"; anciennes+=("$ancien")
    if [[ -z "$ref" ]]; then cibles+=("$ancien"); continue; fi
    code=0; sha="$(api "repos/$PROPRIETAIRE/$(depot "$a")/commits/$ref" --jq .sha)" || code=$?
    [[ $code != 4 ]] || { erreur "$(depot "$a") : « $ref » introuvable sur GitHub"; exit 1; }
    sha_valide "$sha" || injoignable "$(depot "$a")" "$inchange"
    cibles+=("$sha")
  done
  if [[ "${cibles[*]}" != "${anciennes[*]}" ]]; then ecrire_versions "${cibles[@]}"; change=1; fi
  local i=-1
  for a in "${APPLIS[@]}"; do
    i=$((i + 1)); nom="ref_$a"; ref="${!nom}"; sha="${cibles[$i]}"; ancien="${anciennes[$i]}"
    if [[ -z "$ref" ]]; then echo "= $(depot "$a") : laissé tel quel (${sha:0:12})"
    elif [[ "$sha" == "$ancien" ]]; then echo "= $(depot "$a") : inchangé (${sha:0:12})"
    else
      echo "→ $(depot "$a") : ${ancien:0:12} → ${sha:0:12} ($ref)"
      echo "    changements : https://github.com/$PROPRIETAIRE/$(depot "$a")/compare/$ancien...$sha"
    fi
  done
  if [[ $ENV_NOM == production ]]; then
    for a in "${APPLIS[@]}"; do [[ "$(lire "$a")" == "$(version_recette "$a")" ]] || non_essayees="$non_essayees $(depot "$a")"; done
    [[ -z "$non_essayees" ]] || echo "⚠ Versions pas essayées en recette :$non_essayees. Pour envoyer en production exactement ce qui a été essayé : proposer --depuis-recette"
  fi
  if [[ $change == 1 ]]; then
    echo
    echo "Fichier $FICHIER_NOM mis à jour. Étapes suivantes :"
    echo "  bash scripts/versions.sh pr$(option_env)        ouvre la PR (main est protégée)"
    echo "  une fois la PR fusionnée : git pull && bash scripts/versions.sh publier$(option_env)"
  else
    echo "Rien à changer."
  fi
}

# Raison pour laquelle la CI d'un commit n'est pas verte ; n'écrit rien si elle l'est.
refus_ci() {
  local dep="$1" sha="$2" controles statuts nom appli etat rouges="" attente="" verts="|" locale=0 manquants=""
  controles="$(api --paginate "repos/$PROPRIETAIRE/$dep/commits/$sha/check-runs?per_page=100" \
    --jq '.check_runs[] | [.name, .app.slug, (if .status == "completed" then .conclusion else "en_cours" end)] | @tsv')" \
    || return $?
  statuts="$(api "repos/$PROPRIETAIRE/$dep/commits/$sha/status?per_page=100" --jq '.statuses[] | [.context, .state] | @tsv')" \
    || return $?
  while IFS=$'\t' read -r nom appli etat; do
    [[ -n "$nom" ]] || continue
    case "$etat" in
      # Seul GitHub Actions compte : une autre application peut poser un contrôle du même nom
      success) if [[ "$appli" == github-actions ]]; then verts="$verts$nom|"; fi ;;
      neutral|skipped) ;;
      en_cours) attente="$attente $nom" ;;
      *) rouges="$rouges $nom ($etat)" ;;
    esac
  done <<<"$controles"
  while IFS=$'\t' read -r nom etat; do
    [[ -n "$nom" ]] || continue
    case "$etat" in
      success) if [[ "$nom" == "$CONTEXTE_CI_LOCALE" ]]; then locale=1; fi ;;
      pending) attente="$attente $nom" ;;
      *) rouges="$rouges $nom ($etat)" ;;
    esac
  done <<<"$statuts"
  [[ -z "$rouges" ]] || { echo "en échec :$rouges"; return 0; }
  # CI locale : prévue quand GitHub Actions ne tourne pas ; des contrôles restés en attente ne la bloquent donc pas
  [[ $locale == 0 ]] || return 0
  for nom in $CONTROLES_REQUIS; do [[ "$verts" == *"|$nom|"* ]] || manquants="$manquants $nom"; done
  [[ -z "$manquants" ]] || { echo "contrôle obligatoire absent ou non réussi :$manquants"; return 0; }
  [[ -z "$attente" ]] || echo "encore en cours :$attente"
}

# Branches versions/… déjà envoyées pour cet environnement, la plus récente d'abord (références locales, relues sur GitHub)
branches_envoyees() {
  local espace="refs/remotes/origin/versions/$ENV_NOM-"
  git -C "$RACINE" fetch -q --prune origin "+refs/heads/versions/$ENV_NOM-*:${espace}*" 2>/dev/null || { erreur "impossible de lire les branches déjà envoyées de wisal-deploy (git fetch). Aucune PR ouverte, $FICHIER_NOM intact : relancer la même commande"; return 1; }
  git -C "$RACINE" for-each-ref --sort=-refname --format='%(refname)' "${espace}*"
}
# PR d'une branche envoyée, ouverte ou non : une ligne « ÉTAT adresse » chacune, rien si elle n'en a jamais eu
pr_de() {
  gh pr list --repo "$PROPRIETAIRE/$DEPOT_DEPLOIEMENT" --head "$1" --state all --json state,url --jq '.[] | [.state, .url] | @tsv' 2>/dev/null \
    || injoignable "$DEPOT_DEPLOIEMENT" "La branche $1 est envoyée, sa PR n'a pas pu être cherchée."
}
# La branche ($1) ne change que le fichier de versions, à partir du fichier actuel de main
branche_a_jour() {
  [[ "$(git -C "$RACINE" rev-parse -q --verify "$1^:$FICHIER_NOM")" == "$(git -C "$RACINE" rev-parse "origin/main:$FICHIER_NOM")" ]] \
    && git -C "$RACINE" merge-base --is-ancestor "$1^" origin/main 2>/dev/null \
    && [[ "$(git -C "$RACINE" diff --name-only "$1^" "$1")" == "$FICHIER_NOM" ]]
}
# Reprise d'une commande coupée entre l'envoi et l'ouverture de la PR : seulement une branche au contenu exact du fichier
# demandé ici ($1, objet git). Remplit ATTENTE (branche, « » si aucune) et URL_PR (« » si sa PR reste à ouvrir).
chercher_attente() {
  local refs ref b etat; ATTENTE=""; URL_PR=""
  refs="$(branches_envoyees)" || exit 1
  while IFS= read -r ref; do
    [[ -n "$ref" && "$(git -C "$RACINE" rev-parse -q --verify "$ref:$FICHIER_NOM")" == "$1" ]] || continue
    branche_a_jour "$ref" || continue
    b="${ref#refs/remotes/origin/}"; etat="$(pr_de "$b")" || exit 1
    if [[ "$etat" == *OPEN* ]]; then URL_PR="$(sed -n 's/^OPEN[[:space:]]*//p' <<<"$etat" | head -n 1)"
    elif [[ -n "$etat" ]]; then continue; fi   # PR fermée ou fusionnée : décision déjà prise
    ATTENTE="$b"; return 0
  done <<<"$refs"
}
# Rien à envoyer d'ici : montre les branches restées sans PR, sans en ouvrir aucune (elles peuvent être anciennes).
# Code 1 s'il y en a : quelqu'un doit choisir
lister_attentes() {
  local refs ref b etat v titre a i trouve=0; local -a lues
  refs="$(branches_envoyees)" || exit 1
  while IFS= read -r ref; do
    [[ -n "$ref" ]] || continue
    b="${ref#refs/remotes/origin/}"
    # Nom repris dans une commande à copier : caractères simples seulement
    [[ "$b" =~ ^versions/[A-Za-z0-9._-]+$ ]] || continue
    [[ "$(git -C "$RACINE" rev-parse -q --verify "$ref:$FICHIER_NOM")" != "$(git -C "$RACINE" rev-parse "origin/main:$FICHIER_NOM")" ]] || continue
    etat="$(pr_de "$b")" || exit 1
    [[ -z "$etat" ]] || continue
    if [[ $trouve == 0 ]]; then trouve=1; echo "$FICHIER_NOM est déjà celui de main : rien n'a été ouvert. Branche(s) envoyée(s) restée(s) sans PR :"; fi
    v="$(trois "$ref")"; titre="Versions $ENV_NOM :"; i=0
    read -r -a lues <<<"$v"
    for a in "${APPLIS[@]}"; do [[ -z "$v" ]] || titre="$titre $a ${lues[$i]:0:12}"; i=$((i + 1)); done
    echo "  - $b, envoyée le $(git -C "$RACINE" log -1 --date=format:'%d/%m/%Y à %H:%M' --format=%cd "$ref")"
    echo "      ${titre#Versions "$ENV_NOM" : }"
    if [[ -n "$v" ]] && branche_a_jour "$ref"; then
      echo "      l'ouvrir : gh pr create --repo $PROPRIETAIRE/$DEPOT_DEPLOIEMENT --base main --head $b --title \"$titre\" --body \"Branche reprise, voir l'onglet Files changed\""
    else echo "      ne pas l'ouvrir : partie d'un ancien $FICHIER_NOM, ou contenu inattendu. Refaire avec : bash scripts/versions.sh proposer$(option_env)"; fi
  done <<<"$refs"
  if [[ $trouve == 0 ]]; then echo "$FICHIER_NOM est déjà celui de main : aucune PR à ouvrir."; return 0; fi
  echo "Vérifier les versions et la date avant d'en ouvrir une : elle peut dater d'avant un retour arrière. Une branche inutile se supprime sur GitHub."
  return 1
}
# Envoie le fichier de versions dans une branche neuve, partie de main, et ouvre la PR. La branche et les autres fichiers
# de l'utilisateur ne sont pas touchés : le commit est construit à côté (index temporaire).
cmd_pr() {
  verifier_gh; verifier_fichier; actualiser_main
  local contenu c index arbre commit branche titre="" corps="" a avant apres voulues=""
  if git -C "$RACINE" diff --quiet origin/main -- "$FICHIER_NOM"; then
    # Même contenu que main, pas encore commité ici (PR ouverte et fusionnée à la main) : il gênerait le « git pull »
    git -C "$RACINE" diff --quiet HEAD -- "$FICHIER_NOM" || { git -C "$RACINE" checkout -q HEAD -- "$FICHIER_NOM"; echo "Ce dossier est en retard sur main : git pull"; }
    lister_attentes; return $?
  fi
  exiger_a_jour
  contenu="$(git -C "$RACINE" hash-object -w --path="$FICHIER_NOM" "$FICHIER")" || { erreur "lecture de $FICHIER_NOM par git impossible"; exit 1; }
  chercher_attente "$contenu"
  if [[ -n "$ATTENTE" ]]; then ouvrir_pr "$ATTENTE"; return 0; fi
  for a in "${APPLIS[@]}"; do voulues="$voulues$(lire "$a") "; done
  if [[ "$voulues" != "$(trois origin/main)" ]]; then for c in $(git -C "$RACINE" log --format=%H -n 50 origin/main -- "$FICHIER_NOM"); do
    if [[ "$(trois "$c")" == "$voulues" ]]; then titre="Retour arrière des versions $ENV_NOM (état de ${c:0:12})"; break; fi
  done; fi
  for a in "${APPLIS[@]}"; do
    avant="$(git -C "$RACINE" show "origin/main:$FICHIER_NOM" | sed -n "s/^$(variable "$a")=//p" | tr -d '\r')"; apres="$(lire "$a")"
    [[ "$avant" == "$apres" ]] || corps="$corps- $(depot "$a") : https://github.com/$PROPRIETAIRE/$(depot "$a")/compare/$avant...$apres"$'\n'
    [[ "$avant" == "$apres" || "$titre" == Retour* ]] || titre="${titre:-Versions $ENV_NOM :} $a ${apres:0:12}"
  done
  titre="${titre:-Versions $ENV_NOM}"
  index="$(mktemp)"; rm -f "$index"
  if ! { GIT_INDEX_FILE="$index" git -C "$RACINE" read-tree origin/main \
    && GIT_INDEX_FILE="$index" git -C "$RACINE" update-index --add --cacheinfo "100644,$contenu,$FICHIER_NOM" \
    && arbre="$(GIT_INDEX_FILE="$index" git -C "$RACINE" write-tree)" \
    && commit="$(git -C "$RACINE" commit-tree "$arbre" -p origin/main -m "$titre" -m "$corps")"; }; then
    rm -f "$index"; erreur "commit impossible (git config user.name / user.email ?)"; exit 1
  fi
  rm -f "$index"
  branche="versions/$ENV_NOM-$(date -u +%Y%m%d-%H%M%S)-${commit:0:7}"  # deux PR dans la même seconde : deux branches
  git -C "$RACINE" push -q origin "$commit:refs/heads/$branche" || { erreur "envoi de la branche $branche impossible (réseau ou droits) : aucune PR ouverte, $FICHIER_NOM garde vos versions ; relancer la même commande"; exit 1; }
  git -C "$RACINE" update-ref "refs/remotes/origin/$branche" "$commit"
  ouvrir_pr "$branche"
}
# Ouvre la PR d'une branche envoyée ($1), titre et description repris de son commit ; URL_PR remplie : PR déjà ouverte
ouvrir_pr() {
  local url="$URL_PR" ref="refs/remotes/origin/$1" titre corps
  titre="$(git -C "$RACINE" log -1 --format=%s "$ref")"; corps="$(git -C "$RACINE" log -1 --format=%b "$ref")"
  if [[ -n "$url" ]]; then echo "✔ PR déjà ouverte : $url ($titre)"
  else
    url="$(gh pr create --repo "$PROPRIETAIRE/$DEPOT_DEPLOIEMENT" --base main --head "$1" --title "$titre" --body "$corps")" || {
      erreur "branche $1 envoyée, mais la PR n'a pas pu être ouverte. Relancer la même commande : elle reprend cette branche"
      erreur "ou ouvrir la PR à la main, puis relancer : https://github.com/$PROPRIETAIRE/$DEPOT_DEPLOIEMENT/compare/main...$1?expand=1"; exit 1; }
    echo "✔ PR ouverte : $url ($titre)"
  fi
  # La PR porte le contenu : le fichier local reprend l'état commité, sinon le « git pull » d'après la fusion serait refusé
  git -C "$RACINE" checkout -q HEAD -- "$FICHIER_NOM"
  echo "Étapes suivantes :"
  echo "  1. gh pr checks $url --watch                    attendre les contrôles (quelques minutes)"
  echo "  2. gh pr merge $url --merge --delete-branch"
  echo "  3. git pull && bash scripts/versions.sh publier$(option_env)"
  echo "Urgence seulement (site en panne, contrôles bloqués) : gh pr merge $url --merge --admin, puis l'étape 3 (docs/09 § 12)."
  echo "VERSIONS_PR_OUVERTE"
}

# Trois dépôts, donc trois écritures : GitHub ne sait pas les faire en une fois. Si l'une échoue, dire où on en est.
publication_coupee() { # $1 rang de l'application en échec, $2 raison
  local i=0 a faites="" reste=""
  for a in "${APPLIS[@]}"; do if [[ $i -lt $1 ]]; then faites="$faites $(depot "$a")"; else reste="$reste $(depot "$a")"; fi; i=$((i + 1)); done
  erreur "$2"
  erreur "publication incomplète. Déjà placée(s) :${faites:- aucune}. Pas encore :$reste"
  erreur "Ne cliquer sur aucun Deploy : relancer « bash scripts/versions.sh publier$(option_env) », qui termine sans refaire ce qui est fait"
  exit 1
}

cmd_publier() {
  verifier_gh; verifier_fichier
  # 1. L'état publié doit être celui de wisal-deploy sur GitHub (traçabilité, retour arrière possible)
  actualiser_main
  [[ $SIMULATION == 1 ]] && echo "SIMULATION ($ENV_NOM) : contrôles réels, aucune écriture sur GitHub."
  if ! git -C "$RACINE" diff --quiet origin/main -- "$FICHIER_NOM" || ! git -C "$RACINE" diff --quiet HEAD -- "$FICHIER_NOM"; then
    if [[ $SIMULATION == 1 ]]; then
      echo "⚠ $FICHIER_NOM diffère de la version poussée sur GitHub : la publication réelle le refusera tant que la PR (versions.sh pr$(option_env)) n'est pas fusionnée et récupérée (git pull)."
    else
      erreur "$FICHIER_NOM diffère de la version poussée sur GitHub (main) : bash scripts/versions.sh pr$(option_env), fusionner la PR, git pull, puis relancer"
      exit 1
    fi
  fi
  # 2. Contrôles avant de toucher à quoi que ce soit (tout ou rien)
  local a dep sha raison code refus=0
  for a in "${APPLIS[@]}"; do
    dep="$(depot "$a")"; sha="$(lire "$a")"
    if [[ $ENV_NOM == production ]]; then
      local statut; code=0; statut="$(api "repos/$PROPRIETAIRE/$dep/compare/main...$sha" --jq .status)" || code=$?
      [[ $code != 1 ]] || injoignable "$dep" "Rien n'a été publié."
      if [[ "$statut" != identical && "$statut" != behind ]]; then
        erreur "$dep : ${sha:0:12} n'est pas un commit de main (statut « ${statut:-introuvable} ») : la production ne reçoit que du code fusionné"; refus=1; continue
      fi
    fi
    if [[ $SANS_CI == 0 ]]; then
      code=0; raison="$(refus_ci "$dep" "$sha")" || code=$?
      # Panne : on ne sait rien de la CI, donc surtout pas conseiller de s'en passer
      [[ $code != 1 ]] || injoignable "$dep" "Contrôles de ${sha:0:12} non lus, rien n'a été publié."
      [[ $code != 4 ]] || { erreur "$dep : commit ${sha:0:12} introuvable dans ce dépôt"; refus=1; continue; }
      [[ -z "$raison" ]] || { erreur "$dep : CI non verte pour ${sha:0:12}, $raison ; --sans-controle-ci pour passer outre (raison à noter dans la PR)"; refus=1; }
    fi
  done
  [[ $refus == 0 ]] || { erreur "rien n'a été publié"; exit 1; }
  # 3. Placement des branches d'environnement (déplacement forcé : un retour arrière recule la branche)
  # Leur état est lu en entier avant la première écriture : une lecture en échec ne passe pas pour une branche absente
  local actuel; local -a changes=() actuels=()
  for a in "${APPLIS[@]}"; do
    actuel="$(sha_branche "$a")" || injoignable "$(depot "$a")" "Rien n'a été publié."
    actuels+=("$actuel")
  done
  local i=-1
  for a in "${APPLIS[@]}"; do
    i=$((i + 1)); dep="$(depot "$a")"; sha="$(lire "$a")"; actuel="${actuels[$i]}"
    if [[ "$actuel" == "$sha" ]]; then echo "= $dep : branche « $BRANCHE » déjà sur ${sha:0:12}"; continue; fi
    if [[ $SIMULATION == 1 ]]; then
      if [[ -z "$actuel" ]]; then echo "→ $dep : créerait la branche « $BRANCHE » sur $sha"
      else echo "→ $dep : déplacerait la branche « $BRANCHE » de ${actuel:0:12} vers $sha"; fi
      changes+=("$a"); continue
    fi
    if [[ -z "$actuel" ]]; then
      api -X POST "repos/$PROPRIETAIRE/$dep/git/refs" -f "ref=refs/heads/$BRANCHE" -f "sha=$sha" >/dev/null \
        || publication_coupee "$i" "$dep : création de la branche « $BRANCHE » impossible (réseau, ou droits du compte gh)"
    else
      api -X PATCH "repos/$PROPRIETAIRE/$dep/git/refs/heads/$BRANCHE" -f "sha=$sha" -F force=true >/dev/null \
        || publication_coupee "$i" "$dep : déplacement de la branche « $BRANCHE » impossible (réseau, ou règle de protection)"
    fi
    echo "✔ $dep : branche « $BRANCHE » → ${sha:0:12}"; changes+=("$a")
  done
  echo
  if [[ $SIMULATION == 1 ]]; then
    echo "Simulation terminée : ${#changes[@]} branche(s) à placer, rien n'a été écrit sur GitHub."
    echo "SIMULATION_OK"; return 0
  fi
  local suf=""; [[ $ENV_NOM == recette ]] && suf="-test"
  local deja="" compose=wisal; [[ $ENV_NOM == recette ]] && compose=wisal-recette
  if [[ ${#changes[@]} == 0 ]]; then
    # Une publication précédente a pu tout placer sans que sa réponse arrive : personne n'a alors été invité à déployer
    echo "Branches GitHub déjà à jour, rien n'a été déplacé. Cet outil ne voit pas ce qui tourne sur le serveur : le vérifier là-bas,"
    echo "  bash ~/wisal-doctor.sh --seulement services$(option_env)"
    echo "Si une version y diffère de $FICHIER_NOM, la déployer dans Dokploy, dans cet ordre (un à la fois, attendre « Done ») :"
    changes=(backend admin front)
  else
    echo "À faire maintenant dans Dokploy, dans cet ordre (un à la fois, attendre « Done ») :"
  fi
  # Ordre de mise en ligne : API et worker (avec les migrations), puis l'admin, puis le site
  for a in backend admin front; do
    [[ " ${changes[*]} " == *" $a "* ]] || continue
    case "$a" in
      backend) echo "  - Compose « $compose » → Deploy (API : 10 à 30 s de coupure, migrations appliquées au démarrage)" ;;
      front) echo "  - Application « wisal-front$suf » → Deploy" ;;
      admin) echo "  - Application « wisal-admin$suf » → Deploy" ;;
    esac
  done
  for a in "${APPLIS[@]}"; do [[ " ${changes[*]} " == *" $a "* ]] || deja="$deja $(depot "$a")"; done
  [[ -z "$deja" ]] || echo "Branche déjà à jour avant cette commande :$deja. À déployer aussi si une publication précédente avait été coupée (sur le serveur, « bash ~/wisal-doctor.sh --seulement services$(option_env) » compare ce qui tourne à $FICHIER_NOM)."
  echo "Puis : bash scripts/wisal-doctor.sh --depuis-mon-poste https://$([[ $ENV_NOM == recette ]] && echo test.)wisal.ma"
  echo "VERSIONS_PUBLIEES"
}

cmd_retour() {
  verifier_fichier
  git -C "$RACINE" diff --quiet HEAD -- "$FICHIER_NOM" || { erreur "$FICHIER_NOM a des modifications non commitées"; exit 1; }
  actualiser_main; exiger_a_jour
  local cible="${ARGS[0]-}" c etat actuelles dernier="" a n vus=""
  actuelles="$(trois origin/main)"
  if [[ -z "$cible" ]]; then
    # Dernier état de main dont une version au moins diffère : un commit qui ne change que l'en-tête ne compte pas.
    # « dernier » finit sur le commit qui a mis en place les versions actuelles.
    for c in $(git -C "$RACINE" log --topo-order --format=%H origin/main -- "$FICHIER_NOM"); do
      etat="$(trois "$c")"; [[ -n "$etat" ]] || continue
      if [[ "$etat" != "$actuelles" ]]; then cible="$c"; break; fi
      dernier="$c"
    done
    [[ -n "$cible" ]] || { erreur "aucun état précédent de $FICHIER_NOM dans l'historique"; clone_partiel; exit 1; }
    if [[ -n "$dernier" && "$(git -C "$RACINE" log -1 --format=%s "$dernier")" == "Retour arrière"* ]]; then
      erreur "les versions actuelles viennent déjà d'un retour arrière : un second « retour » remettrait la version que vous avez retirée"
      echo "Choisir l'état voulu, puis : bash scripts/versions.sh retour$(option_env) COMMIT"
      n=0
      for c in $(git -C "$RACINE" log --topo-order --format=%H origin/main -- "$FICHIER_NOM"); do
        etat="$(trois "$c")"; [[ -n "$etat" && "$etat" != "$actuelles" && "$vus" != *"|$etat|"* ]] || continue
        vus="$vus|$etat|"; n=$((n + 1)); [[ $n -le 10 ]] || break
        # shellcheck disable=SC2086  # trois versions séparées par des espaces
        set -- $etat
        printf '  %s  %s  backend %s  front %s  admin %s%s\n' "${c:0:12}" "$(git -C "$RACINE" log -1 --format=%cs "$c")" "${1:0:12}" "${2:0:12}" "${3:0:12}" "$([[ $n == 1 ]] && echo "  ← celle que vous avez retirée")"
      done
      exit 1
    fi
  fi
  git -C "$RACINE" cat-file -e "$cible:$FICHIER_NOM" 2>/dev/null || { erreur "$FICHIER_NOM absent du commit $cible"; clone_partiel; exit 1; }
  etat="$(trois "$cible")"
  [[ -n "$etat" ]] || { erreur "$FICHIER_NOM du commit $cible ne contient pas trois commits complets"; exit 1; }
  if [[ "$etat" == "$actuelles" ]]; then echo "Les versions sont déjà celles de ${cible:0:12} : rien à faire."; return 0; fi
  # Les versions seulement : les commentaires du fichier restent ceux d'aujourd'hui
  # shellcheck disable=SC2086
  set -- $etat
  ecrire_versions "$@"
  git -C "$RACINE" --no-pager diff --no-color origin/main -- "$FICHIER_NOM" | grep -E '^[-+]WISAL_' || true
  echo "✔ $FICHIER_NOM remis à l'état de ${cible:0:12} sur cet ordinateur (rien n'est encore envoyé)."
  echo "Étapes suivantes : bash scripts/versions.sh pr$(option_env), fusionner la PR, git pull, bash scripts/versions.sh publier$(option_env), puis Deploy dans Dokploy."
  echo "Attention : si la version retirée contenait une migration incompatible (signalée dans sa PR), publier d'abord cette ancienne version, puis restaurer la sauvegarde, et seulement ensuite Deploy (docs/09 § 12 et 13.4)."
  echo "VERSIONS_RETOUR_OK"
}

case "$ACTION" in
  etat) cmd_etat ;;
  proposer) cmd_proposer ;;
  pr) cmd_pr ;;
  publier) cmd_publier ;;
  retour) cmd_retour ;;
  ""|aide|-h|--aide) aide; [[ -n "$ACTION" ]] || exit 2 ;;
  *) erreur "action inconnue : $ACTION"; aide; exit 2 ;;
esac
