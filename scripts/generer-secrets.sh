#!/usr/bin/env bash
# Génère, SUR VOTRE ORDINATEUR, tous les secrets internes de Wisal dans un fichier local à coller dans Dokploy.
# Rien n'est envoyé nulle part : aucun accès réseau, aucune copie ailleurs que dans le fichier créé.
#
#   bash scripts/generer-secrets.sh                 # production → wisal-secrets-AAAA-MM-JJ.env
#   bash scripts/generer-secrets.sh --recette       # recette test.wisal.ma → wisal-recette-secrets-AAAA-MM-JJ.env
#   bash scripts/generer-secrets.sh --dossier ~/Coffre
#
# Linux et macOS (bash 3.2+, openssl ou /dev/urandom). Windows : instructions PowerShell dans docs/09-deploiement.md
# (section 21). Le fichier est créé avec les droits 600 (lisible par vous seul) et n'est jamais écrasé.
# Les clés de services tiers (Resend, Google, CMI) ne se génèrent pas : le fichier indique où les obtenir.
set -euo pipefail
umask 077

INSTANCE=production
DOSSIER="."
while [[ $# -gt 0 ]]; do
  case "$1" in
    --recette) INSTANCE=recette; shift ;;
    --dossier) DOSSIER="${2:?--dossier attend un chemin}"; shift 2 ;;
    -h|--help) sed -n '2,12p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "Paramètre inconnu : $1 (voir --help)" >&2; exit 2 ;;
  esac
done
[[ -d "$DOSSIER" ]] || { echo "Dossier introuvable : $DOSSIER" >&2; exit 2; }

DATE=$(date +%Y-%m-%d)
if [[ $INSTANCE == recette ]]; then FICHIER="$DOSSIER/wisal-recette-secrets-$DATE.env"; else FICHIER="$DOSSIER/wisal-secrets-$DATE.env"; fi
if [[ -e "$FICHIER" ]]; then
  echo "Le fichier $FICHIER existe déjà : il n'est jamais écrasé (des secrets déjà collés dans Dokploy seraient perdus)." >&2
  echo "Renommez-le ou supprimez-le vous-même si vous voulez vraiment en générer de nouveaux." >&2
  exit 1
fi

# 32 octets aléatoires en hexadécimal (64 caractères) : openssl si présent, sinon le générateur du noyau
hex32() {
  local v
  if command -v openssl >/dev/null 2>&1; then v=$(openssl rand -hex 32)
  else v=$(od -An -N32 -tx1 /dev/urandom | tr -d ' \n'); fi
  [[ ${#v} -eq 64 ]] || { echo "Générateur aléatoire indisponible" >&2; exit 1; }
  printf '%s' "$v"
}
# Mot de passe du dépôt de sauvegardes : 48 caractères lettres/chiffres (≈ 285 bits), facile à recopier sur papier
motdepasse() {
  local v
  v=$(LC_ALL=C tr -dc 'A-Za-z0-9' </dev/urandom | head -c 48 || true)
  [[ ${#v} -eq 48 ]] || { echo "Générateur aléatoire indisponible" >&2; exit 1; }
  printf '%s' "$v"
}

POSTGRES_PASSWORD=$(hex32); REDIS_PASSWORD=$(hex32); OPENFGA_PRESHARED_KEY=$(hex32)
JWT_SECRET=$(hex32); TOKEN_PEPPER=$(hex32); API_INTERNAL_TOKEN=$(hex32); REVALIDATE_TOKEN=$(hex32)
# Mesure d'audience (Umami) : rôle de sa base, secret de l'application, compte administrateur (docs/09 § 22)
UMAMI_DB_PASSWORD=$(hex32); UMAMI_APP_SECRET=$(hex32); UMAMI_ADMIN_PASSWORD=$(hex32)
BACKUP_RESTIC_PASSWORD=$(motdepasse)

if [[ $INSTANCE == recette ]]; then
  TITRE="RECETTE (test.wisal.ma)"; COMPOSE="wisal-recette"; FRONT="wisal-front-test"
else
  TITRE="PRODUCTION (wisal.ma)"; COMPOSE="wisal"; FRONT="wisal-front"
fi

# Écriture en une fois dans un fichier neuf (noclobber : jamais d'écrasement, même en cas de course)
set -o noclobber
{
cat <<EOF
# ======================================================================================================
# Wisal — secrets internes, $TITRE — générés le $DATE sur cet ordinateur
# ======================================================================================================
# CONFIDENTIEL. À garder en 2 copies HORS LIGNE (ex. gestionnaire de mots de passe + clé USB ou papier au coffre).
# Ne jamais envoyer par e-mail, chat, ticket, ni le déposer dans un dépôt Git ou un dossier partagé.
# Sans BACKUP_RESTIC_PASSWORD, les sauvegardes sont IRRÉCUPÉRABLES.
# Une fois collés dans Dokploy et le fichier rangé en 2 copies : supprimer ce fichier de l'ordinateur.

# ------------------------------------------------------------------------------------------------------
# BLOC 1 — Dokploy → projet Wisal → Compose « $COMPOSE » → onglet Environment
#          (coller sous les lignes déjà présentes, puis Save ; Deploy à l'étape 9 du guide)
# ------------------------------------------------------------------------------------------------------
POSTGRES_PASSWORD=$POSTGRES_PASSWORD
REDIS_PASSWORD=$REDIS_PASSWORD
OPENFGA_PRESHARED_KEY=$OPENFGA_PRESHARED_KEY
JWT_SECRET=$JWT_SECRET
TOKEN_PEPPER=$TOKEN_PEPPER
API_INTERNAL_TOKEN=$API_INTERNAL_TOKEN
REVALIDATE_TOKEN=$REVALIDATE_TOKEN
UMAMI_DB_PASSWORD=$UMAMI_DB_PASSWORD
UMAMI_APP_SECRET=$UMAMI_APP_SECRET
UMAMI_ADMIN_PASSWORD=$UMAMI_ADMIN_PASSWORD
BACKUP_RESTIC_PASSWORD=$BACKUP_RESTIC_PASSWORD

# ------------------------------------------------------------------------------------------------------
# BLOC 2 — Dokploy → Application « $FRONT » → onglet Environment (MÊMES valeurs que le bloc 1)
# ------------------------------------------------------------------------------------------------------
API_INTERNAL_TOKEN=$API_INTERNAL_TOKEN
REVALIDATE_TOKEN=$REVALIDATE_TOKEN

# ------------------------------------------------------------------------------------------------------
# À NE JAMAIS CHANGER après la mise en ligne (sauf fuite) : TOKEN_PEPPER (invalide sessions, codes et 2FA de
# l'équipe), POSTGRES_PASSWORD (la base garde l'ancien), BACKUP_RESTIC_PASSWORD (docs/09 § 13.6).
# UMAMI_ADMIN_PASSWORD : aussi le mot de passe de connexion à stats.<domaine> (utilisateur admin).
# Changer JWT_SECRET déconnecte tout le monde (sans autre effet).
# ------------------------------------------------------------------------------------------------------

# ======================================================================================================
# CLÉS DE SERVICES TIERS — non générées ici : à créer dans chaque service et à coller DIRECTEMENT dans Dokploy
# (Compose « $COMPOSE » → Environment), jamais dans ce fichier ni dans un chat.
# ======================================================================================================
# RESEND_API_KEY         Resend → API Keys → Create API Key : permission « Sending access », domaine mail.wisal.ma
# RESEND_WEBHOOK_SECRET  Resend → Webhooks → Add endpoint : https://$([[ $INSTANCE == recette ]] && echo api-test || echo api).wisal.ma/api/webhooks/resend,
#                        événements email.* → ouvrir l'endpoint → « Signing secret » (whsec_…)
# UMAMI_IMAGE            sur le serveur : bash scripts/epingler-umami.sh → ligne UMAMI_IMAGE=…@sha256:… (docs/09 § 22)
# WISAL_GITHUB_TOKEN     GitHub → Settings → Developer settings → Fine-grained tokens : dépôt wisal-backend seulement,
#                        Contents : Read-only, expiration 1 an (docs/09 § 6) ; même jeton en production et en recette
EOF
if [[ $INSTANCE == recette ]]; then
cat <<'EOF'
# EMAIL_REDIRECT_TO      votre adresse : TOUS les e-mails de la recette y arrivent (obligatoire en recette)
# CMI_CLIENT_ID          identifiants de TEST fournis par le CMI (espace marchand de test) ; CMI_TEST_MODE=true
# CMI_STORE_KEY
# GOOGLE_*               facultatif : sans clé, carte Wisal ; GOOGLE_CLIENT_ID à laisser VIDE en recette
EOF
else
cat <<'EOF'
# GOOGLE_CLIENT_ID       Google Cloud → API et services → Identifiants → client OAuth « Web » (identifiant public)
# GOOGLE_MAPS_BROWSER_KEY  Google Cloud → Identifiants → clé « Wisal - navigateur (Maps JS) »
# GOOGLE_PLACES_API_KEY  Google Cloud → Identifiants → clé « Wisal - serveur (Places, Geocoding) »
#                        + Restrictions d'application : Adresses IP = IP du serveur netcup
# CMI_CLIENT_ID          contrat CMI du client (magasin dédié à wisal.ma) ; vides = paiement par carte désactivé
# CMI_STORE_KEY          d'abord les identifiants de TEST (CMI_TEST_MODE=true), production après validation (docs/09 § 8.6)
# BACKUP_ALERT_EMAIL     votre adresse : alerte si une sauvegarde échoue
# GOOGLE_SEARCH_CONSOLE_CREDENTIALS  clé JSON du compte de service Search Console (lecture seule), docs/09 § 22.3
EOF
fi
cat <<'EOF'
# Vérification sans rien afficher : sur le serveur, bash wisal-doctor.sh (section « Variables d'environnement »).
EOF
} >"$FICHIER"
set +o noclobber
chmod 600 "$FICHIER"

echo "Secrets $TITRE générés dans : $FICHIER (droits 600, lisible par vous seul)"
echo
echo "À FAIRE MAINTENANT :"
echo "  1. Faire 2 copies HORS LIGNE de ce fichier (gestionnaire de mots de passe + clé USB ou papier au coffre)."
echo "     Le mot de passe des sauvegardes (BACKUP_RESTIC_PASSWORD) est le seul moyen de les relire."
echo "  2. Coller le BLOC 1 dans Dokploy → Compose « $COMPOSE » → Environment, et le BLOC 2 dans « $FRONT »."
echo "  3. Supprimer ensuite le fichier de cet ordinateur."
echo "Rien n'a été envoyé sur Internet. Les valeurs ne sont pas affichées ici : ouvrez le fichier pour les copier."
