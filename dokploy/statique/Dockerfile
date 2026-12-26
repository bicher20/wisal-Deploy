# Serveur de fichiers statiques interne (HTTP seul, derrière Traefik de Dokploy) :
#   :8080 → media.<domaine> (photos publiques)   :8081 → tiles.<domaine> (carte PMTiles)   :8082 → santé (interne)
FROM caddy:2.10-alpine@sha256:4c6e91c6ed0e2fa03efd5b44747b625fec79bc9cd06ac5235a779726618e530d
# L'image officielle donne au binaire la capacité cap_net_bind_service (ports < 1024). Avec « cap_drop: ALL » du compose, le
# noyau refuse alors de le lancer (« operation not permitted ») : photos et cartes hors service. Retirée : ports 8080 à 8082 ici.
RUN setcap -r /usr/bin/caddy
COPY Caddyfile /etc/caddy/Caddyfile
# Vérification de la syntaxe dès la construction : un Caddyfile invalide fait échouer le déploiement, pas le site
RUN WISAL_DOMAIN=exemple.ma caddy validate --config /etc/caddy/Caddyfile --adapter caddyfile
EXPOSE 8080 8081
