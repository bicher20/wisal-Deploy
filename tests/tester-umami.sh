#!/usr/bin/env bash
# Tests de la préparation de la mesure d'audience (dokploy/umami/) :
#  1. base.sh sur un PostgreSQL réel (si joignable : PGHOST/PGUSER) : rôle et base créés, idempotent, mot de passe
#     remis à jour, rôle sans privilège, CONNECT retiré sur les bases de Wisal (le rôle n'y entre pas) ;
#  2. admin.sh contre un faux Umami (HTTP local) : mot de passe par défaut remplacé, déjà en place → rien,
#     mot de passe inconnu → échec explicite ; aucun secret sur la ligne de commande ;
#  3. shellcheck des scripts de dokploy/umami.
# Usage : bash tests/tester-umami.sh   → UMAMI_TEST_OK
# « [[ condition ]]; verifier $? … » : code de la condition voulu (SC2319).
# shellcheck disable=SC2319
set -uo pipefail
ICI="$(cd "$(dirname "$0")" && pwd)"
U="$ICI/../dokploy/umami"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"; [[ -n "${PID:-}" ]] && kill "$PID" 2>/dev/null; nettoyer_pg' EXIT
echecs=0; total=0
verifier() { total=$((total + 1)); if [[ "$1" == 0 ]]; then printf '  ok  %s\n' "$2"; else printf '  KO  %s\n' "$2"; echecs=$((echecs + 1)); fi; }
nettoyer_pg() { [[ "${PG:-0}" == 1 ]] || return 0; for b in dokt_um_wisal dokt_um_fga dokt_um; do dropdb --if-exists "$b" >/dev/null 2>&1; done; psql -d postgres -qc 'drop role if exists dokt_um' >/dev/null 2>&1; }

# ------------------------------------------------------------------ 1. base.sh
PG=0
if command -v psql >/dev/null && pg_isready -q -d postgres 2>/dev/null; then PG=1; fi
if [[ $PG == 1 ]]; then
  echo "base.sh (PostgreSQL réel)"
  nettoyer_pg; createdb dokt_um_wisal && createdb dokt_um_fga
  base() { UMAMI_DB_PASSWORD="$1" UMAMI_BASE_PRINCIPALE=dokt_um_wisal UMAMI_BASE_AUTORISATIONS=dokt_um_fga UMAMI_ROLE=dokt_um sh "$U/base.sh"; }
  base MotDePasseUmamiTest0123456789 >/dev/null; verifier $? "première exécution : base et rôle créés"
  base MotDePasseUmamiTest0123456789 >/dev/null; verifier $? "seconde exécution : idempotente"
  [[ "$(psql -U dokt_um -d dokt_um -Atc 'select current_user' 2>/dev/null)" == dokt_um ]]; verifier $? "le rôle se connecte à sa base"
  ! psql -U dokt_um -d dokt_um_wisal -Atc 'select 1' >/dev/null 2>&1; verifier $? "le rôle n'entre pas dans la base principale de Wisal (CONNECT retiré)"
  ! psql -U dokt_um -d dokt_um_fga -Atc 'select 1' >/dev/null 2>&1; verifier $? "ni dans la base des autorisations"
  [[ "$(psql -d postgres -Atc "select rolsuper::text || rolcreatedb::text || rolcreaterole::text from pg_roles where rolname = 'dokt_um'")" == falsefalsefalse ]]; verifier $? "rôle sans privilège (ni super-utilisateur, ni création de base ou de rôle)"
  [[ "$(psql -d postgres -Atc "select pg_get_userbyid(datdba) from pg_database where datname = 'dokt_um'")" == dokt_um ]]; verifier $? "la base appartient au rôle"
  avant=$(psql -d postgres -Atc "select rolpassword from pg_authid where rolname = 'dokt_um'" 2>/dev/null)
  base AutreMotDePasseUmami0123456789 >/dev/null
  apres=$(psql -d postgres -Atc "select rolpassword from pg_authid where rolname = 'dokt_um'" 2>/dev/null)
  [[ -n "$apres" && "$avant" != "$apres" ]]; verifier $? "mot de passe du rôle remis à la valeur de UMAMI_DB_PASSWORD"
  ! UMAMI_DB_PASSWORD=court sh "$U/base.sh" >/dev/null 2>&1; verifier $? "mot de passe trop court refusé"
else
  echo "base.sh : PostgreSQL non joignable, contrôle réel ignoré (lancer avec PGHOST/PGUSER pour l'exécuter)"
fi

# ------------------------------------------------------------------ 2. admin.sh contre un faux Umami
echo "admin.sh (faux Umami)"
unset HTTPS_PROXY HTTP_PROXY https_proxy http_proxy ALL_PROXY all_proxy
PORT=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1])')
cat >"$TMP/umami.py" <<'PY'
import http.server, json, sys
etat = {"mdp": sys.argv[2]}
class H(http.server.BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def reponse(self, code, corps):
        b = json.dumps(corps).encode(); self.send_response(code); self.send_header("Content-Type", "application/json"); self.end_headers(); self.wfile.write(b)
    def do_POST(self):
        corps = json.loads(self.rfile.read(int(self.headers.get("Content-Length", 0))) or b"{}")
        if self.path == "/api/auth/login":
            if corps.get("username") == "admin" and corps.get("password") == etat["mdp"]:
                return self.reponse(200, {"token": "jeton-" + etat["mdp"]})
            return self.reponse(401, {"error": "incorrect-username-password"})
        if self.path == "/api/me/password":
            if self.headers.get("Authorization") != "Bearer jeton-" + etat["mdp"] or corps.get("currentPassword") != etat["mdp"]:
                return self.reponse(400, {"error": "bad"})
            etat["mdp"] = corps["newPassword"]; open(sys.argv[3], "w").write(etat["mdp"])
            return self.reponse(200, {"ok": True})
        self.reponse(404, {})
http.server.HTTPServer(("127.0.0.1", int(sys.argv[1])), H).serve_forever()
PY
demarrer() { [[ -n "${PID:-}" ]] && kill "$PID" 2>/dev/null; python3 "$TMP/umami.py" "$PORT" "$1" "$TMP/mdp" & PID=$!; for _ in 1 2 3 4 5 6 7 8 9 10; do (exec 3<>"/dev/tcp/127.0.0.1/$PORT") 2>/dev/null && break; sleep 0.3; done; }
NOUVEAU='Nouveau"Mdp\Umami0123456789abcdef'
demarrer umami
sortie=$(UMAMI_URL="http://127.0.0.1:$PORT" UMAMI_ADMIN_PASSWORD="$NOUVEAU" sh "$U/admin.sh" 2>&1); code=$?
[[ $code == 0 && "$(cat "$TMP/mdp" 2>/dev/null)" == "$NOUVEAU" ]] && grep -q 'remplacé' <<<"$sortie"; verifier $? "mot de passe par défaut « umami » remplacé (guillemets et barre oblique inverse compris)"
! grep -qF "$NOUVEAU" <<<"$sortie"; verifier $? "aucun mot de passe affiché"
sortie=$(UMAMI_URL="http://127.0.0.1:$PORT" UMAMI_ADMIN_PASSWORD="$NOUVEAU" sh "$U/admin.sh" 2>&1); code=$?
[[ $code == 0 ]] && grep -q 'déjà en place' <<<"$sortie"; verifier $? "relance : déjà en place, rien n'est changé"
demarrer 'ChangeALaMain0123456789'
sortie=$(UMAMI_URL="http://127.0.0.1:$PORT" UMAMI_ADMIN_PASSWORD="$NOUVEAU" sh "$U/admin.sh" 2>&1); code=$?
[[ $code == 1 ]] && grep -q 'Profil' <<<"$sortie"; verifier $? "mot de passe changé à la main : échec avec la correction"
! grep -nE -e '--post-data' -e 'password=' "$U/admin.sh" >/dev/null; verifier $? "corps des requêtes par fichier (--post-file), jamais sur la ligne de commande"

# ------------------------------------------------------------------ 3. shellcheck
if command -v shellcheck >/dev/null; then shellcheck "$U"/*.sh; verifier $? "shellcheck dokploy/umami/*.sh"; fi

echo "$((total - echecs))/$total contrôles réussis"
[[ $echecs == 0 ]] || { echo "$echecs échec(s)"; exit 1; }
echo UMAMI_TEST_OK
