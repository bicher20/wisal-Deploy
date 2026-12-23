#!/usr/bin/env bash
# Tests de scripts/versions.sh, sans GitHub : un faux « gh » sert les commits, statuts de CI et branches depuis un
# dossier d'état, et un faux dépôt GitHub (dépôt git nu local) joue le rôle d'origin pour wisal-deploy.
# main de ce faux dépôt est PROTÉGÉE (tout envoi direct est refusé) : seule la fusion d'une PR la fait avancer.
# Parcours : proposer → refus tant que la PR n'est pas fusionnée → pr → publier (création des branches) →
# état à jour → nouvelle version → retour arrière (branches reculées) ; refus d'un commit hors main, d'une CI rouge,
# incomplète ou remplacée par le statut d'un autre service, d'un SHA invalide ; tout ou rien (aucune branche touchée
# quand un contrôle échoue) ; recette séparée. Avec jq (CI), les filtres --jq du script sont appliqués à du vrai JSON.
# Usage : bash tests/tester-versions.sh   → VERSIONS_TEST_OK
# shellcheck disable=SC2319,SC2059  # SC2059 : SQL des essais écrit avec \n ; « [[ condition ]]; verifier $? » : code de la condition voulu
set -uo pipefail
ICI="$(cd "$(dirname "$0")" && pwd)"
SOURCE="$(cd "$ICI/.." && pwd)"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
echecs=0; total=0
verifier() { total=$((total + 1)); if [[ "$1" == 0 ]]; then printf '  ok  %s\n' "$2"; else printf '  KO  %s\n' "$2"; echecs=$((echecs + 1)); fi; }
sha() { printf '%040x' "$1"; }   # SHA factice déterministe (40 caractères hexadécimaux)

# Faux GitHub ------------------------------------------------------------------------------------------------
E="$TMP/etat"; mkdir -p "$E/refs" "$E/commits" "$E/compare" "$E/status" "$E/checks" "$TMP/bin"
cat >"$TMP/bin/gh" <<'GH'
#!/usr/bin/env bash
E="$GH_ETAT"; methode=GET; champs=()
if [[ "$1 $2" == "pr create" ]]; then
  [[ -f "$E/refus_pr" ]] && exit 1
  shift 2; while [[ $# -gt 0 ]]; do case "$1" in --head) tete="$2" ;; --title) titre="$2" ;; --body) corps="$2" ;; --base) base="$2" ;; esac; shift 2; done
  echo "PR $base $tete" >>"$E/journal"; echo "$tete" >"$E/pr_branche"; printf '%s\n%s\n' "$titre" "$corps" >"$E/pr_texte"
  echo "https://github.com/bicher20/wisal-Deploy/pull/1"; exit 0
fi
[[ "$1" == api ]] || exit 1; shift; filtre=""
# Fichier « a<TAB>b… » → le même, ou, avec jq, du JSON comme GitHub passé dans le filtre du script
rendre() { # $1 fichier ; $2 programme jq qui reconstruit la réponse de GitHub
  [[ -f "$1" ]] || return 0
  if command -v jq >/dev/null 2>&1; then jq -R -s "[split(\"\n\")[] | select(length > 0) | split(\"\t\")] | $2" "$1" | jq -r "$filtre" | tr -d '\r'; else cat "$1"; fi
}
while [[ $# -gt 0 ]]; do
  case "$1" in
    -X) methode="$2"; shift 2 ;;
    -f|-F) champs+=("$2"); shift 2 ;;
    --jq) filtre="$2"; shift 2 ;;
    --paginate) shift ;;
    *) chemin="$1"; shift ;;
  esac
done
echo "$methode $chemin ${champs[*]}" >>"$E/journal"
val() { local c; for c in "${champs[@]}"; do [[ "$c" == "$1="* ]] && echo "${c#*=}"; done; }
# Comme le vrai gh (2.x) : sur une erreur HTTP, corps JSON de l'erreur sur la sortie STANDARD (même avec --jq),
# message court sur la sortie d'erreur, code 1
introuvable() { echo "{\"message\":\"$1\",\"status\":\"404\"}"; echo "gh: $1 (HTTP 404)" >&2; exit 1; }
if [[ "$chemin" =~ ^repos/[^/]+/([^/]+)/git/ref/heads/(.+)$ ]]; then
  f="$E/refs/${BASH_REMATCH[1]}_${BASH_REMATCH[2]}"; [[ -f "$f" ]] && cat "$f" || introuvable "Not Found"
elif [[ $methode == POST && "$chemin" =~ ^repos/[^/]+/([^/]+)/git/refs$ ]]; then
  r="$(val ref)"; echo "$(val sha)" >"$E/refs/${BASH_REMATCH[1]}_${r#refs/heads/}"
elif [[ $methode == PATCH && "$chemin" =~ ^repos/[^/]+/([^/]+)/git/refs/heads/(.+)$ ]]; then
  [[ -f "$E/refus_patch" ]] && exit 1
  # GitHub refuse de déplacer une branche qui n'existe pas (422 « Reference does not exist »)
  [[ -f "$E/refs/${BASH_REMATCH[1]}_${BASH_REMATCH[2]}" ]] || introuvable "Reference does not exist"
  echo "$(val sha)" >"$E/refs/${BASH_REMATCH[1]}_${BASH_REMATCH[2]}"
elif [[ "$chemin" =~ ^repos/[^/]+/([^/]+)/compare/main\.\.\.(.+)$ ]]; then
  f="$E/compare/${BASH_REMATCH[1]}_${BASH_REMATCH[2]}"; [[ -f "$f" ]] && cat "$f" || echo diverged
elif [[ "$chemin" =~ ^repos/[^/]+/([^/]+)/commits/([^/]+)/status\?per_page=100$ ]]; then
  rendre "$E/status/${BASH_REMATCH[1]}_${BASH_REMATCH[2]}" '{state: "sans effet", statuses: map({context: .[0], state: .[1]})}'
elif [[ "$chemin" =~ ^repos/[^/]+/([^/]+)/commits/([^/]+)/check-runs\?per_page=100$ ]]; then
  [[ -f "$E/checks_panne" ]] && introuvable "Server Error"
  rendre "$E/checks/${BASH_REMATCH[1]}_${BASH_REMATCH[2]}" '{check_runs: map({name: .[0], app: {slug: .[1]}, status: (if .[2] == "en_cours" then "in_progress" else "completed" end), conclusion: (if .[2] == "en_cours" then null else .[2] end)})}'
elif [[ "$chemin" =~ ^repos/[^/]+/([^/]+)/commits/([0-9a-f]{40})$ ]]; then
  echo "${BASH_REMATCH[2]}"
elif [[ "$chemin" =~ ^repos/[^/]+/([^/]+)/commits/(.+)$ ]]; then
  f="$E/commits/${BASH_REMATCH[1]}_${BASH_REMATCH[2]//\//_}"; [[ -f "$f" ]] && cat "$f" || introuvable "No commit found for SHA: ${BASH_REMATCH[2]}"
else
  exit 1
fi
GH
chmod +x "$TMP/bin/gh"
export PATH="$TMP/bin:$PATH" GH_ETAT="$E"
commit() { echo "$3" >"$E/commits/wisal-$1_$2"; }          # commit APPLI REF SHA : REF (main, tag, sha) → SHA
sur_main() { echo identical >"$E/compare/wisal-$1_$2"; }     # le commit est sur main
# Contrôles GitHub Actions du commit : ci APPLI SHA [qualite] [secrets] [dependances] (« - » : contrôle absent)
ci() {
  local f="$E/checks/wisal-$1_$2" i=3 nom; : >"$f"
  for nom in qualite secrets dependances; do [[ "${!i:-success}" == - ]] || printf '%s\tgithub-actions\t%s\n' "$nom" "${!i:-success}" >>"$f"; i=$((i + 1)); done
}
controle() { printf '%s\t%s\t%s\n' "$3" "$4" "$5" >>"$E/checks/wisal-$1_$2"; }  # contrôle ajouté : NOM APPLICATION CONCLUSION
statut() { printf '%s\t%s\n' "$3" "$4" >>"$E/status/wisal-$1_$2"; }              # statut de commit : CONTEXTE ÉTAT
sans_ci() { rm -f "$E/checks/wisal-$1_$2" "$E/status/wisal-$1_$2"; }
branche() { cat "$E/refs/wisal-$1_$2" 2>/dev/null; }
nb_ecritures() { { grep -E '^(POST|PATCH) ' "$E/journal" 2>/dev/null || true; } | wc -l | tr -d ' '; }

# Copie de travail de wisal-deploy avec un « GitHub » local -------------------------------------------------
D="$TMP/wisal-deploy"; mkdir -p "$D/scripts"
cp "$SOURCE/scripts/versions.sh" "$D/scripts/"; cp "$SOURCE/versions.env" "$SOURCE/versions-recette.env" "$D/"
git init -q --bare "$TMP/origine.git"
git -C "$D" init -q -b main; git -C "$D" config user.email test@exemple.ma; git -C "$D" config user.name Test; git -C "$D" config push.negotiate false
A1=$(sha 1); B1=$(sha 2); C1=$(sha 3); A2=$(sha 11); B2=$(sha 12); X=$(sha 99)
sed -i.bak -E "s/^(WISAL_[A-Z]+_VERSION)=.*/\1=$(sha 0)/" "$D/versions.env" "$D/versions-recette.env"
rm -f "$D"/*.bak
git -C "$D" add -A; git -C "$D" commit -q -m initial; git -C "$D" remote add origin "$TMP/origine.git"; git -C "$D" push -q origin main
O() { git --git-dir="$TMP/origine.git" -c user.name=GitHub -c user.email=noreply@exemple.ma "$@"; }
# shellcheck disable=SC2016  # texte du script écrit, évalué par git
printf '#!/bin/sh\n[ "$1" = refs/heads/main ] && { echo "main est protégée" >&2; exit 1; }\nexit 0\n' >"$TMP/origine.git/hooks/update"; chmod +x "$TMP/origine.git/hooks/update"
V() { (cd "$D" && bash scripts/versions.sh "$@"); }
# Fusion de la PR ouverte, comme sur GitHub (commit de fusion), puis « git pull » sur le poste
fusionner() {
  local b; b="$(cat "$E/pr_branche")"
  O update-ref refs/heads/main "$(O commit-tree "$b^{tree}" -p main -p "$b" -m "Fusion de la PR")" && O update-ref -d "refs/heads/$b" && git -C "$D" pull -q --ff-only origin main
}
livrer() { V pr "$@" >"$TMP/pr" 2>&1 && fusionner; }   # pr + fusion + git pull

echo "Proposer"
commit backend main "$A1"; commit front main "$B1"; commit admin main "$C1"; commit front v1.2.0 "$B2"
V proposer >"$TMP/p1" 2>&1; code=$?
[[ $code == 0 ]] && grep -qx "WISAL_BACKEND_VERSION=$A1" "$D/versions.env" && grep -qx "WISAL_FRONT_VERSION=$B1" "$D/versions.env" && grep -qx "WISAL_ADMIN_VERSION=$C1" "$D/versions.env"
verifier $? "proposer : SHA de main des 3 dépôts écrits dans versions.env"
grep -q "compare/$(sha 0)...$A1" "$TMP/p1"; verifier $? "proposer : lien vers la liste des changements"
grep -q '^# Versions déployées' "$D/versions.env"; verifier $? "proposer : en-tête du fichier conservé"
cp "$D/versions.env" "$TMP/avant"; V proposer front=inexistant >"$TMP/p2" 2>&1; code=$?
[[ $code == 1 ]] && cmp -s "$D/versions.env" "$TMP/avant"; verifier $? "proposer : référence introuvable refusée, fichier intact"
V proposer front=v1.2.0 >/dev/null 2>&1 && grep -qx "WISAL_FRONT_VERSION=$B2" "$D/versions.env"; verifier $? "proposer : étiquette (tag) convertie en SHA"
V proposer front=main >/dev/null 2>&1
V proposer pirate=main >/dev/null 2>&1; [[ $? == 2 ]]; verifier $? "proposer : application inconnue refusée (code 2)"

echo "Publier : garde-fous"
sur_main backend "$A1"; sur_main front "$B1"; sur_main admin "$C1"
ci backend "$A1"; ci front "$B1"; ci admin "$C1"
refus_publier() { # $1 texte attendu, $2 intitulé
  local n; n=$(nb_ecritures); V publier >"$TMP/refus" 2>&1; local code=$?
  [[ $code == 1 && $(nb_ecritures) == "$n" ]] && grep -qF "$1" "$TMP/refus"; verifier $? "$2"
}
refus_publier 'diffère de la version poussée' "publier : refusé tant que versions.env n'est pas sur main (aucune branche touchée)"

echo "Ouvrir la PR (main protégée)"
echo "note personnelle" >"$D/brouillon.txt"; tete=$(git -C "$D" rev-parse HEAD); cp "$D/versions.env" "$TMP/voulu"
V pr >"$TMP/pr0" 2>&1; code=$?; b="$(cat "$E/pr_branche" 2>/dev/null)"
[[ $code == 0 && "$b" == versions/production-* ]] && grep -q VERSIONS_PR_OUVERTE "$TMP/pr0" && grep -q "^PR main $b" "$E/journal"; verifier $? "pr : branche envoyée et PR ouverte vers main"
[[ "$(O diff --name-only main "$b")" == versions.env ]] && cmp -s <(O show "$b:versions.env") "$TMP/voulu"; verifier $? "pr : la branche ne contient que versions.env, avec les versions proposées"
[[ "$(git -C "$D" rev-parse HEAD)" == "$tete" && "$(git -C "$D" symbolic-ref --short HEAD)" == main && -f "$D/brouillon.txt" && -z "$(git -C "$D" status --porcelain --untracked-files=no)" ]]; verifier $? "pr : branche et autres fichiers du poste non touchés"
grep -q "wisal-backend/compare/$(sha 0)...$A1" "$E/pr_texte"; verifier $? "pr : liens vers les changements dans la description"
grep -q -- '--admin' "$TMP/pr0"; verifier $? "pr : procédure d'urgence indiquée"
cp "$TMP/voulu" "$D/versions.env"; refus_publier 'diffère de la version poussée' "publier : refusé tant que la PR n'est pas fusionnée"; git -C "$D" checkout -q -- versions.env
fusionner; verifier $? "fusion puis git pull sans conflit"
V pr >"$TMP/pr1" 2>&1 && grep -q 'aucune PR à ouvrir' "$TMP/pr1"; verifier $? "pr sans changement : rien à ouvrir"
! git -C "$D" push -q --force origin "HEAD^:refs/heads/main" 2>/dev/null; verifier $? "témoin : un envoi direct sur main est bien refusé"

echo "Contrôle de la CI"
rm -f "$E/compare/wisal-admin_$C1"
refus_publier "wisal-admin : ${C1:0:12} n'est pas un commit de main" "publier : commit hors main refusé en production, tout ou rien"
sur_main admin "$C1"
ci front "$B1" failure; refus_publier 'en échec : qualite (failure)' "publier : CI rouge refusée, aucune branche touchée"
ci front "$B1" -; refus_publier 'absent ou non réussi : qualite' "publier : « qualite » absente, « secrets » et « dependances » vertes → refus (A13-1)"
ci front "$B1" success skipped; refus_publier 'absent ou non réussi : secrets' "publier : contrôle obligatoire sauté → refus"
ci front "$B1" en_cours; refus_publier 'absent ou non réussi : qualite' "publier : contrôle obligatoire en cours → refus"
ci front "$B1" -; controle front "$B1" qualite autre-service success; refus_publier 'absent ou non réussi : qualite' "publier : « qualite » posée par une autre application → refus"
ci front "$B1" failure; statut front "$B1" deploiement/apercu success; refus_publier 'en échec : qualite' "publier : statut vert d'un autre service et « qualite » en échec → refus (A15-9)"
ci front "$B1" -; refus_publier 'absent ou non réussi : qualite' "publier : statut vert d'un autre service et « qualite » absente → refus (A15-9)"
sans_ci front "$B1"; statut front "$B1" ci-locale-2 success; refus_publier 'absent ou non réussi : qualite secrets dependances' "publier : contexte voisin de « ci-locale » → refus"
sans_ci front "$B1"; ci front "$B1" failure - -; statut front "$B1" ci-locale success; refus_publier 'en échec : qualite' "publier : « ci-locale » verte et contrôle GitHub rouge → le rouge l'emporte"
sans_ci front "$B1"; statut front "$B1" ci-locale failure; refus_publier 'en échec : ci-locale' "publier : « ci-locale » en échec → refus"
sans_ci front "$B1"; ci front "$B1"; controle front "$B1" image github-actions failure; refus_publier 'en échec : image' "publier : contrôle non obligatoire en échec → refus"
ci front "$B1"; controle front "$B1" image github-actions en_cours; refus_publier 'encore en cours : image' "publier : contrôle encore en cours → refus"
ci front "$B1"; statut front "$B1" analyse failure; refus_publier 'en échec : analyse' "publier : statut d'un autre service en échec → refus"
sans_ci front "$B1"; ci front "$B1"; touch "$E/checks_panne"; refus_publier 'illisibles' "publier : GitHub ne répond pas → refus"; rm -f "$E/checks_panne"
sans_ci front "$B1"; ci front "$B1" en_cours - -; statut front "$B1" ci-locale success
V publier --simulation >"$TMP/loc" 2>&1; verifier $? "publier : « ci-locale » seule verte (Actions en attente) → accepté"
sans_ci front "$B1"; ci front "$B1"; controle front "$B1" image github-actions skipped

echo "Publier : création des branches"
V etat >"$TMP/etat0" 2>&1; code=$?
[[ $code == 1 ]] && [[ $(grep -c 'branche « production » absente' "$TMP/etat0") == 3 ]] && ! grep -q 'message' "$TMP/etat0"
verifier $? "etat : branches « production » encore absentes signalées comme absentes (pas d'erreur JSON prise pour un SHA)"
n=$(nb_ecritures); V publier --simulation >"$TMP/sim1" 2>&1; code=$?
[[ $code == 0 && $(nb_ecritures) == "$n" ]] && [[ $(grep -c "créerait la branche « production »" "$TMP/sim1") == 3 ]] && grep -q SIMULATION_OK "$TMP/sim1" && [[ -z "$(branche backend production)" ]]
verifier $? "publier --simulation : 3 créations annoncées, aucune écriture sur GitHub"
rm -f "$E/compare/wisal-admin_$C1"; V publier --simulation >"$TMP/sim2" 2>&1; code=$?; sur_main admin "$C1"
[[ $code == 1 && $(nb_ecritures) == "$n" ]] && grep -q "wisal-admin : ${C1:0:12} n'est pas un commit de main" "$TMP/sim2"; verifier $? "publier --simulation : refus annoncé (code 1) quand un contrôle échoue, aucune écriture"
V publier >"$TMP/pub4" 2>&1; code=$?
[[ $code == 0 && $(branche backend production) == "$A1" && $(branche front production) == "$B1" && $(branche admin production) == "$C1" ]]
verifier $? "publier : branches « production » créées sur les commits de versions.env (contrôles GitHub Actions acceptés)"
grep -q 'Compose « wisal » → Deploy' "$TMP/pub4" && grep -q 'Application « wisal-front » → Deploy' "$TMP/pub4" && grep -q VERSIONS_PUBLIEES "$TMP/pub4"
verifier $? "publier : liste des Deploy à faire dans Dokploy"
[[ $(grep -c '^POST ' "$E/journal") == 3 ]]; verifier $? "publier : 3 créations de branche"
V etat >"$TMP/etat1" 2>&1 && grep -q VERSIONS_A_JOUR "$TMP/etat1" && ! grep -q 'non publiable' "$TMP/etat1"; verifier $? "etat : branches à jour"
ci admin "$C1" failure; V etat >"$TMP/etat1b" 2>&1; grep -q "⚠ wisal-admin : ${C1:0:12} non publiable en l'état, en échec : qualite" "$TMP/etat1b"; verifier $? "etat : version déclarée dont la CI n'est pas verte signalée (A12-5)"; ci admin "$C1"
n=$(nb_ecritures); V publier >"$TMP/pub5" 2>&1
[[ $(nb_ecritures) == "$n" ]] && grep -q 'rien à redéployer' "$TMP/pub5"; verifier $? "publier deux fois : aucune écriture, rien à redéployer"

echo "Nouvelle version puis retour arrière"
commit backend main "$A2"; sur_main backend "$A2"; ci backend "$A2"
V proposer >/dev/null 2>&1; livrer
V publier >"$TMP/pub6" 2>&1; code=$?
[[ $code == 0 && $(branche backend production) == "$A2" && $(branche front production) == "$B1" ]] && grep -q 'Compose « wisal » → Deploy' "$TMP/pub6" && ! grep -q 'wisal-front » → Deploy' "$TMP/pub6"
verifier $? "publier : seule l'API avance, seul le Compose est à redéployer"
V etat >/dev/null 2>&1; echo "$X" >"$E/refs/wisal-admin_production"
V etat >"$TMP/etat2" 2>&1; code=$?
[[ $code == 1 ]] && grep -q "wisal-admin : fichier ${C1:0:12}, branche ${X:0:12}" "$TMP/etat2"; verifier $? "etat : écart fichier / branche signalé"
echo "$C1" >"$E/refs/wisal-admin_production"
V retour >"$TMP/ret" 2>&1; code=$?
[[ $code == 0 ]] && grep -qx "WISAL_BACKEND_VERSION=$A1" "$D/versions.env" && grep -q VERSIONS_RETOUR_OK "$TMP/ret" && grep -q 'versions.sh pr' "$TMP/ret"
verifier $? "retour : versions.env remis à l'état précédent, PR demandée (aucun envoi direct)"
V publier >/dev/null 2>&1; [[ $? == 1 && $(branche backend production) == "$A2" ]]; verifier $? "retour : publication refusée tant que la PR n'est pas fusionnée"
livrer && grep -q '^Retour arrière des versions production (état de' "$E/pr_texte"; verifier $? "retour : PR nommée « Retour arrière… », fusionnée"
V publier >"$TMP/pub7" 2>&1; code=$?
[[ $code == 0 && $(branche backend production) == "$A1" ]] && grep -q "^PATCH repos/bicher20/wisal-backend/git/refs/heads/production sha=$A1 force=true" "$E/journal"
verifier $? "retour : branche reculée (déplacement forcé) puis Deploy"
premier=$(git -C "$D" log --format=%H --reverse | head -n 1)
V retour "$premier" >/dev/null 2>&1 && grep -qx "WISAL_BACKEND_VERSION=$(sha 0)" "$D/versions.env"; verifier $? "retour COMMIT : état d'un commit précis de wisal-deploy"
touch "$E/refus_pr"; V pr >"$TMP/pr2" 2>&1; code=$?; rm -f "$E/refus_pr"
[[ $code == 1 ]] && grep -q 'compare/main...versions/production-' "$TMP/pr2"; verifier $? "pr : ouverture refusée par GitHub → adresse pour l'ouvrir à la main"

echo "Recette et cas d'erreur"
commit backend feat-x "$X"; ci backend "$X"
V proposer --recette backend=feat-x front=main admin=main >/dev/null 2>&1 && grep -qx "WISAL_BACKEND_VERSION=$X" "$D/versions-recette.env"
verifier $? "proposer --recette : versions-recette.env seulement"
livrer --recette; verifier $? "pr --recette : PR de versions-recette.env fusionnée"
V publier --recette >"$TMP/rec" 2>&1; code=$?
[[ $code == 0 && $(branche backend recette) == "$X" && $(branche backend production) == "$A1" ]] && grep -q 'Compose « wisal-recette »' "$TMP/rec" && grep -q 'wisal-front-test' "$TMP/rec" && [[ "$(grep -oE 'wisal-(recette|admin-test|front-test) » → Deploy' "$TMP/rec" | cut -d' ' -f1 | tr '\n' ' ')" == "wisal-recette wisal-admin-test wisal-front-test " ]]
verifier $? "publier --recette : branche « recette », commit hors main permis, production intacte ; Deploy dans l'ordre API, admin, site"
V proposer --depuis-recette >/dev/null 2>&1 && grep -qx "WISAL_BACKEND_VERSION=$X" "$D/versions.env"; verifier $? "proposer --depuis-recette : la production reprend exactement la recette"
livrer
V publier >"$TMP/pub8" 2>&1; code=$?
[[ $code == 1 ]] && grep -q "wisal-backend : ${X:0:12} n'est pas un commit de main" "$TMP/pub8"; verifier $? "promotion d'un commit non fusionné refusée en production"
V publier --sans-controle-ci >/dev/null 2>&1; [[ $? == 1 ]]; verifier $? "--sans-controle-ci ne lève pas la règle « commit de main »"
sed -i.bak 's/^WISAL_FRONT_VERSION=.*/WISAL_FRONT_VERSION=main/' "$D/versions.env"; rm -f "$D/versions.env.bak"
V publier >"$TMP/pub9" 2>&1; [[ $? == 1 ]] && grep -q 'commit complet' "$TMP/pub9"; verifier $? "SHA invalide (nom de branche) refusé"
V inconnu >/dev/null 2>&1; [[ $? == 2 ]]; verifier $? "action inconnue : code 2"
bash -n "$SOURCE/scripts/versions.sh"; verifier $? "syntaxe bash"
grep -qE 'declare -A|mapfile|readarray|\$\{[a-z_]+,,\}' "$SOURCE/scripts/versions.sh"; [[ $? == 1 ]]; verifier $? "compatible bash 3.2 (macOS) : ni tableau associatif ni mapfile"

echo "Préparer l'API sur le serveur (preparer-api.sh, faux Docker)"
P="$TMP/docker"; mkdir -p "$P/bin"
cat >"$P/bin/docker" <<'DK'
#!/usr/bin/env bash
# Images : une ligne « nom identifiant » dans $FAUX/images ; migrations d'une image dans $FAUX/m_<identifiant>/
F="$FAUX"; echo "$*" >>"$F/journal"
id_de() { sed -n "s#^$1 ##p" "$F/images" | tail -n 1; }
case "$1 $2" in
  "ps -aq") echo c1; echo c2 ;;
  "inspect -f")
    case "$3 $4" in
      *Config.Image*c1) echo wisal-backend:dokploy-test ;; *Config.Image*c2) echo wisal-backend:dokploy ;;
      *project.config_files*) echo "$F/compose.yml" ;; *compose.project*c2) echo wisal-prod-x ;; *compose.project*) echo wisal-recette-x ;;
      *State*) echo healthy ;; *.Image*) echo ancienne ;;
    esac ;;
  "image inspect") if [[ "$3" == -f ]]; then id_de "$5"; else [[ -n "$(id_de "$3")" ]]; fi ;;
  "tag "*) i="$(id_de "$2")"; echo "$3 ${i:-$2}" >>"$F/images" ;;
  "run --rm")
    [[ -f "$F/panne" && "$*" =~ $(cat "$F/panne") ]] && { echo "docker: Error response from daemon" >&2; exit 125; }
    cd "$F/m_$(id_de "$7")" && shift 5 && if [[ "$1" == ls ]]; then ls; else cat "${3#drizzle/}"; fi ;;
  "compose -p")
    case " $* " in
      *" build api "*) [[ -f "$F/construction_ko" ]] && exit 1; echo "wisal-backend:dokploy $(cat "$F/construite")" >>"$F/images" ;;
      *" run --rm --no-deps -T api node dist/src/db/migrate.js "*) [[ ! -f "$F/migration_ko" ]] ;;
    esac ;;
esac
DK
chmod +x "$P/bin/docker"; touch "$P/compose.yml"
mkdir -p "$P/m_ancienne" "$P/m_nouvelle" "$P/m_risquee"
echo 'create table a();' | tee "$P/m_ancienne/0001_a.sql" "$P/m_nouvelle/0001_a.sql" >"$P/m_risquee/0001_a.sql"
echo 'ALTER TABLE "outbox" ADD COLUMN "outages" integer DEFAULT 0 NOT NULL;' >"$P/m_nouvelle/0002_b.sql"
echo 'ALTER TABLE "users" DROP COLUMN "nom";' >"$P/m_risquee/0002_b.sql"
prep() { # $1 image construite ; reste : options
  echo "$1" >"$P/construite"; shift; echo "wisal-backend:dokploy ancienne" >"$P/images"; : >"$P/journal"
  FAUX="$P" PATH="$P/bin:$PATH" bash "$SOURCE/scripts/preparer-api.sh" "$@" >"$TMP/prep" 2>&1
}
image() { sed -n "s#^$1 ##p" "$P/images" | tail -n 1; }
prep nouvelle; [[ $? == 0 && "$(image wisal-backend:precedente)" == ancienne && "$(image wisal-backend:dokploy)" == nouvelle ]] && grep -q API_PREPAREE "$TMP/prep" && grep -q 0002_b.sql "$TMP/prep" && ! grep -q 0001_a.sql "$TMP/prep" && ! grep -qE ' (up|stop|rm|down) ' "$P/journal" && grep -q -- '-p wisal-prod-x .*migrate.js' "$P/journal"
verifier $? "préparer : ancienne image gardée, nouvelle construite et migrée, aucun service touché (instance de production)"
touch "$P/migration_ko"; prep nouvelle; [[ $? == 1 && "$(image wisal-backend:dokploy)" == ancienne ]] && grep -q "L'ancienne API reste en ligne" "$TMP/prep" && ! grep -q ' up ' "$P/journal"
verifier $? "préparer : migration en échec → ancienne image remise, ancienne API jamais arrêtée"; rm -f "$P/migration_ko"
touch "$P/construction_ko"; prep nouvelle; [[ $? == 1 && "$(image wisal-backend:dokploy)" == ancienne ]] && ! grep -q migrate.js "$P/journal"
verifier $? "préparer : construction en échec → aucune migration"; rm -f "$P/construction_ko"
prep risquee; [[ $? == 1 && "$(image wisal-backend:dokploy)" == ancienne ]] && grep -q 'DROP COLUMN' "$TMP/prep" && ! grep -q migrate.js "$P/journal"
verifier $? "préparer : migration qui retire une colonne refusée tant qu'elle n'est pas déclarée vérifiée"
prep risquee --migrations-verifiees && grep -q migrate.js "$P/journal"; verifier $? "préparer --migrations-verifiees : acceptée"
# Lecture impossible d'une image : jamais prise pour « aucune migration nouvelle » ni pour « aucun risque »
arrete() { # $1 texte attendu, $2 intitulé (après prep)
  local code=$?; [[ $code == 1 && "$(image wisal-backend:dokploy)" == ancienne ]] && grep -qF "$1" "$TMP/prep" && ! grep -q migrate.js "$P/journal"; verifier $? "$2"
}
echo 'dokploy drizzle$' >"$P/panne"; prep risquee; arrete "illisible" "préparer : liste des migrations de la nouvelle image illisible → arrêt"
echo 'precedente drizzle$' >"$P/panne"; prep nouvelle; arrete "illisible" "préparer : liste des migrations de l'image en service illisible → arrêt"
echo 'drizzle/0002_b.sql$' >"$P/panne"; prep risquee; arrete "0002_b.sql illisible" "préparer : fichier d'une migration illisible → arrêt"
prep risquee --migrations-verifiees; arrete "0002_b.sql illisible" "préparer --migrations-verifiees : fichier illisible → arrêt aussi"; rm -f "$P/panne"
mkdir -p "$P/m_vide"; prep vide; arrete "illisible" "préparer : nouvelle image sans aucune migration → arrêt"
essai_sql() { # $1 SQL, $2 intitulé : la migration doit être refusée
  mkdir -p "$P/m_sql"; cp "$P/m_ancienne/0001_a.sql" "$P/m_sql/"; printf "$1" >"$P/m_sql/0002_b.sql"; prep sql; arrete "0002_b.sql retire" "préparer : $2 → refus"
}
essai_sql 'ALTER TABLE "users" DROP\nCOLUMN "nom";\n' "DROP et COLUMN sur deux lignes"
essai_sql 'ALTER TABLE "users" DROP\r\n\t COLUMN "nom";\n' "DROP et COLUMN séparés par une fin de ligne Windows et une tabulation"
essai_sql 'ALTER TABLE "users" DROP -- ancien nom\n  COLUMN "nom";\n' "DROP et COLUMN séparés par un commentaire"
essai_sql 'ALTER TABLE "users" ALTER COLUMN "age"\n TYPE text;\n' "changement de type sans SET DATA"
essai_sql 'ALTER TABLE "users" ADD COLUMN "a" text\n NOT NULL;\n' "colonne obligatoire sans valeur par défaut"
printf '' >"$P/m_sql/0002_b.sql"; prep sql; arrete "0002_b.sql illisible" "préparer : fichier de migration vide → arrêt"
prep ancienne && grep -q API_INCHANGEE "$TMP/prep" && ! grep -q migrate.js "$P/journal"; verifier $? "préparer : version déjà en service, rien à faire"
prep nouvelle --revenir; [[ $? == 1 ]] && grep -q 'aucune image gardée' "$TMP/prep"; verifier $? "revenir sans image gardée : refus"
printf 'wisal-backend:precedente ancienne\nwisal-backend:dokploy nouvelle\n' >"$P/images"; : >"$P/journal"
FAUX="$P" PATH="$P/bin:$PATH" bash "$SOURCE/scripts/preparer-api.sh" --revenir >"$TMP/prep" 2>&1; [[ $? == 0 && "$(image wisal-backend:dokploy)" == ancienne ]] && grep -q -- ' up -d --no-build --no-deps api worker' "$P/journal" && grep -q 'versions.sh retour' "$TMP/prep"
verifier $? "revenir : image gardée remise en service sans construction"

echo "$((total - echecs))/$total contrôles réussis"
[[ $echecs == 0 ]] || { echo "$echecs échec(s)"; exit 1; }
echo VERSIONS_TEST_OK
