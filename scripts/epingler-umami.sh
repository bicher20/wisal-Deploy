#!/usr/bin/env bash
# Donne la ligne UMAMI_IMAGE épinglée par EMPREINTE (sha256) de l'image officielle d'Umami, à coller dans Dokploy
# (Compose → Environment), pour que chaque déploiement utilise exactement l'image vérifiée (docs/09 § 22).
#   Sur le serveur (groupe docker) :  bash scripts/epingler-umami.sh            → version par défaut ci-dessous
#                                     bash scripts/epingler-umami.sh 3.5.2      → autre version (lire ses notes avant)
# Sortie : UMAMI_IMAGE=ghcr.io/umami-software/umami:<version>@sha256:<empreinte> ; code 0, sinon 1.
set -euo pipefail
UMAMI_VERSION="${1:-3.5.1}"
[[ "$UMAMI_VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "Version attendue : X.Y.Z (ex. 3.5.1)" >&2; exit 2; }
IMAGE="ghcr.io/umami-software/umami:$UMAMI_VERSION"
command -v docker >/dev/null || { echo "Docker introuvable : lancer ce script sur le serveur." >&2; exit 1; }
docker pull -q "$IMAGE" >/dev/null
EMPREINTE=$(docker image inspect -f '{{range .RepoDigests}}{{println .}}{{end}}' "$IMAGE" | grep '^ghcr.io/umami-software/umami@sha256:' | head -n 1 | cut -d@ -f2)
[[ "$EMPREINTE" =~ ^sha256:[0-9a-f]{64}$ ]] || { echo "Empreinte introuvable pour $IMAGE" >&2; exit 1; }
echo "UMAMI_IMAGE=$IMAGE@$EMPREINTE"
