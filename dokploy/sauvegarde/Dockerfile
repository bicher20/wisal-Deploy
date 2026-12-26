# Sauvegardes incrémentales et dédupliquées de Wisal : pg_dump 16 (même version que le serveur) + restic.
# restic : binaire officiel du projet (https://github.com/restic/restic/releases), version ÉPINGLÉE et vérifiée par son
# empreinte SHA-256 (publiée dans SHA256SUMS, fichier signé par la clé GPG des mainteneurs CF8F18F2844575973F79D4E191A6868BD3F7A907).
# La construction échoue si le fichier téléchargé ne correspond pas à l'empreinte. Mise à jour : docs/09-deploiement.md 13.7.
# age reste installé pour relire les archives de l'ancien format (avant le 20/12/2026) pendant leur durée de conservation.
FROM postgres:16-alpine@sha256:e7642ac3e515e24afb33f63eb6a21f3326e4c0ae6110129f5ef206ee48502c93
ARG RESTIC_VERSION=0.18.1
ARG RESTIC_SHA256_AMD64=680838f19d67151adba227e1570cdd8af12c19cf1735783ed1ba928bc41f363d
ARG RESTIC_SHA256_ARM64=87f53fddde38764095e9c058a3b31834052c37e5826d2acf34e18923c006bd45
# Sans valeur par défaut : elle l'emporterait sur l'architecture donnée par BuildKit (restic amd64 posé dans une image arm64)
ARG TARGETARCH
RUN apk add --no-cache bash age curl tini coreutils ca-certificates \
 && case "$TARGETARCH" in amd64) EMPREINTE="$RESTIC_SHA256_AMD64" ;; arm64) EMPREINTE="$RESTIC_SHA256_ARM64" ;; *) echo "architecture non prise en charge : $TARGETARCH" >&2; exit 1 ;; esac \
 && curl -fsSL -o /tmp/restic.bz2 "https://github.com/restic/restic/releases/download/v${RESTIC_VERSION}/restic_${RESTIC_VERSION}_linux_${TARGETARCH}.bz2" \
 && echo "$EMPREINTE  /tmp/restic.bz2" | sha256sum -c - \
 && bunzip2 -c /tmp/restic.bz2 > /usr/local/bin/restic && rm -f /tmp/restic.bz2 && chmod 755 /usr/local/bin/restic \
 && restic version \
 && install -d -o 1000 -g 1000 -m 700 /sauvegardes \
 && install -d -o 1000 -g 1000 -m 755 /externe
COPY sauvegarde.sh /usr/local/bin/wisal-sauvegarde
COPY restaurer.sh /usr/local/bin/wisal-restauration
COPY planificateur.sh /usr/local/bin/wisal-planificateur
COPY sante.sh /usr/local/bin/wisal-sauvegarde-sante
RUN chmod 755 /usr/local/bin/wisal-sauvegarde /usr/local/bin/wisal-restauration /usr/local/bin/wisal-planificateur /usr/local/bin/wisal-sauvegarde-sante
USER 1000:1000
ENV HOME=/tmp
ENTRYPOINT ["/sbin/tini", "--"]
CMD ["wisal-planificateur"]
