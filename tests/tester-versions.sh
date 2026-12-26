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
  printf 'OPEN\thttps://github.com/bicher20/wisal-Deploy/pull/1\t%s\n' "$tete" >>"$E/pr_ouvertes"
  [[ -f "$E/pr_reponse_perdue" ]] && exit 1
  echo "https://github.com/bicher20/wisal-Deploy/pull/1"; exit 0
fi
if [[ "$1 $2" == "pr list" ]]; then
  [[ -f "$E/refus_liste" ]] && exit 1
  while [[ $# -gt 0 ]]; do [[ "$1" == --head ]] && tete="$2"; shift; done
  [[ ! -f "$E/pr_ouvertes" ]] || awk -F '\t' -v b="$tete" '$3 == b { print $1 "\t" $2 }' "$E/pr_ouvertes"; exit 0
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
# Réseau coupé après N appels ($E/coupure) : ni réponse, ni code HTTP, comme le vrai gh
if [[ -f "$E/coupure" ]]; then
  reste="$(cat "$E/coupure")"; [[ $reste -gt 0 ]] || { echo "error connecting to api.github.com" >&2; exit 1; }
  echo $((reste - 1)) >"$E/coupure"
fi
echo "$methode $chemin ${champs[*]}" >>"$E/journal"
# Réponse perdue : la N-ième écriture ($E/reponse_perdue) est faite, puis le réseau tombe avant que la réponse arrive
if [[ $methode != GET && -f "$E/reponse_perdue" ]]; then
  reste="$(cat "$E/reponse_perdue")"; echo $((reste - 1)) >"$E/reponse_perdue"
  if [[ $reste == 1 ]]; then trap 'echo "unexpected EOF" >&2; exit 1' EXIT; fi
fi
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
  [[ -f "$E/checks_absents" ]] && introuvable "No commit found for SHA"
  [[ -f "$E/checks_panne" ]] && { echo '{"message":"Server Error"}'; echo "gh: Server Error (HTTP 502)" >&2; exit 1; }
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
cp "$D/versions.env" "$TMP/avant"; commit backend main "$A2"; commit admin main "$X"
V proposer front=v1.2.0 >"$TMP/p3" 2>&1; code=$?
[[ $code == 0 ]] && grep -qx "WISAL_FRONT_VERSION=$B2" "$D/versions.env" && grep -qx "WISAL_BACKEND_VERSION=$A1" "$D/versions.env" && grep -qx "WISAL_ADMIN_VERSION=$C1" "$D/versions.env" && [[ $(grep -c 'laissé tel quel' "$TMP/p3") == 2 ]]
verifier $? "proposer front=… : l'API et l'admin gardent leur version, même si leur main a avancé (E4)"
commit backend main "$A1"; commit admin main "$C1"; cp "$TMP/avant" "$D/versions.env"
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
sans_ci front "$B1"; ci front "$B1"; touch "$E/checks_panne"; refus_publier 'GitHub ne répond pas' "publier : GitHub ne répond pas → refus"; rm -f "$E/checks_panne"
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
[[ $(nb_ecritures) == "$n" ]] && ! grep -q 'rien à redéployer' "$TMP/pub5" && grep -q 'ne voit pas ce qui tourne sur le serveur' "$TMP/pub5"; verifier $? "publier deux fois : aucune écriture, et l'outil dit qu'il ne sait pas ce qui tourne (J1)"

echo "Nouvelle version puis retour arrière"
git clone -q -b main "$TMP/origine.git" "$TMP/retard" 2>/dev/null; git -C "$TMP/retard" config user.email test@exemple.ma; git -C "$TMP/retard" config user.name Test
commit backend main "$A2"; sur_main backend "$A2"; ci backend "$A2"
V proposer >/dev/null 2>&1; livrer
V publier >"$TMP/pub6" 2>&1; code=$?
[[ $code == 0 && $(branche backend production) == "$A2" && $(branche front production) == "$B1" ]] && grep -q 'Compose « wisal » → Deploy' "$TMP/pub6" && ! grep -q 'wisal-front » → Deploy' "$TMP/pub6"
verifier $? "publier : seule l'API avance, seul le Compose est à redéployer"
V etat >/dev/null 2>&1; echo "$X" >"$E/refs/wisal-admin_production"
V etat >"$TMP/etat2" 2>&1; code=$?
[[ $code == 1 ]] && grep -q "wisal-admin : fichier ${C1:0:12}, branche ${X:0:12}" "$TMP/etat2"; verifier $? "etat : écart fichier / branche signalé"
echo "$C1" >"$E/refs/wisal-admin_production"
prs() { grep -c '^PR ' "$E/journal"; }
n=$(prs); (cd "$TMP/retard" && bash scripts/versions.sh pr) >"$TMP/ret0" 2>&1; code=$?
[[ $code == 1 && $(prs) == "$n" ]] && grep -q 'git pull' "$TMP/ret0"; verifier $? "pr depuis un dossier en retard, fichier non modifié : refus, aucun retour arrière involontaire (E3)"
cp "$TMP/retard/versions.env" "$TMP/avant"; (cd "$TMP/retard" && bash scripts/versions.sh proposer front=v1.2.0) >"$TMP/ret0" 2>&1; code=$?
[[ $code == 1 ]] && cmp -s "$TMP/avant" "$TMP/retard/versions.env" && grep -q 'git pull' "$TMP/ret0"; verifier $? "proposer depuis un dossier en retard : refus, sinon la PR ramènerait les autres versions en arrière"
sed "s/^WISAL_FRONT_VERSION=.*/WISAL_FRONT_VERSION=$B2/" "$TMP/avant" >"$TMP/retard/versions.env"; (cd "$TMP/retard" && bash scripts/versions.sh pr) >"$TMP/ret0" 2>&1; code=$?
[[ $code == 1 && $(prs) == "$n" ]] && grep -q 'git checkout -- versions.env' "$TMP/ret0"; verifier $? "pr depuis un dossier en retard, fichier modifié : refus avec la marche à suivre"
# En-tête seul modifié depuis la dernière mise en ligne : ce n'est pas un état de versions à reprendre
sed -i.bak '1s/$/ (en-tête corrigé)/' "$D/versions.env"; rm -f "$D/versions.env.bak"; livrer
V retour >"$TMP/ret" 2>&1; code=$?
grep -q 'en-tête corrigé' "$D/versions.env"; verifier $? "retour : l'en-tête corrigé est conservé, seules les versions reculent (E5)"
[[ $code == 0 ]] && grep -qx "WISAL_BACKEND_VERSION=$A1" "$D/versions.env" && grep -q VERSIONS_RETOUR_OK "$TMP/ret" && grep -q 'versions.sh pr' "$TMP/ret"
verifier $? "retour : versions.env remis à l'état précédent, PR demandée (aucun envoi direct)"
V publier >/dev/null 2>&1; [[ $? == 1 && $(branche backend production) == "$A2" ]]; verifier $? "retour : publication refusée tant que la PR n'est pas fusionnée"
livrer && grep -q '^Retour arrière des versions production (état de' "$E/pr_texte"; verifier $? "retour : PR nommée « Retour arrière… », fusionnée"
V publier >"$TMP/pub7" 2>&1; code=$?
[[ $code == 0 && $(branche backend production) == "$A1" ]] && grep -q "^PATCH repos/bicher20/wisal-backend/git/refs/heads/production sha=$A1 force=true" "$E/journal"
verifier $? "retour : branche reculée (déplacement forcé) puis Deploy"
cp "$D/versions.env" "$TMP/avant"; V retour >"$TMP/ret2" 2>&1; code=$?
[[ $code == 1 ]] && cmp -s "$TMP/avant" "$D/versions.env" && grep -q "déjà d'un retour arrière" "$TMP/ret2" && grep -q "backend ${A2:0:12}" "$TMP/ret2" && grep -q "backend $(sha 0 | cut -c1-12)" "$TMP/ret2"
verifier $? "deux retours de suite : la version retirée n'est pas remise, les états possibles sont listés (E5)"
git clone -q --depth 1 -b main "file://$TMP/origine.git" "$TMP/partiel" 2>/dev/null; (cd "$TMP/partiel" && bash scripts/versions.sh retour) >"$TMP/ret3" 2>&1; code=$?
[[ $code == 1 ]] && grep -q 'git fetch --unshallow' "$TMP/ret3"; verifier $? "retour dans un clone partiel : refus avec la commande qui complète l'historique (N5)"
premier=$(git -C "$D" rev-list --max-parents=0 HEAD)  # pas « log --reverse » : ordre incertain entre commits de la même seconde
V retour "$premier" >/dev/null 2>&1 && grep -qx "WISAL_BACKEND_VERSION=$(sha 0)" "$D/versions.env"; verifier $? "retour COMMIT : état d'un commit précis de wisal-deploy"
touch "$E/refus_pr"; V pr >"$TMP/pr2" 2>&1; code=$?; rm -f "$E/refus_pr"
[[ $code == 1 ]] && grep -q 'compare/main...versions/production-' "$TMP/pr2"; verifier $? "pr : ouverture refusée par GitHub → adresse pour l'ouvrir à la main"
O update-ref -d "refs/heads/$(O for-each-ref --format='%(refname:short)' 'refs/heads/versions/production-*')"; git -C "$D" checkout -q -- versions.env

echo "Recette et cas d'erreur"
commit backend feat-x "$X"; ci backend "$X"
V proposer --recette backend=feat-x front=main admin=main >/dev/null 2>&1 && grep -qx "WISAL_BACKEND_VERSION=$X" "$D/versions-recette.env"
verifier $? "proposer --recette : versions-recette.env seulement"
livrer --recette; verifier $? "pr --recette : PR de versions-recette.env fusionnée"
V publier --recette >"$TMP/rec" 2>&1; code=$?
[[ $code == 0 && $(branche backend recette) == "$X" && $(branche backend production) == "$A1" ]] && grep -q 'Compose « wisal-recette »' "$TMP/rec" && grep -q 'wisal-front-test' "$TMP/rec" && [[ "$(grep -oE 'wisal-(recette|admin-test|front-test) » → Deploy' "$TMP/rec" | cut -d' ' -f1 | tr '\n' ' ')" == "wisal-recette wisal-admin-test wisal-front-test " ]]
verifier $? "publier --recette : branche « recette », commit hors main permis, production intacte ; Deploy dans l'ordre API, admin, site"
# La recette de référence est celle qui est publiée, pas un essai de fichier resté sur ce poste ni une PR non publiée
cp "$D/versions.env" "$TMP/avant"; cp "$D/versions-recette.env" "$TMP/recette"
V proposer --recette front=v1.2.0 >/dev/null 2>&1; V proposer --depuis-recette >"$TMP/dr" 2>&1
grep -qx "WISAL_FRONT_VERSION=$B1" "$D/versions.env" && grep -qx "WISAL_BACKEND_VERSION=$X" "$D/versions.env"; verifier $? "proposer --depuis-recette : un fichier de recette modifié sur ce poste, jamais publié, est ignoré (G1)"
cp "$TMP/recette" "$D/versions-recette.env"; cp "$TMP/avant" "$D/versions.env"
echo "$B2" >"$E/refs/wisal-front_recette"; V proposer --depuis-recette >"$TMP/dr" 2>&1; code=$?
[[ $code == 1 ]] && cmp -s "$TMP/avant" "$D/versions.env" && grep -q 'publier --recette' "$TMP/dr"; verifier $? "proposer --depuis-recette : recette de main pas encore publiée → refus, fichier intact"
echo "$B1" >"$E/refs/wisal-front_recette"
V proposer >"$TMP/dr" 2>&1; grep -q 'pas essayées en recette' "$TMP/dr" && grep -q -- '--depuis-recette' "$TMP/dr"; verifier $? "proposer pour la production sans --depuis-recette : averti que ces versions n'ont pas été essayées"
cp "$TMP/avant" "$D/versions.env"
V proposer --depuis-recette >"$TMP/dr" 2>&1 && grep -qx "WISAL_BACKEND_VERSION=$X" "$D/versions.env" && ! grep -q 'pas essayées' "$TMP/dr"; verifier $? "proposer --depuis-recette : la production reprend exactement la recette"
livrer
V publier >"$TMP/pub8" 2>&1; code=$?
[[ $code == 1 ]] && grep -q "wisal-backend : ${X:0:12} n'est pas un commit de main" "$TMP/pub8"; verifier $? "promotion d'un commit non fusionné refusée en production"
V publier --sans-controle-ci >/dev/null 2>&1; [[ $? == 1 ]]; verifier $? "--sans-controle-ci ne lève pas la règle « commit de main »"
sed -i.bak 's/^WISAL_FRONT_VERSION=.*/WISAL_FRONT_VERSION=main/' "$D/versions.env"; rm -f "$D/versions.env.bak"
V publier >"$TMP/pub9" 2>&1; [[ $? == 1 ]] && grep -q 'commit complet' "$TMP/pub9"; verifier $? "SHA invalide (nom de branche) refusé"
V inconnu >/dev/null 2>&1; [[ $? == 2 ]]; verifier $? "action inconnue : code 2"
bash -n "$SOURCE/scripts/versions.sh"; verifier $? "syntaxe bash"
grep -qE 'declare -A|mapfile|readarray|\$\{[a-z_]+,,\}' "$SOURCE/scripts/versions.sh"; [[ $? == 1 ]]; verifier $? "compatible bash 3.2 (macOS) : ni tableau associatif ni mapfile"

echo "GitHub injoignable, au début ou en route"
for a in backend:$A1:$A2 front:$B1:$B2 admin:$C1:$X; do IFS=: read -r a v n <<<"$a"
  sed -i.bak "s/^\(WISAL_$(tr '[:lower:]' '[:upper:]' <<<"$a")_VERSION\)=.*/\1=$v/" "$D/versions.env"; rm -f "$D/versions.env.bak"
  commit "$a" main "$n"; sur_main "$a" "$n"; ci "$a" "$n"
done
livrer; cp "$D/versions.env" "$TMP/avant"
coupe() { echo "$1" >"$E/coupure"; shift; V "$@" >"$TMP/coupe" 2>&1; code=$?; rm -f "$E/coupure"; }  # $1 : appels réussis avant la coupure
injoignable() { [[ $code == 1 ]] && grep -q 'GitHub ne répond pas' "$TMP/coupe"; }
coupe 2 proposer; injoignable && cmp -s "$TMP/avant" "$D/versions.env"; verifier $? "proposer, coupure à la troisième application : versions.env intact, jamais un mélange (H1)"
cp "$TMP/avant" "$D/versions.env"
coupe 0 proposer front=main; injoignable && ! grep -q introuvable "$TMP/coupe"; verifier $? "proposer sans GitHub : message propre, pas « introuvable » (H2)"
for a in backend front admin; do lu="$(sed -n "s/^WISAL_$(tr '[:lower:]' '[:upper:]' <<<"$a")_VERSION=//p" "$D/versions-recette.env")"; echo "$lu" >"$E/refs/wisal-${a}_recette"; done
for n in 0 2 4; do
  coupe $n proposer --depuis-recette; injoignable && ! grep -q 'publier --recette' "$TMP/coupe" && cmp -s "$TMP/avant" "$D/versions.env"
  verifier $? "proposer --depuis-recette, coupure après $n appels : message propre, versions.env intact (H2)"; cp "$TMP/avant" "$D/versions.env"
done
coupe 0 etat; injoignable && ! grep -q absente "$TMP/coupe"; verifier $? "etat sans GitHub : aucune branche dite absente"
V proposer >/dev/null 2>&1; livrer
for a in backend:$A1 front:$B1 admin:$C1; do echo "${a#*:}" >"$E/refs/wisal-${a%%:*}_production"; done
n=$(nb_ecritures); coupe 0 publier; injoignable && [[ $(nb_ecritures) == "$n" ]] && ! grep -q "n'est pas un commit de main" "$TMP/coupe"; verifier $? "publier sans GitHub : message propre, rien d'écrit"
# 3 contrôles par application, puis la lecture des 3 branches : coupure pendant celle-ci
coupe 10 publier; injoignable && [[ $(nb_ecritures) == "$n" ]]; verifier $? "publier, coupure à la lecture des branches : aucune branche touchée, aucune prise pour absente"
coupe 13 publier; [[ $code == 1 && $(branche backend production) == "$A2" && $(branche front production) == "$B1" ]] && grep -q 'Déjà placée(s) : wisal-backend' "$TMP/coupe" && grep -q 'Pas encore : wisal-front wisal-admin' "$TMP/coupe" && grep -q 'Ne cliquer sur aucun Deploy' "$TMP/coupe"
verifier $? "publier, coupure entre deux branches : dit lesquelles sont placées, et de ne rien déployer"
V publier >"$TMP/coupe" 2>&1 && [[ $(branche backend production) == "$A2" && $(branche front production) == "$B2" && $(branche admin production) == "$X" ]] && grep -q 'déjà à jour avant cette commande : wisal-backend. À déployer aussi' "$TMP/coupe"; verifier $? "publier relancé : termine, et rappelle de déployer l'API placée avant la coupure"
# Écriture interrompue : « awk » échoue au 2e appel, puis dès le 1er
mkdir -p "$TMP/awk"
# shellcheck disable=SC2016  # script écrit tel quel
printf '#!/bin/sh\nn=$(cat "%s/n"); echo $((n + 1)) >"%s/n"; [ "$n" -lt "$(cat "%s/max")" ] || exit 2\nexec %s "$@"\n' "$TMP/awk" "$TMP/awk" "$TMP/awk" "$(command -v awk)" >"$TMP/awk/awk"; chmod +x "$TMP/awk/awk"
melange() { echo 1 >"$TMP/awk/n"; echo "$1" >"$TMP/awk/max"; cp "$D/versions.env" "$TMP/avant"; (cd "$D" && PATH="$TMP/awk:$PATH" bash scripts/versions.sh retour) >"$TMP/coupe" 2>&1; code=$?; }
melange 2; [[ $code == 0 ]] && grep -q "BACKEND_VERSION=$A1" "$D/versions.env" && grep -q "FRONT_VERSION=$B1" "$D/versions.env" && grep -q "ADMIN_VERSION=$C1" "$D/versions.env"; verifier $? "retour : les trois versions sont écrites d'un seul coup"
git -C "$D" checkout -q -- versions.env
melange 1; [[ $code == 1 ]] && cmp -s "$TMP/avant" "$D/versions.env" && ! grep -q VERSIONS_RETOUR_OK "$TMP/coupe" && ! compgen -G "$D/versions.env.*" >/dev/null; verifier $? "retour : écriture impossible → échec, fichier intact, aucun reste"
git -C "$D" checkout -q -- versions.env

echo "Après une panne, la relance dit vrai"
propre() { local b; O for-each-ref --format='%(refname)' refs/heads/versions/ | while read -r b; do O update-ref -d "$b"; done; git -C "$D" checkout -q -- versions.env versions-recette.env; }
envoyees() { O for-each-ref --format='%(refname:short)' 'refs/heads/versions/production-*'; }
relance() { V "$@" >"$TMP/relance" 2>&1; code=$?; }
nb_pr() { grep -c '^PR ' "$E/journal"; }
propre
# J1 : la troisième écriture est faite, sa réponse se perd
for a in backend:$A1 front:$B1 admin:$C1; do echo "${a#*:}" >"$E/refs/wisal-${a%%:*}_production"; done
echo 3 >"$E/reponse_perdue"; V publier >"$TMP/coupe" 2>&1; code=$?; rm -f "$E/reponse_perdue"
[[ $code == 1 && $(branche admin production) == "$X" ]] && grep -q 'Pas encore : wisal-admin' "$TMP/coupe"; verifier $? "publier, réponse perdue à la dernière écriture : publication dite incomplète"
relance publier; [[ $code == 0 ]] && ! grep -q 'rien à redéployer' "$TMP/relance" && grep -q 'ne voit pas ce qui tourne' "$TMP/relance" && grep -q 'wisal-doctor.sh --seulement services$' "$TMP/relance"
verifier $? "publier relancé, tout est déjà placé : demande de vérifier ce qui tourne sur le serveur (J1)"
[[ "$(grep -oE 'wisal(-admin|-front)? » → Deploy' "$TMP/relance" | cut -d' ' -f1 | tr '\n' ' ')" == "wisal wisal-admin wisal-front " ]]; verifier $? "publier relancé : les trois Deploy restent listés, dans l'ordre (J1)"
for a in backend front admin; do lu="$(sed -n "s/^WISAL_$(tr '[:lower:]' '[:upper:]' <<<"$a")_VERSION=//p" "$D/versions-recette.env")"; echo "$lu" >"$E/refs/wisal-${a}_recette"; ci "$a" "$lu"; done
echo "$X" >"$E/refs/wisal-front_recette"; relance publier --recette
[[ $code == 0 ]] && grep -q 'déjà à jour avant cette commande.*seulement services --recette.*à versions-recette.env' "$TMP/relance"; verifier $? "publier --recette, reprise partielle : le rappel vise la recette, pas la production (K2)"
V etat --recette >"$TMP/relance" 2>&1; grep -q 'seulement services --recette' "$TMP/relance"; verifier $? "etat --recette : renvoie au contrôle de la recette (K2)"
relance publier --recette; [[ $code == 0 ]] && grep -q 'seulement services --recette' "$TMP/relance" && grep -q 'wisal-recette » → Deploy' "$TMP/relance"; verifier $? "publier --recette relancé : vérification et Deploy de la recette (J1)"
# J3 : coupure pendant la lecture de la CI (appel 2 : contrôles, appel 3 : statuts ; etat : appel 2)
n=$(nb_ecritures)
for i in 1 2; do coupe $i publier; injoignable && [[ $(nb_ecritures) == "$n" ]] && ! grep -qE 'sans-controle-ci|CI non verte' "$TMP/coupe"; verifier $? "publier, coupure à la lecture de la CI (appel $((i + 1))) : « GitHub ne répond pas », sans conseiller --sans-controle-ci (J3)"; done
coupe 1 etat; injoignable && ! grep -q 'non publiable' "$TMP/coupe"; verifier $? "etat, coupure à la lecture de la CI : pas de version dite non publiable (J3)"
touch "$E/checks_absents"; relance publier; rm -f "$E/checks_absents"
[[ $code == 1 ]] && grep -q 'introuvable dans ce dépôt' "$TMP/relance" && ! grep -q 'sans-controle-ci' "$TMP/relance"; verifier $? "publier, commit absent du dépôt : dit introuvable, sans conseiller --sans-controle-ci"
# J2 : branche envoyée, PR non ouverte ($1 : panne simulée). Une seconde d'attente : deux pannes de même contenu dans la même
# seconde donneraient le même commit, donc le même nom de branche, et la seconde hériterait de la PR de la première
panne_pr() { propre; sleep 1; V proposer front="$B1" >/dev/null 2>&1; cp "$D/versions.env" "$TMP/voulu"; touch "$E/$1"; V pr >"$TMP/pr2" 2>&1; code=$?; rm -f "${E:?}/${1:?}"; b="$(envoyees)"; n=$(nb_pr); }
commit front "$B1" "$B1"
panne_pr refus_pr; [[ $code == 1 && -n "$b" ]] && cmp -s "$D/versions.env" "$TMP/voulu"; verifier $? "pr non ouverte : versions.env garde les versions voulues (J2)"
relance pr; [[ $code == 0 && $(nb_pr) == $((n + 1)) && "$(envoyees)" == "$b" && "$(cat "$E/pr_branche")" == "$b" ]] && grep -q VERSIONS_PR_OUVERTE "$TMP/relance" && grep -q "^Versions production : front" "$E/pr_texte" && grep -q 'wisal-front/compare/' "$E/pr_texte" && git -C "$D" diff --quiet HEAD
verifier $? "pr relancée : la branche déjà envoyée est reprise, sa PR ouverte (J2)"
fusionner && grep -q "FRONT_VERSION=$B1" "$D/versions.env"; verifier $? "pr reprise : fusion puis git pull sans conflit"
V proposer >/dev/null 2>&1; livrer
panne_pr refus_pr; git -C "$D" checkout -q -- versions.env
touch "$E/refus_pr"; relance pr; rm -f "$E/refus_pr"; [[ $code == 1 ]] && ! grep -q 'aucune PR' "$TMP/relance"; verifier $? "pr relancée, fichier déjà remis, GitHub refuse encore : échec, jamais « aucune PR à ouvrir » (J2)"
touch "$E/refus_liste"; relance pr; rm -f "$E/refus_liste"; [[ $code == 1 ]] && grep -q 'GitHub ne répond pas' "$TMP/relance" && ! grep -q 'aucune PR' "$TMP/relance"; verifier $? "pr relancée sans pouvoir chercher la PR : échec clair (J2)"
rien_ouvert() { [[ $code == 1 && $(nb_pr) == "$n" ]] && grep -q "^  - $b, envoyée le " "$TMP/relance" && grep -q "front ${B1:0:12}" "$TMP/relance" && ! grep -q VERSIONS_PR_OUVERTE "$TMP/relance"; }
relance pr; rien_ouvert; verifier $? "pr sans changement : la branche sans PR est montrée (nom, date, versions), rien n'est ouvert (K1)"
(eval "$(sed -n 's/^ *l.ouvrir : //p' "$TMP/relance")") >/dev/null 2>&1; [[ $(nb_pr) == $((n + 1)) && "$(cat "$E/pr_branche")" == "$b" ]] && grep -q "^Versions production : backend ${A2:0:12} front ${B1:0:12} admin ${X:0:12}$" "$E/pr_texte"; verifier $? "la commande affichée ouvre la PR de cette branche (K1)"
sed -i.bak "s/^OPEN/CLOSED/" "$E/pr_ouvertes"; relance pr; [[ $code == 0 ]] && grep -q 'aucune PR à ouvrir' "$TMP/relance"; verifier $? "pr : une branche dont la PR a été fermée n'est pas rouverte"
panne_pr pr_reponse_perdue; relance pr; [[ $code == 0 && $(nb_pr) == "$n" && "$(envoyees)" == "$b" ]] && grep -q 'PR déjà ouverte' "$TMP/relance"; verifier $? "pr ouverte mais réponse perdue : la relance la retrouve, pas de doublon (J2)"
# K1 : une vieille branche sans PR ne repart jamais toute seule
panne_pr refus_pr; vieille="$b"; git -C "$D" checkout -q -- versions.env
V proposer admin="$C1" >/dev/null 2>&1; V pr >"$TMP/relance" 2>&1; [[ "$(cat "$E/pr_branche")" != "$vieille" ]]; verifier $? "pr avec d'autres versions : la vieille branche n'est pas reprise (K1)"
sed -i.bak "s/^OPEN/CLOSED/" "$E/pr_ouvertes"; n=$(nb_pr); relance pr; rien_ouvert && [[ $(grep -c 'envoyée le' "$TMP/relance") == 1 ]]; verifier $? "pr sans changement, après une PR plus récente fermée : la vieille branche est montrée, pas ouverte (K1)"
V proposer admin="$C1" >/dev/null 2>&1; livrer; n=$(nb_pr); relance pr; rien_ouvert && grep -q "ne pas l'ouvrir" "$TMP/relance" && ! grep -q 'gh pr create' "$TMP/relance"; verifier $? "pr sans changement, main a avancé : vieille branche signalée comme périmée, sans commande (K1)"
V retour >/dev/null 2>&1; livrer; n=$(nb_pr); relance pr; rien_ouvert; verifier $? "pr sans changement, après un retour arrière de main : la vieille branche n'est pas ouverte (K1)"
# Même versions.env demandé, mais la branche change aussi un autre fichier : pas de reprise
objet="$(echo ajout | O hash-object -w --stdin)"; GIT_INDEX_FILE="$TMP/index" O read-tree "$vieille"; GIT_INDEX_FILE="$TMP/index" O update-index --add --cacheinfo "100644,$objet,autre.txt"
O update-ref "refs/heads/$vieille" "$(O commit-tree "$(GIT_INDEX_FILE="$TMP/index" O write-tree)" -p "$vieille^" -m ajout)"
V proposer front="$B1" >/dev/null 2>&1; relance pr; [[ $code == 0 && $(nb_pr) == $((n + 1)) && "$(cat "$E/pr_branche")" != "$vieille" ]]; verifier $? "pr : une branche qui change aussi un autre fichier n'est pas reprise (K1)"
propre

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
    e="$(cat "$F/tourne" 2>/dev/null || echo ancienne)"
    case "$3 $4" in
      *Config.Image*c1) echo wisal-backend:dokploy-test ;; *Config.Image*c2) echo wisal-backend:dokploy ;;
      *project.config_files*) echo "$F/compose.yml" ;; *compose.project*c2) echo wisal-prod-x ;; *compose.project*) echo wisal-recette-x ;;
      *State*) cat "$F/sante" 2>/dev/null || echo healthy ;; *.Image*) echo "$e" ;;
    esac ;;
  "image inspect") if [[ "$3" == -f ]]; then id_de "$5"; else [[ -n "$(id_de "$3")" ]]; fi ;;
  "tag "*) i="$(id_de "$2")"; echo "$3 ${i:-$2}" >>"$F/images" ;;
  "run --rm")
    [[ -f "$F/panne" && "$*" =~ $(cat "$F/panne") ]] && { echo "docker: Error response from daemon" >&2; exit 125; }
    i="$(id_de "$7")"; cd "$F/m_${i:-$7}" && shift 5 && case "$1" in ls) ls ;; sh) if [[ "$*" == *controle-durcissement* ]]; then if [[ -f "$F/presence" ]]; then cat "$F/presence"; elif [[ -f "$F/controle" ]]; then echo oui; else echo non; fi; else sha256sum -- *.sql; fi ;; *) cat "${3#drizzle/}" ;; esac ;;
  "compose -p")
    case " $* " in
      *" build api "*) [[ -f "$F/construction_ko" ]] && exit 1; echo "wisal-backend:dokploy $(cat "$F/construite")" >>"$F/images" ;;
      *" node dist/scripts/controle-durcissement.js "*) cat "$F/controle"; [[ -f "$F/controle_code0" ]] || grep -q '"total": 0,' "$F/controle" ;;
      *" run --rm --no-deps -T api node dist/src/db/migrate.js "*) [[ ! -f "$F/apres" ]] || cat "$F/apres" >"$F/sante"; [[ ! -f "$F/migration_ko" ]] ;;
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
touch "$P/migration_ko"; prep nouvelle; [[ $? == 1 && "$(image wisal-backend:dokploy)" == ancienne ]] && grep -q "Rien n'a changé pour l'API en service" "$TMP/prep" && ! grep -q ' up ' "$P/journal"
verifier $? "préparer : migration en échec → ancienne image remise, ancienne API jamais arrêtée"; rm -f "$P/migration_ko"
touch "$P/construction_ko"; prep nouvelle; [[ $? == 1 && "$(image wisal-backend:dokploy)" == ancienne ]] && ! grep -q migrate.js "$P/journal"
verifier $? "préparer : construction en échec → aucune migration"; rm -f "$P/construction_ko"
prep risquee; [[ $? == 1 && "$(image wisal-backend:dokploy)" == ancienne ]] && grep -qi 'DROP COLUMN' "$TMP/prep" && ! grep -q migrate.js "$P/journal"
verifier $? "préparer : migration qui retire une colonne refusée tant qu'elle n'est pas déclarée vérifiée"
prep risquee --migrations-verifiees && grep -q migrate.js "$P/journal"; verifier $? "préparer --migrations-verifiees : acceptée"
# Lecture impossible d'une image : jamais prise pour « aucune migration nouvelle » ni pour « aucun risque »
arrete() { # $1 texte attendu, $2 intitulé (après prep)
  local code=$?; [[ $code == 1 && "$(image wisal-backend:dokploy)" == ancienne ]] && grep -qF "$1" "$TMP/prep" && ! grep -q migrate.js "$P/journal"; verifier $? "$2"
}
echo '(ls|sh) wisal-backend:dokploy ' >"$P/panne"; prep risquee; arrete "illisible" "préparer : liste des migrations de la nouvelle image illisible → arrêt"
echo '(ls|sh) (ancienne|wisal-backend:precedente) ' >"$P/panne"; prep nouvelle; arrete "illisible" "préparer : liste des migrations de l'image en service illisible → arrêt"
echo 'drizzle/0002_b.sql$' >"$P/panne"; prep risquee; arrete "0002_b.sql illisible" "préparer : fichier d'une migration illisible → arrêt"
prep risquee --migrations-verifiees; arrete "0002_b.sql illisible" "préparer --migrations-verifiees : fichier illisible → arrêt aussi"; rm -f "$P/panne"
mkdir -p "$P/m_vide"; prep vide; arrete "illisible" "préparer : nouvelle image sans aucune migration → arrêt"
essai_sql() { # $1 SQL, $2 intitulé : la migration doit être refusée
  mkdir -p "$P/m_sql"; cp "$P/m_ancienne/0001_a.sql" "$P/m_sql/"; printf -- "$1" >"$P/m_sql/0002_b.sql"; prep sql; arrete "0002_b.sql contient" "préparer : $2 → refus"
}
accepte_sql() { # $1 SQL, $2 intitulé : la migration est sans effet sur l'ancienne API
  mkdir -p "$P/m_sql"; cp "$P/m_ancienne/0001_a.sql" "$P/m_sql/"; printf -- "$1" >"$P/m_sql/0002_b.sql"; prep sql && grep -q migrate.js "$P/journal"; verifier $? "préparer : $2 → accepté"
}
cas_sql() {
essai_sql 'ALTER TABLE "users" DROP\nCOLUMN "nom";\n' "DROP et COLUMN sur deux lignes"
essai_sql 'ALTER TABLE "users" DROP\r\n\t COLUMN "nom";\n' "DROP et COLUMN séparés par une fin de ligne Windows et une tabulation"
essai_sql 'ALTER TABLE "users" DROP -- ancien nom\n  COLUMN "nom";\n' "DROP et COLUMN séparés par un commentaire"
essai_sql 'ALTER TABLE "users" ALTER COLUMN "age"\n TYPE text;\n' "changement de type sans SET DATA"
essai_sql 'ALTER TABLE "users" ADD COLUMN "a" text\n NOT NULL;\n' "colonne obligatoire sans valeur par défaut"
essai_sql 'ALTER TABLE users ALTER a DROP DEFAULT;' "valeur par défaut retirée"
essai_sql 'ALTER TABLE "users" ADD CONSTRAINT "u" UNIQUE("a");' "contrainte UNIQUE sur une table existante"
essai_sql 'ALTER TABLE "users" ADD CONSTRAINT "u" CHECK (a > 0);' "contrainte CHECK"
essai_sql 'CREATE UNIQUE INDEX "u" ON "users" ("a");' "index unique sur une table existante"
essai_sql 'DELETE FROM users;' "DELETE"
essai_sql 'UPDATE "users" SET "a" = 1;' "UPDATE"
essai_sql 'DROP FUNCTION f();' "DROP FUNCTION"
essai_sql 'ALTER TABLE users DROP b;' "DROP sans COLUMN ni guillemets"
essai_sql 'ALTER TABLE users RENAME b TO c;' "RENAME sans COLUMN"
essai_sql 'ALTER TABLE users ADD b int NOT NULL;' "ADD … NOT NULL sans COLUMN"
essai_sql 'ALTER TABLE users ADD COLUMN a int NOT NULL, ADD COLUMN b int DEFAULT 1;' "deux colonnes, le défaut de l'une ne couvre pas l'autre"
essai_sql 'ALTER TABLE users ADD COLUMN "default" text NOT NULL;' "colonne nommée « default »"
essai_sql "ALTER TABLE users ADD COLUMN a text NOT NULL CHECK (a <> ' default ');" "« default » dans un texte"
essai_sql 'CREATE TABLE a();\nDO $$ BEGIN DELETE FROM users; END $$;' "bloc DO"
essai_sql "CREATE TYPE t AS ENUM ('a; b" "texte non terminé"
essai_sql 'ALTER TABLE "users" ADD CONSTRAINT "f" FOREIGN KEY ("ancienne") REFERENCES "b"("id");' "clé étrangère sur une colonne existante"
accepte_sql 'CREATE TYPE "t" AS ENUM('"'a;b', 'drop table'"');--> statement-breakpoint\nCREATE TABLE "n" (\n"id" uuid PRIMARY KEY, "x" text NOT NULL, CONSTRAINT "c" CHECK (x > 0));\nALTER TABLE "n" ADD CONSTRAINT "f" FOREIGN KEY ("x") REFERENCES "public"."users"("id");\nCREATE UNIQUE INDEX "u" ON "n" USING btree ("x");' "table neuve avec ses contraintes et son index unique"
accepte_sql '-- DROP TABLE users;\n/* UPDATE users; */ ALTER TABLE "users" ADD COLUMN "a" uuid;\nALTER TABLE "users" ADD COLUMN "b" integer DEFAULT 0 NOT NULL, ADD COLUMN c numeric(10,2);\nALTER TABLE "users" ADD CONSTRAINT "f" FOREIGN KEY ("a") REFERENCES "b"("id");\nCREATE INDEX "i" ON "users" USING gin ("b");\nALTER TYPE "public"."t" ADD VALUE '"'x' BEFORE 'y'"';' "colonnes facultatives, index simple, valeur d'énumération, commentaires"
essai_sql 'ALTER TABLE users ADD COLUMN b text NOT NULL DEFAULT NULL::text;' "obligatoire, défaut NULL::text"
essai_sql 'ALTER TABLE users ADD COLUMN b text DEFAULT (NULL) NOT NULL;' "obligatoire, défaut (NULL)"
essai_sql 'ALTER TABLE users ADD COLUMN b text NOT NULL DEFAULT CAST(NULL AS text);' "obligatoire, défaut CAST(NULL AS text)"
essai_sql 'ALTER TABLE users ADD COLUMN b type_maison;' "type maison, qui peut interdire le vide"
essai_sql "ALTER TABLE users ADD COLUMN b text NOT NULL DEFAULT nullif('','');" "obligatoire, défaut nullif qui donne une valeur vide"
essai_sql 'ALTER TABLE users ADD COLUMN b text DEFAULT f() NOT NULL;' "obligatoire, défaut donné par une fonction"
essai_sql 'ALTER TABLE users ADD COLUMN b type_maison DEFAULT NULL;' "type maison avec DEFAULT NULL"
accepte_sql "ALTER TABLE users ADD COLUMN a boolean DEFAULT false NOT NULL, ADD COLUMN b jsonb NOT NULL DEFAULT '{}'::jsonb, ADD COLUMN c timestamp with time zone DEFAULT now() NOT NULL, ADD COLUMN d uuid DEFAULT gen_random_uuid() NOT NULL, ADD COLUMN f text[] DEFAULT '{}'::text[] NOT NULL, ADD COLUMN g integer NOT NULL DEFAULT -1, ADD COLUMN h text DEFAULT NULL;" "valeurs par défaut simples"
essai_sql 'ALTER TABLE users ADD COLUMN a uuid DEFAULT gen_random_uuid() REFERENCES users(id);' "clé étrangère avec un défaut tiré au hasard"
essai_sql 'ALTER TABLE users ADD COLUMN a uuid DEFAULT gen_random_uuid() NOT NULL REFERENCES users(id);' "… obligatoire"
essai_sql 'ALTER TABLE "users" ADD COLUMN "a" uuid DEFAULT gen_random_uuid();--> statement-breakpoint\nALTER TABLE "users" ADD CONSTRAINT "f" FOREIGN KEY ("a") REFERENCES "public"."users"("id") ON DELETE no action ON UPDATE no action;' "clé étrangère avec un défaut tiré au hasard, en deux instructions (forme de Drizzle)"
essai_sql "ALTER TABLE users ADD COLUMN a uuid DEFAULT '00000000-0000-0000-0000-000000000000' NOT NULL, ADD CONSTRAINT f FOREIGN KEY (a) REFERENCES users(id);" "… obligatoire, dans la même instruction"
accepte_sql 'ALTER TABLE "users" ADD COLUMN "a" uuid DEFAULT NULL;\nALTER TABLE "users" ADD CONSTRAINT "f" FOREIGN KEY ("a") REFERENCES "b"("id");' "clé étrangère facultative au défaut vide, en deux instructions"
essai_sql 'CREATE INDEX i ON t ((note::int));' "index sur une conversion"
essai_sql 'CREATE INDEX i ON t (f(note));' "index sur une fonction"
essai_sql 'CREATE INDEX i ON t (a) WHERE note::int > 0;' "index partiel avec une conversion"
essai_sql 'ALTER TABLE users ADD COLUMN a text COLLATE "C"CHECK (a <> 1);' "CHECK collé à un guillemet"
essai_sql 'ALTER TABLE users ADD COLUMN a int[]UNIQUE;' "UNIQUE collé à un crochet"
essai_sql 'ALTER TABLE users ADD COLUMN a int DEFAULT (nullif(1,1))NOT NULL;' "NOT NULL collé à une parenthèse"
essai_sql '-- note\rDROP TABLE users;' "DROP caché par un retour chariot seul après un commentaire"
essai_sql 'CREATE TABLE "public.users"(a int);\nALTER TABLE users ADD CONSTRAINT c CHECK (a > 0);' "table nommée « public.users », confondue avec users"
essai_sql 'CREATE TABLE "a b"(a int);\nCREATE UNIQUE INDEX i ON "a_b"(a);' "noms rapprochés à tort"
accepte_sql "ALTER TABLE users ADD COLUMN a uuid REFERENCES users(id) ON DELETE SET NULL;\nCREATE INDEX i ON users USING gin (\"b\" gin_trgm_ops);\nCREATE INDEX j ON v USING btree ((\"snapshot\"->>'slug'));\nCREATE INDEX k ON users (a DESC NULLS LAST, b) WHERE a IS NOT NULL AND b = 'x';\nCREATE TABLE neuve(note text);\nCREATE INDEX l ON neuve ((note::int));" "clé étrangère facultative, index simples, sur un champ JSON, et libre sur une table neuve"
essai_sql 'CREATE TABLE t (a) AS SELECT f();' "CREATE TABLE … AS"
# shellcheck disable=SC2016  # texte SQL
essai_sql 'CREATE INDEX i$b$ ON t(x); DROP TABLE users; CREATE INDEX j$b$ ON t(x);' "« $ » dans un nom, qui cacherait un DROP"
accepte_sql 'CREATE TYPE "e" AS ENUM('"'nul'"');\nALTER TABLE users ADD COLUMN a "public"."e";\nALTER TABLE users ADD COLUMN b varchar(20), ADD COLUMN c timestamp with time zone, ADD COLUMN d text[], ADD COLUMN f type_maison DEFAULT 1 NOT NULL;\nCREATE TABLE t (a text DEFAULT CAST(NULL AS text), b int GENERATED ALWAYS AS (1) STORED);' "types courants, énumération de la même migration, table avec « as » dans ses colonnes"
}
cas_sql
# Ubuntu, donc le serveur, a mawk pour awk habituel : mêmes cas avec lui
if command -v mawk >/dev/null 2>&1; then
  echo "Analyse SQL avec mawk"
  mkdir -p "$P/mawk"; ln -s "$(command -v mawk)" "$P/mawk/awk"; ANCIEN_PATH="$PATH"; PATH="$P/mawk:$PATH"
  cas_sql
  PATH="$ANCIEN_PATH"
else
  echo "      mawk absent : analyse jouée avec $(awk --version 2>/dev/null | head -n 1) seulement"
  [[ "${RUNNER_ENVIRONMENT:-}" != github-hosted ]]; verifier $? "mawk présent sur la machine GitHub"
fi
cp "$P/m_nouvelle/"* "$P/m_sql/"; echo 'create table a(b int);' >"$P/m_sql/0001_a.sql"; prep sql; arrete "0001_a.sql" "préparer : migration déjà appliquée dont le contenu a changé → refus"
printf '' >"$P/m_sql/0002_b.sql"; cp "$P/m_ancienne/0001_a.sql" "$P/m_sql/"; prep sql; arrete "0002_b.sql illisible" "préparer : fichier de migration vide → arrêt"
# N1 : B tourne et va bien, A est gardée ; relancer sans nouveauté, ou échouer, ne doit pas perdre A
prep1() { echo "$1" >"$P/construite"; echo nouvelle >"$P/tourne"; printf 'wisal-backend:precedente bonne\nwisal-backend:dokploy nouvelle\n' >"$P/images"; : >"$P/journal"; FAUX="$P" PATH="$P/bin:$PATH" bash "$SOURCE/scripts/preparer-api.sh" >"$TMP/prep" 2>&1; }
prep1 nouvelle && grep -q API_INCHANGEE "$TMP/prep" && [[ "$(image wisal-backend:precedente)" == bonne ]]; verifier $? "relancer sans nouveauté : l'image gardée n'est pas remplacée (N1)"
prep1 risquee; [[ $? == 1 && "$(image wisal-backend:precedente)" == bonne && "$(image wisal-backend:dokploy)" == nouvelle ]]; verifier $? "préparation refusée : l'image gardée n'est pas remplacée"
rm -f "$P/tourne"
prep ancienne && grep -q API_INCHANGEE "$TMP/prep" && ! grep -q migrate.js "$P/journal"; verifier $? "préparer : version déjà en service, rien à faire"
# T1 : l'API va bien au départ ; un ralentissement pendant la migration ne doit pas priver du retour
echo unhealthy >"$P/apres"; prep nouvelle; [[ $? == 0 && "$(image wisal-backend:precedente)" == ancienne ]] && grep -q "ne va plus bien" "$TMP/prep"
verifier $? "API saine au départ, malade après la migration : son image est gardée, et c'est dit (T1)"; rm -f "$P/apres" "$P/sante"
# Contrôle des lignes que de nouvelles contraintes refuseraient (migration 0061) : lancé avec la nouvelle image
echo '{ "total": 3, "regles": [] }' >"$P/controle"; prep risquee --migrations-verifiees; [[ $? == 1 && "$(image wisal-backend:dokploy)" == ancienne ]] && grep -q '"total": 3' "$TMP/prep" && grep -q 'corriger' "$TMP/prep" && ! grep -q migrate.js "$P/journal"
verifier $? "lignes que la base refuserait : arrêt avant la migration, même avec --migrations-verifiees"
echo '{ "total": 0, "regles": [] }' >"$P/controle"; prep risquee; [[ $? == 1 ]] && grep -q '"total": 0' "$TMP/prep" && grep -q -- '--migrations-verifiees' "$TMP/prep"; verifier $? "aucune ligne fautive : le total est affiché, l'arrêt demande l'option"
prep risquee --migrations-verifiees && grep -q migrate.js "$P/journal"; verifier $? "… et l'option laisse passer"
# Le code 0 ne suffit pas : la réponse doit dire « total 0 » (G6)
touch "$P/controle_code0"
echo '{ "total": 3, "regles": [] }' >"$P/controle"; prep nouvelle; arrete "corriger" "contrôle : total 3 avec un code 0 → arrêt"
: >"$P/controle"; prep nouvelle; arrete "réponse du contrôle" "contrôle : réponse vide avec un code 0 → arrêt"
echo 'Error: connect ECONNREFUSED' >"$P/controle"; prep nouvelle --migrations-verifiees; arrete "réponse du contrôle" "contrôle : réponse sans total → arrêt, même avec --migrations-verifiees"
printf '{\n  "total": 0,\n  "regles": [\n    { "nom": "a", "fautives": 0 }\n  ]\n}\n' >"$P/controle"; prep nouvelle && grep -q migrate.js "$P/journal"; verifier $? "contrôle : vraie forme de la réponse, total 0 → continue"
rm -f "$P/controle" "$P/controle_code0"
: >"$P/presence"; prep nouvelle; arrete "contenu de la nouvelle image" "contrôle : présence du script illisible → arrêt"; rm -f "$P/presence"
prep nouvelle && grep -q "contrôle des données absent de cette image" "$TMP/prep"; verifier $? "contrôle : image qui ne l'a pas → dit clairement, la préparation continue"
# E1 : B (en panne) tourne, A est gardée ; préparer le correctif C ne doit pas remplacer A par B
echo en_panne >"$P/tourne"; echo unhealthy >"$P/sante"; mkdir -p "$P/m_en_panne"; cp "$P/m_ancienne/"* "$P/m_en_panne/"
prep2() { echo "$1" >"$P/construite"; printf 'wisal-backend:precedente bonne\nwisal-backend:dokploy en_panne\n' >"$P/images"; : >"$P/journal"; FAUX="$P" PATH="$P/bin:$PATH" bash "$SOURCE/scripts/preparer-api.sh" "${@:2}" >"$TMP/prep" 2>&1; }
prep2 nouvelle; [[ $? == 0 && "$(image wisal-backend:precedente)" == bonne && "$(image wisal-backend:dokploy)" == nouvelle ]] && grep -q "n'est pas en bonne santé" "$TMP/prep"
verifier $? "préparer alors que l'API en service est en panne : la bonne image gardée est conservée (E1)"
touch "$P/construction_ko"; prep2 nouvelle; [[ $? == 1 && "$(image wisal-backend:precedente)" == bonne && "$(image wisal-backend:dokploy)" == en_panne ]]; verifier $? "… et un échec de construction ne change aucune des deux images"; rm -f "$P/construction_ko"
prep2 x --revenir; [[ $? == 0 && "$(image wisal-backend:dokploy)" == bonne ]]; verifier $? "… puis « --revenir » remet la bonne image"
echo bonne >"$P/tourne"; prep2 x --revenir; [[ $? == 1 ]] && grep -q 'déjà celle qui tourne' "$TMP/prep"; verifier $? "revenir quand l'image gardée est celle qui tourne : refus"
rm -f "$P/tourne" "$P/sante"
prep nouvelle --revenir; [[ $? == 1 ]] && grep -q 'aucune image gardée' "$TMP/prep"; verifier $? "revenir sans image gardée : refus"
printf 'wisal-backend:precedente ancienne\nwisal-backend:dokploy nouvelle\n' >"$P/images"; : >"$P/journal"
echo nouvelle >"$P/tourne"; FAUX="$P" PATH="$P/bin:$PATH" bash "$SOURCE/scripts/preparer-api.sh" --revenir >"$TMP/prep" 2>&1; [[ $? == 0 && "$(image wisal-backend:dokploy)" == ancienne ]] && grep -q -- ' up -d --no-build --no-deps api worker' "$P/journal" && grep -q 'versions.sh retour' "$TMP/prep"
verifier $? "revenir : image gardée remise en service sans construction"

echo "$((total - echecs))/$total contrôles réussis"
[[ $echecs == 0 ]] || { echo "$echecs échec(s)"; exit 1; }
echo VERSIONS_TEST_OK
