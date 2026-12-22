# Supervision de Wisal : Gatus (https://github.com/TwiN/gatus, licence Apache-2.0), sondes et alertes par e-mail.
# Image officielle twinproduction/gatus ÉPINGLÉE par version ET par empreinte (digest de l'index multi-architecture,
# relevé le 22/12/2026 sur le registre Docker Hub). Mise à jour : docs/09-deploiement.md § 14.
#
# L'image officielle part de « scratch » (aucun shell, aucun outil) et tourne en root par défaut. On y ajoute :
#   - la configuration versionnée (config.yaml), copiée ici car Dokploy reclone le dépôt et ne monte aucun fichier ;
#   - busybox (binaire STATIQUE de l'image officielle busybox, épinglée elle aussi) pour la seule sonde de santé
#     du conteneur (wget vers http://127.0.0.1:8080/health) ;
#   - le dossier /data de l'historique (SQLite), propriété de l'utilisateur non privilégié 65534 (nobody).
FROM busybox:1.37.0-musl@sha256:ab3c17bffe320906cb217e1ef8d840a2c188a4a133b53216f6f10acb6360981d AS outils
RUN mkdir -p /sortie/data && chown 65534:65534 /sortie/data && chmod 700 /sortie/data

FROM twinproduction/gatus:v5.38.0@sha256:085ed63da963728965d00a3c78aa6167e3bf135218485b893201758e079e8415
COPY --from=outils /bin/busybox /usr/local/bin/busybox
COPY --from=outils --chown=65534:65534 /sortie/ /
COPY config.yaml /config/config.yaml
ENV GATUS_CONFIG_PATH=/config/config.yaml
USER 65534:65534
EXPOSE 8080
