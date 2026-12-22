#!/usr/bin/env bash
# Versions déployées de Wisal : une seule source de vérité, versions.env (production) et versions-recette.env (recette).
#
# Chaque environnement suit une BRANCHE D'ENVIRONNEMENT dans chacun des 3 dépôts applicatifs :
#   production → branche « production » ; recette → branche « recette ».
# Dokploy (ou tout autre outil de déploiement) construit chaque application depuis cette branche. Ce script place
# la branche exactement sur le commit noté dans le fichier de versions : déployer une version, c'est donc
#   1) l'écrire dans le fichier (proposer), 2) la commiter dans wisal-deploy, 3) publier, 4) « Deploy » dans Dokploy.
#
# Usage (depuis le dossier wisal-deploy, sur le poste de Marouane ; nécessite git et la commande gh connectée) :
#   bash scripts/versions.sh etat      [--recette]                      compare le fichier et les branches sur GitHub
#   bash scripts/versions.sh proposer  [--recette] [backend=REF] [front=REF] [admin=REF]
#                                       écrit le fichier (REF par défaut : main ; étiquette, branche ou SHA acceptés)
#   bash scripts/versions.sh proposer  --depuis-recette                  production = exactement ce qui a été testé en recette
#   bash scripts/versions.sh publier   [--recette] [--sans-controle-ci]   place les branches sur les commits du fichier
#   bash scripts/versions.sh publier   [--recette] --simulation           mêmes contrôles, affiche ce qui serait publié,
#                                                                         n'écrit RIEN sur GitHub (code 0 si publiable)
#   bash scripts/versions.sh retour    [--recette] [COMMIT]               remet le fichier tel qu'au déploiement précédent
#                                                                         (ou tel qu'au COMMIT de wisal-deploy indiqué)
# Garde-fous de « publier » : fichier commité ET poussé (l'état déployé est toujours tracé dans wisal-deploy),
# commits complets (40 caractères), en production commits présents sur main et CI verte (statut « ci-locale » ou
# contrôles GitHub Actions réussis). Codes de sortie : 0 succès, 1 refus ou erreur, 2 mauvaise utilisation.
# Outils : bash, git et gh (connecté par « gh auth login ») ; ni jq ni curl (gh filtre lui-même avec --jq).
# Windows sans droits administrateur : scripts/versions.ps1 (Git portable + gh).
# Guide : docs/09-deploiement.md § 11 (publier) et § 12 (retour arrière). Tests : tests/tester-versions.sh.
set -uo pipefail

RACINE="$(cd "$(dirname "$0")/.." && pwd)"
PROPRIETAIRE="${WISAL_GITHUB_PROPRIETAIRE:-bicher20}"
APPLIS=(backend front admin)

aide() { sed -n '2,26p' "$0" | sed 's/^# \{0,1\}//'; }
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
lire() { sed -n "s/^$(variable "$1")=//p" "$FICHIER" | head -n 1; }
ecrire() {
  local v; v="$(variable "$1")"
  local tmp; tmp="$(mktemp)"
  awk -v cle="$v" -v val="$2" 'BEGIN { FS = OFS = "=" } $1 == cle { print cle "=" val; next } { print }' "$FICHIER" >"$tmp" && cat "$tmp" >"$FICHIER"
  rm -f "$tmp"
}
sha_valide() { [[ "$1" =~ ^[0-9a-f]{40}$ ]]; }
# En cas d'erreur HTTP (404…), « gh api » écrit le corps JSON de l'erreur sur la sortie standard, même avec --jq :
# on ne le renvoie jamais à l'appelant (sinon une branche absente passait pour un SHA « {"message":… »).
api() { local sortie; sortie="$(gh api "$@" 2>/dev/null)" || return 1; [[ -z "$sortie" ]] || printf '%s\n' "$sortie"; }

verifier_gh() {
  command -v gh >/dev/null 2>&1 || { erreur "la commande gh (GitHub CLI) est requise : https://cli.github.com puis « gh auth login »"; exit 1; }
}
verifier_fichier() {
  [[ -f "$FICHIER" ]] || { erreur "$FICHIER_NOM introuvable dans $RACINE"; exit 1; }
  local a; for a in "${APPLIS[@]}"; do
    sha_valide "$(lire "$a")" || { erreur "$FICHIER_NOM : $(variable "$a") doit être un commit complet (40 caractères hexadécimaux)"; exit 1; }
  done
}

# SHA actuel de la branche d'environnement sur GitHub (vide si la branche n'existe pas encore)
sha_branche() {
  local s; s="$(api "repos/$PROPRIETAIRE/$(depot "$1")/git/ref/heads/$BRANCHE" --jq .object.sha || true)"
  if sha_valide "$s"; then echo "$s"; fi
}

cmd_etat() {
  verifier_gh; verifier_fichier
  echo "Environnement : $ENV_NOM (fichier $FICHIER_NOM, branche « $BRANCHE »)"
  local a ok=1 voulu actuel
  for a in "${APPLIS[@]}"; do
    voulu="$(lire "$a")"; actuel="$(sha_branche "$a")"
    if [[ "$actuel" == "$voulu" ]]; then echo "✔ $(depot "$a") : ${voulu:0:12} (branche à jour)"
    elif [[ -z "$actuel" ]]; then echo "✘ $(depot "$a") : branche « $BRANCHE » absente → bash scripts/versions.sh publier$([[ $ENV_NOM == recette ]] && echo ' --recette')"; ok=0
    else echo "✘ $(depot "$a") : fichier ${voulu:0:12}, branche ${actuel:0:12} → bash scripts/versions.sh publier"; ok=0; fi
  done
  [[ $ok == 1 ]] && echo "VERSIONS_A_JOUR" || return 1
}

cmd_proposer() {
  verifier_gh; verifier_fichier
  local a ref sha ancien change=0
  # bash 3.2 (macOS) : pas de tableau associatif, une variable ref_<appli> par application
  # shellcheck disable=SC2034  # lues par indirection (${!nom})
  local ref_backend=main ref_front=main ref_admin=main nom
  if [[ $DEPUIS_RECETTE == 1 ]]; then
    [[ $ENV_NOM == production ]] || { erreur "--depuis-recette s'utilise pour la production"; exit 2; }
    for a in "${APPLIS[@]}"; do printf -v "ref_$a" '%s' "$(sed -n "s/^$(variable "$a")=//p" "$RACINE/versions-recette.env")"; done
  fi
  for arg in ${ARGS[@]+"${ARGS[@]}"}; do
    [[ "$arg" =~ ^(backend|front|admin)=(.+)$ ]] || { erreur "argument attendu : backend=REF, front=REF ou admin=REF (reçu : $arg)"; exit 2; }
    printf -v "ref_${BASH_REMATCH[1]}" '%s' "${BASH_REMATCH[2]}"
  done
  for a in "${APPLIS[@]}"; do
    nom="ref_$a"; ref="${!nom}"
    sha="$(api "repos/$PROPRIETAIRE/$(depot "$a")/commits/$ref" --jq .sha || true)"
    sha_valide "$sha" || { erreur "$(depot "$a") : « $ref » introuvable sur GitHub"; exit 1; }
    ancien="$(lire "$a")"
    if [[ "$sha" == "$ancien" ]]; then echo "= $(depot "$a") : inchangé (${sha:0:12})"
    else
      ecrire "$a" "$sha"; change=1
      echo "→ $(depot "$a") : ${ancien:0:12} → ${sha:0:12} ($ref)"
      echo "    changements : https://github.com/$PROPRIETAIRE/$(depot "$a")/compare/$ancien...$sha"
    fi
  done
  if [[ $change == 1 ]]; then
    echo
    echo "Fichier $FICHIER_NOM mis à jour. Étapes suivantes :"
    echo "  git add $FICHIER_NOM && git commit -m \"Versions $ENV_NOM : …\" && git push"
    echo "  bash scripts/versions.sh publier$([[ $ENV_NOM == recette ]] && echo ' --recette')"
  else
    echo "Rien à changer."
  fi
}

ci_verte() {
  # Statut combiné (dont « ci-locale », publié par la CI locale) ou contrôles GitHub Actions, tous réussis
  local dep="$1" sha="$2" etat conclusions
  etat="$(api "repos/$PROPRIETAIRE/$dep/commits/$sha/status" --jq .state || true)"
  [[ "$etat" == success ]] && return 0
  conclusions="$(api "repos/$PROPRIETAIRE/$dep/commits/$sha/check-runs" --jq '[.check_runs[].conclusion] | map(. // "en_cours") | join(" ")' || true)"
  [[ -n "$conclusions" ]] || return 1
  local c; for c in $conclusions; do [[ "$c" == success || "$c" == skipped || "$c" == neutral ]] || return 1; done
  return 0
}

cmd_publier() {
  verifier_gh; verifier_fichier
  # 1. L'état publié doit être celui de wisal-deploy sur GitHub (traçabilité, retour arrière possible)
  git -C "$RACINE" fetch -q origin main 2>/dev/null || { erreur "impossible de lire origin/main de wisal-deploy (git fetch)"; exit 1; }
  [[ $SIMULATION == 1 ]] && echo "SIMULATION ($ENV_NOM) : contrôles réels, aucune écriture sur GitHub."
  if ! git -C "$RACINE" diff --quiet origin/main -- "$FICHIER_NOM" || ! git -C "$RACINE" diff --quiet HEAD -- "$FICHIER_NOM"; then
    if [[ $SIMULATION == 1 ]]; then
      echo "⚠ $FICHIER_NOM diffère de la version poussée sur GitHub : la publication réelle le refusera tant qu'il n'est pas commité et poussé."
    else
      erreur "$FICHIER_NOM diffère de la version poussée sur GitHub : git add $FICHIER_NOM && git commit && git push, puis relancer"
      exit 1
    fi
  fi
  # 2. Contrôles avant de toucher à quoi que ce soit (tout ou rien)
  local a dep sha refus=0
  for a in "${APPLIS[@]}"; do
    dep="$(depot "$a")"; sha="$(lire "$a")"
    if [[ $ENV_NOM == production ]]; then
      local statut; statut="$(api "repos/$PROPRIETAIRE/$dep/compare/main...$sha" --jq .status || true)"
      if [[ "$statut" != identical && "$statut" != behind ]]; then
        erreur "$dep : ${sha:0:12} n'est pas un commit de main (statut « ${statut:-introuvable} ») : la production ne reçoit que du code fusionné"; refus=1; continue
      fi
    fi
    if [[ $SANS_CI == 0 ]] && ! ci_verte "$dep" "$sha"; then
      erreur "$dep : CI non verte pour ${sha:0:12} (ni statut « ci-locale » ni contrôles GitHub réussis) ; --sans-controle-ci pour passer outre (à noter dans le commit)"; refus=1
    fi
  done
  [[ $refus == 0 ]] || { erreur "rien n'a été publié"; exit 1; }
  # 3. Placement des branches d'environnement (déplacement forcé : un retour arrière recule la branche)
  local actuel; local -a changes=()
  for a in "${APPLIS[@]}"; do
    dep="$(depot "$a")"; sha="$(lire "$a")"; actuel="$(sha_branche "$a")"
    if [[ "$actuel" == "$sha" ]]; then echo "= $dep : branche « $BRANCHE » déjà sur ${sha:0:12}"; continue; fi
    if [[ $SIMULATION == 1 ]]; then
      if [[ -z "$actuel" ]]; then echo "→ $dep : créerait la branche « $BRANCHE » sur $sha"
      else echo "→ $dep : déplacerait la branche « $BRANCHE » de ${actuel:0:12} vers $sha"; fi
      changes+=("$a"); continue
    fi
    if [[ -z "$actuel" ]]; then
      api -X POST "repos/$PROPRIETAIRE/$dep/git/refs" -f "ref=refs/heads/$BRANCHE" -f "sha=$sha" >/dev/null \
        || { erreur "$dep : création de la branche « $BRANCHE » refusée (droits du compte gh ?)"; exit 1; }
    else
      api -X PATCH "repos/$PROPRIETAIRE/$dep/git/refs/heads/$BRANCHE" -f "sha=$sha" -F force=true >/dev/null \
        || { erreur "$dep : déplacement de la branche « $BRANCHE » refusé (règle de protection ?)"; exit 1; }
    fi
    echo "✔ $dep : branche « $BRANCHE » → ${sha:0:12}"; changes+=("$a")
  done
  echo
  if [[ $SIMULATION == 1 ]]; then
    echo "Simulation terminée : ${#changes[@]} branche(s) à placer, rien n'a été écrit sur GitHub."
    echo "SIMULATION_OK"; return 0
  fi
  if [[ ${#changes[@]} == 0 ]]; then echo "Branches déjà à jour : rien à redéployer."; echo "VERSIONS_PUBLIEES"; return 0; fi
  local suf=""; [[ $ENV_NOM == recette ]] && suf="-test"
  local compose=wisal; [[ $ENV_NOM == recette ]] && compose=wisal-recette
  echo "À faire maintenant dans Dokploy (un à la fois, attendre « Done ») :"
  for a in ${changes[@]+"${changes[@]}"}; do
    case "$a" in
      backend) echo "  - Compose « $compose » → Deploy (API : 10 à 30 s de coupure, migrations appliquées au démarrage)" ;;
      front) echo "  - Application « wisal-front$suf » → Deploy" ;;
      admin) echo "  - Application « wisal-admin$suf » → Deploy" ;;
    esac
  done
  echo "Puis : bash scripts/wisal-doctor.sh --depuis-mon-poste https://$([[ $ENV_NOM == recette ]] && echo test.)wisal.ma"
  echo "VERSIONS_PUBLIEES"
}

cmd_retour() {
  verifier_fichier
  git -C "$RACINE" diff --quiet HEAD -- "$FICHIER_NOM" || { erreur "$FICHIER_NOM a des modifications non commitées"; exit 1; }
  local cible="${ARGS[0]-}"
  if [[ -z "$cible" ]]; then
    # Avant-dernier état du fichier dans l'historique de wisal-deploy
    cible="$(git -C "$RACINE" log --format=%H -n 2 -- "$FICHIER_NOM" | sed -n 2p)"
    [[ -n "$cible" ]] || { erreur "aucun état précédent de $FICHIER_NOM dans l'historique"; exit 1; }
  fi
  git -C "$RACINE" cat-file -e "$cible:$FICHIER_NOM" 2>/dev/null || { erreur "$FICHIER_NOM absent du commit $cible"; exit 1; }
  git -C "$RACINE" show "$cible:$FICHIER_NOM" >"$FICHIER"
  if git -C "$RACINE" diff --quiet HEAD -- "$FICHIER_NOM"; then echo "Les versions sont déjà celles de ${cible:0:12} : rien à faire."; return 0; fi
  git -C "$RACINE" --no-pager diff --no-color HEAD -- "$FICHIER_NOM" | grep -E '^[-+]WISAL_' || true
  git -C "$RACINE" commit -q -m "Retour arrière des versions $ENV_NOM (état de ${cible:0:12})" -- "$FICHIER_NOM" \
    || { erreur "commit impossible (git config user.name / user.email ?)"; exit 1; }
  echo "✔ $FICHIER_NOM remis à l'état de ${cible:0:12} et commité."
  echo "Étapes suivantes : git push, puis bash scripts/versions.sh publier$([[ $ENV_NOM == recette ]] && echo ' --recette') (contrôles identiques), puis Deploy dans Dokploy."
  echo "Attention : si la version retirée contenait une migration de base incompatible (signalée dans sa PR), restaurer d'abord la sauvegarde (docs/09 § 13.4)."
  echo "VERSIONS_RETOUR_OK"
}

case "$ACTION" in
  etat) cmd_etat ;;
  proposer) cmd_proposer ;;
  publier) cmd_publier ;;
  retour) cmd_retour ;;
  ""|aide|-h|--aide) aide; [[ -n "$ACTION" ]] || exit 2 ;;
  *) erreur "action inconnue : $ACTION"; aide; exit 2 ;;
esac
