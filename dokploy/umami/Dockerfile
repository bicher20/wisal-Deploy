# Préparation de la mesure d'audience (Umami) : client PostgreSQL + scripts copiés dans l'image (Dokploy reclone le
# dépôt à chaque déploiement : rien n'est monté). Même image de base que le service postgres (déjà téléchargée).
FROM postgis/postgis:16-3.5-alpine
COPY base.sh /usr/local/bin/wisal-umami-base
COPY admin.sh /usr/local/bin/wisal-umami-admin
RUN chmod 755 /usr/local/bin/wisal-umami-base /usr/local/bin/wisal-umami-admin
