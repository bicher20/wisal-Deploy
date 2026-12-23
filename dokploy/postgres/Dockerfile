# PostgreSQL 16 + PostGIS 3.5 (base Alpine, comme l'ancienne image postgres:16-alpine : mêmes collations).
# Le script d'initialisation (création de la base « openfga ») est copié dans l'image : Dokploy reclone le dépôt
# à chaque déploiement, on ne monte donc aucun fichier du dépôt dans un conteneur.
# Il ne s'exécute qu'au premier démarrage, sur un volume vide.
FROM postgis/postgis:16-3.5-alpine@sha256:47e961a569fd52ff31f0fe205ed91eeab17d9f5fff6722e6d7ea6b588748b293
COPY init.sql /docker-entrypoint-initdb.d/10-openfga.sql
