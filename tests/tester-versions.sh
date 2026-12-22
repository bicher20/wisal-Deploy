#!/usr/bin/env bash
# Tests de scripts/versions.sh, sans GitHub : un faux « gh » sert les commits, statuts de CI et branches depuis un
# dossier d'état, et un faux dépôt GitHub (dépôt git nu local) joue le rôle d'origin pour wisal-deploy.
# Parcours : proposer → refus tant que le fichier n'est pas commité/poussé → publier (création des branches) →
# état à jour → nouvelle version → retour arrière (branches reculées) ; refus d'un commit hors main, d'une CI rouge,
# d'un SHA invalide ; tout ou rien (aucune branche touchée quand un contrôle échoue) ; recette séparée.
# Usage : bash tests/tester-versions.sh   → VERSIONS_TEST_OK
# shellcheck disable=SC2319  # « [[ condition ]]; verifier $? » : code de la condition voulu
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
[[ "$1" == api ]] || exit 1; shift
while [[ $# -gt 0 ]]; do
  case "$1" in
    -X) methode="$2"; shift 2 ;;
    -f|-F) champs+=("$2"); shift 2 ;;
    --jq) shift 2 ;;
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
elif [[ "$chemin" =~ ^repos/[^/]+/([^/]+)/commits/([^/]+)/status$ ]]; then
  f="$E/status/${BASH_REMATCH[1]}_${BASH_REMATCH[2]}"; [[ -f "$f" ]] && cat "$f" || echo pending
elif [[ "$chemin" =~ ^repos/[^/]+/([^/]+)/commits/([^/]+)/check-runs$ ]]; then
  f="$E/checks/${BASH_REMATCH[1]}_${BASH_REMATCH[2]}"; [[ -f "$f" ]] && cat "$f" || echo ""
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
ci() { echo "$3" >"$E/status/wisal-$1_$2"; }                  # statut combiné du commit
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
V() { (cd "$D" && bash scripts/versions.sh "$@"); }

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
ci backend "$A1" success; ci front "$B1" success; ci admin "$C1" success
V publier >"$TMP/pub0" 2>&1; code=$?
[[ $code == 1 ]] && grep -q 'diffère de la version poussée' "$TMP/pub0" && [[ $(nb_ecritures) == 0 ]]; verifier $? "publier : refusé tant que versions.env n'est pas commité (aucune branche touchée)"
git -C "$D" commit -q -am "Versions production"
V publier >"$TMP/pub1" 2>&1; code=$?
[[ $code == 1 ]] && grep -q 'diffère de la version poussée' "$TMP/pub1" && [[ $(nb_ecritures) == 0 ]]; verifier $? "publier : refusé tant que le commit n'est pas poussé"
git -C "$D" push -q origin main
rm -f "$E/compare/wisal-admin_$C1"
V publier >"$TMP/pub2" 2>&1; code=$?
[[ $code == 1 ]] && grep -q "wisal-admin : ${C1:0:12} n'est pas un commit de main" "$TMP/pub2" && [[ $(nb_ecritures) == 0 ]]; verifier $? "publier : commit hors main refusé en production, tout ou rien"
sur_main admin "$C1"; ci front "$B1" failure
V publier >"$TMP/pub3" 2>&1; code=$?
[[ $code == 1 ]] && grep -q 'wisal-front : CI non verte' "$TMP/pub3" && [[ $(nb_ecritures) == 0 ]]; verifier $? "publier : CI rouge refusée, aucune branche touchée"
rm -f "$E/status/wisal-front_$B1"; echo "success skipped" >"$E/checks/wisal-front_$B1"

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
V etat >"$TMP/etat1" 2>&1 && grep -q VERSIONS_A_JOUR "$TMP/etat1"; verifier $? "etat : branches à jour"
n=$(nb_ecritures); V publier >"$TMP/pub5" 2>&1
[[ $(nb_ecritures) == "$n" ]] && grep -q 'rien à redéployer' "$TMP/pub5"; verifier $? "publier deux fois : aucune écriture, rien à redéployer"

echo "Nouvelle version puis retour arrière"
commit backend main "$A2"; sur_main backend "$A2"; ci backend "$A2" success
V proposer >/dev/null 2>&1; git -C "$D" commit -q -am "Versions production : API"; git -C "$D" push -q origin main
V publier >"$TMP/pub6" 2>&1; code=$?
[[ $code == 0 && $(branche backend production) == "$A2" && $(branche front production) == "$B1" ]] && grep -q 'Compose « wisal » → Deploy' "$TMP/pub6" && ! grep -q 'wisal-front » → Deploy' "$TMP/pub6"
verifier $? "publier : seule l'API avance, seul le Compose est à redéployer"
V etat >/dev/null 2>&1; echo "$X" >"$E/refs/wisal-admin_production"
V etat >"$TMP/etat2" 2>&1; code=$?
[[ $code == 1 ]] && grep -q "wisal-admin : fichier ${C1:0:12}, branche ${X:0:12}" "$TMP/etat2"; verifier $? "etat : écart fichier / branche signalé"
echo "$C1" >"$E/refs/wisal-admin_production"
V retour >"$TMP/ret" 2>&1; code=$?
[[ $code == 0 ]] && grep -qx "WISAL_BACKEND_VERSION=$A1" "$D/versions.env" && grep -q '^Retour arrière des versions production' <<<"$(git -C "$D" log -1 --format=%s)"
verifier $? "retour : versions.env remis à l'état précédent et commité"
V publier >/dev/null 2>&1; [[ $? == 1 && $(branche backend production) == "$A2" ]]; verifier $? "retour : publication refusée tant que le retour n'est pas poussé"
git -C "$D" push -q origin main
V publier >"$TMP/pub7" 2>&1; code=$?
[[ $code == 0 && $(branche backend production) == "$A1" ]] && grep -q "^PATCH repos/bicher20/wisal-backend/git/refs/heads/production sha=$A1 force=true" "$E/journal"
verifier $? "retour : branche reculée (déplacement forcé) puis Deploy"
premier=$(git -C "$D" log --format=%H --reverse | head -n 1)
V retour "$premier" >/dev/null 2>&1 && grep -qx "WISAL_BACKEND_VERSION=$(sha 0)" "$D/versions.env"; verifier $? "retour COMMIT : état d'un commit précis de wisal-deploy"

echo "Recette et cas d'erreur"
commit backend feat-x "$X"; ci backend "$X" success; ci front "$B1" success; ci admin "$C1" success
git -C "$D" push -q origin main
V proposer --recette backend=feat-x front=main admin=main >/dev/null 2>&1 && grep -qx "WISAL_BACKEND_VERSION=$X" "$D/versions-recette.env"
verifier $? "proposer --recette : versions-recette.env seulement"
git -C "$D" commit -q -am "Versions recette"; git -C "$D" push -q origin main
V publier --recette >"$TMP/rec" 2>&1; code=$?
[[ $code == 0 && $(branche backend recette) == "$X" && $(branche backend production) == "$A1" ]] && grep -q 'Compose « wisal-recette »' "$TMP/rec" && grep -q 'wisal-front-test' "$TMP/rec"
verifier $? "publier --recette : branche « recette », commit hors main permis, production intacte"
V proposer --depuis-recette >/dev/null 2>&1 && grep -qx "WISAL_BACKEND_VERSION=$X" "$D/versions.env"; verifier $? "proposer --depuis-recette : la production reprend exactement la recette"
git -C "$D" commit -q -am "Promotion"; git -C "$D" push -q origin main
V publier >"$TMP/pub8" 2>&1; code=$?
[[ $code == 1 ]] && grep -q "wisal-backend : ${X:0:12} n'est pas un commit de main" "$TMP/pub8"; verifier $? "promotion d'un commit non fusionné refusée en production"
V publier --sans-controle-ci >/dev/null 2>&1; [[ $? == 1 ]]; verifier $? "--sans-controle-ci ne lève pas la règle « commit de main »"
sed -i.bak 's/^WISAL_FRONT_VERSION=.*/WISAL_FRONT_VERSION=main/' "$D/versions.env"; rm -f "$D/versions.env.bak"
V publier >"$TMP/pub9" 2>&1; [[ $? == 1 ]] && grep -q 'commit complet' "$TMP/pub9"; verifier $? "SHA invalide (nom de branche) refusé"
V inconnu >/dev/null 2>&1; [[ $? == 2 ]]; verifier $? "action inconnue : code 2"
bash -n "$SOURCE/scripts/versions.sh"; verifier $? "syntaxe bash"
grep -qE 'declare -A|mapfile|readarray|\$\{[a-z_]+,,\}' "$SOURCE/scripts/versions.sh"; [[ $? == 1 ]]; verifier $? "compatible bash 3.2 (macOS) : ni tableau associatif ni mapfile"

echo "$((total - echecs))/$total contrôles réussis"
[[ $echecs == 0 ]] || { echo "$echecs échec(s)"; exit 1; }
echo VERSIONS_TEST_OK
