# Sécurité du serveur Wisal (partie infrastructure)

Partie « Serveur » de l'audit de sécurité du 18/12/2026, déplacée ici le 21/12/2026 avec la séparation du dépôt
`wisal-deploy`. La sécurité applicative (comptes, sessions, droits, fichiers, contenus, journaux) reste décrite dans
`wisal-backend/docs/securite.md`.

- Seuls les ports 22/80/443 sont ouverts (pare-feu netcup + ufw) ; PostgreSQL, Redis et OpenFGA sur un réseau Docker interne sans accès Internet ; mots de passe obligatoires (Redis compris).
- Conteneurs sans gain de privilèges (`no-new-privileges`), API, worker, serveur statique et sauvegarde sans capacité Linux et en lecture seule.
- Traefik (Dokploy, `dokploy/traefik/wisal.yml`) : HTTPS automatique, en-têtes de sécurité, taille des envois vers l'API limitée, **limite de débit par IP devant le site**, route interne de revalidation non exposée, **liste d'adresses IP autorisées pour l'admin** (facultative, admin.* et `/api/admin/*`). Panneau Dokploy sur sous-domaine dédié, 2FA, port 3000 fermé, Cloudflare Access.
- Modèle d'autorisation OpenFGA publié automatiquement à chaque démarrage (pas de version oubliée en production).
- VPS : SSH par clé uniquement (utilisateur de déploiement seul, 3 essais), pare-feu ufw, fail2ban, mises à jour de sécurité automatiques (`scripts/bootstrap-ubuntu.sh`).
- Sauvegardes quotidiennes **incrémentales chiffrées (restic, AES-256 authentifié)**, mot de passe du dépôt gardé hors ligne par Marouane ; aucune copie distante en clair (docs/09-deploiement.md § 13, `docs/sauvegardes.md`).
- Versions déployées : seulement des commits de `main` dont `qualite`, `secrets` et `dependances` ont réussi sur GitHub Actions (contrôlé par `scripts/versions.sh publier`), tracées dans `versions.env`, modifié par PR (`main` protégée).
- Lecture du code de l'API par le serveur : jeton GitHub à granularité fine, **lecture seule** d'un seul dépôt, utilisé uniquement pendant la construction (secret BuildKit), jamais dans l'image ni dans l'environnement des conteneurs.
- Runner GitHub auto-hébergé (facultatif) : utilisateur sans sudo, hors du groupe docker, Docker rootless, forks exclus (docs/09 § 19).

Contrôles automatiques de ce dépôt : `tests/verifier-config.py` (compose, Traefik simulé, absence de secret réel dans
les exemples et la doc), `tests/tester-*.sh`, shellcheck.
