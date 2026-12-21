#!/bin/sh
# Base « umami » et rôle « umami » de la mesure d'audience, dans l'instance PostgreSQL de Wisal (service umami-init).
# Idempotent : crée ce qui manque, remet le mot de passe du rôle à UMAMI_DB_PASSWORD, ferme les autres bases.
# Le rôle umami n'est ni super-utilisateur ni propriétaire d'autre chose que sa base ; CONNECT est retiré à PUBLIC
# sur les bases wisal et openfga (leur propriétaire « wisal » garde l'accès) : Umami ne peut rien y lire.
set -eu
: "${UMAMI_DB_PASSWORD:?UMAMI_DB_PASSWORD manquant}"
# Noms réglables pour les tests seulement (tests/tester-umami.sh)
PRINCIPALE="${UMAMI_BASE_PRINCIPALE:-wisal}"; AUTORISATIONS="${UMAMI_BASE_AUTORISATIONS:-openfga}"; ROLE="${UMAMI_ROLE:-umami}"
if [ "${#UMAMI_DB_PASSWORD}" -lt 24 ]; then echo "UMAMI_DB_PASSWORD trop court (24 caractères au moins)" >&2; exit 1; fi
for _ in 1 2 3 4 5 6 7 8 9 10 11 12; do pg_isready -q -d "$PRINCIPALE" && break; sleep 5; done
psql -v ON_ERROR_STOP=1 -q -d "$PRINCIPALE" -v pw="$UMAMI_DB_PASSWORD" -v role="$ROLE" -v principale="$PRINCIPALE" -v autorisations="$AUTORISATIONS" <<'SQL'
SELECT format('CREATE ROLE %I LOGIN', :'role') WHERE NOT EXISTS (SELECT FROM pg_roles WHERE rolname = :'role')\gexec
ALTER ROLE :"role" WITH LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION PASSWORD :'pw';
SELECT format('CREATE DATABASE %I OWNER %I', :'role', :'role') WHERE NOT EXISTS (SELECT FROM pg_database WHERE datname = :'role')\gexec
REVOKE CONNECT ON DATABASE :"principale" FROM PUBLIC;
SELECT format('REVOKE CONNECT ON DATABASE %I FROM PUBLIC', :'autorisations') WHERE EXISTS (SELECT FROM pg_database WHERE datname = :'autorisations')\gexec
SQL
echo "Mesure d'audience : base $ROLE prête"
