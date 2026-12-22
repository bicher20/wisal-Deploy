#!/bin/sh
# Mot de passe de l'administrateur d'Umami (service umami-admin, après le démarrage d'Umami) : à la première
# installation, Umami crée « admin » avec le mot de passe public « umami » ; il est remplacé ici par UMAMI_ADMIN_PASSWORD
# (le même que l'API utilise pour lire les chiffres). Idempotent : rien à faire si le mot de passe est déjà en place.
# Aucun secret sur la ligne de commande (corps des requêtes écrits dans un fichier temporaire en mémoire).
set -eu
: "${UMAMI_URL:?UMAMI_URL manquant}" "${UMAMI_ADMIN_PASSWORD:?UMAMI_ADMIN_PASSWORD manquant}"
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
echappe() { printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g'; }
connexion() {
  printf '{"username":"admin","password":"%s"}' "$(echappe "$1")" > "$T/corps"
  wget -q -O - --header 'Content-Type: application/json' --post-file "$T/corps" "$UMAMI_URL/api/auth/login" 2>/dev/null || true
}
case "$(connexion "$UMAMI_ADMIN_PASSWORD")" in
  *'"token"'*) echo "Umami : mot de passe de l'administrateur déjà en place"; exit 0 ;;
esac
jeton=$(connexion umami | sed -n 's/.*"token" *: *"\([^"]*\)".*/\1/p')
if [ -z "$jeton" ]; then
  echo "Umami : connexion de l'administrateur impossible (mot de passe changé dans Umami ?). Le remettre à la valeur de UMAMI_ADMIN_PASSWORD : stats.<domaine> → Profil → Mot de passe." >&2
  exit 1
fi
printf '{"currentPassword":"umami","newPassword":"%s"}' "$(echappe "$UMAMI_ADMIN_PASSWORD")" > "$T/corps"
wget -q -O /dev/null --header "Authorization: Bearer $jeton" --header 'Content-Type: application/json' --post-file "$T/corps" "$UMAMI_URL/api/me/password"
echo "Umami : mot de passe de l'administrateur remplacé par UMAMI_ADMIN_PASSWORD"
