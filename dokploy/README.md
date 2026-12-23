# Déploiement Dokploy de Wisal (production)

Guide pas à pas : **[docs/09-deploiement.md](../docs/09-deploiement.md)**.

| Fichier | Rôle |
|---|---|
| `docker-compose.yml` | Compose Dokploy « wisal » : api, worker, postgres (PostGIS), redis, openfga, clamav, statique (media + tuiles), sauvegarde, supervision (Gatus), umami (mesure d'audience sans cookie, tableau stats.<domaine>) + umami-init/umami-admin (base dédiée, mot de passe administrateur), photon (profil `secours`). Aucun port publié ; bases sur réseau interne ; api/worker/statique/sauvegarde/supervision en lecture seule, sans capacités Linux. L'API publie le modèle OpenFGA puis applique les migrations à chaque démarrage. |
| `traefik/wisal.yml` | Routage public par le Traefik de Dokploy (à copier dans *Traefik File System* → `dynamic/wisal.yml`) : HTTPS Let's Encrypt, www → domaine nu, en-têtes de sécurité, limite de débit du site, liste d'IP facultative (admin.* et /api/admin/*), /api/revalidate refusé, envois API ≤ 110 Mo, middleware Cloudflare pour le panneau. |
| `env.exemple` | Variables à saisir dans Dokploy (valeurs factices). |
| `postgres/` | Image PostGIS + création de la base `openfga` (aucun fichier du dépôt monté : Dokploy reclone à chaque déploiement). |
| `statique/` | Caddy interne HTTP : media (:8080, zone publique seulement) et tuiles PMTiles (:8081, Range, CORS Wisal). |
| `umami/` | Préparation de la mesure d'audience : base et rôle `umami` (sans accès aux autres bases), mot de passe de l'administrateur d'Umami (docs/09 § 22). |
| `sauvegarde/` | Sauvegarde nocturne incrémentale et dédupliquée (restic, binaire officiel épinglé par empreinte) des bases et fichiers, chiffrée, vers netcup Storage Space (NFS) et/ou S3 ; rotation GFS 7/4/6, vérification hebdomadaire avec restauration test, journal, alerte e-mail, contrôle externe, healthcheck ; `restaurer.sh` (`wisal-restauration`) : restauration et essai mensuel (docs/09 § 13.4). |
| `supervision/` | Gatus (image officielle épinglée par version et digest) + `config.yaml` versionné : sondes HTTPS du site, de l'API, de l'admin et des médias (code, temps de réponse, certificat), sondes internes de l'API, du worker, des droits non appliqués et de l'antivirus, alerte e-mail (SMTP Resend), historique SQLite. Tableau de bord non publié (tunnel SSH, docs/09 § 14). |
| `recette/` | Environnement de recette test.wisal.ma (même compose, autre instance) : `env.exemple`, `README.md`. Routage : `traefik/wisal-recette.yml`. |
| `tests/` | `verifier-config.py` (compose prod + recette, simulation du routage Traefik, doc et guide J0), `tester-statique.sh` (vrai Caddy), `tester-sauvegarde.sh` (sauvegarde + restauration réelles), `tester-doctor.sh`, `tester-secrets.sh`, `tester-runner.sh` (kit de déploiement), `tester-supervision.sh` (image de supervision construite et lancée durcie, CI), `tester-umami.sh` (base Umami sur un vrai PostgreSQL, mot de passe administrateur). |

L'API et le worker sont construits depuis le dépôt `wisal-backend` (son Dockerfile), branche d'environnement `production` (`recette` en recette). Le site (`wisal-front`) et l'admin (`wisal-admin`) sont des **Applications** Dokploy construites depuis leurs propres dépôts, même branche (App Names exacts `wisal-front` et `wisal-admin`). Les branches sont placées sur les versions de `versions.env` par `scripts/versions.sh publier`.

Kit de déploiement (dans `scripts/`) : `wisal-doctor.sh` (vérification ✔/✘ → « WISAL PRÊT »), `generer-secrets.sh` (secrets sur le poste de Marouane), `installer-runner-github.sh` (CI sur le serveur), `versions.sh` (versions déployées par PR, retour arrière), `preparer-api.sh` (migrations avant le Deploy, retour rapide). Guide J0 en 10 étapes : haut de `docs/09-deploiement.md`.

Contrôles locaux :

```bash
python3 tests/verifier-config.py            # CONFIG_DOKPLOY_OK
CADDY=caddy tests/tester-statique.sh        # STATIQUE_TEST_OK
PGHOST=/tmp RESTIC_BIN=/chemin/restic tests/tester-sauvegarde.sh   # SAUVEGARDE_TEST_OK (PostgreSQL 16 + restic ≥ 0.17)
PGHOST=/tmp PGUSER=postgres tests/tester-umami.sh                    # UMAMI_TEST_OK
bash tests/tester-doctor.sh                 # DOCTOR_TEST_OK
bash tests/tester-secrets.sh                # SECRETS_TEST_OK
bash tests/tester-runner.sh                 # RUNNER_TEST_OK (WISAL_APPLIS=dossier des 3 dépôts pour vérifier leurs workflows)
bash tests/tester-versions.sh               # VERSIONS_TEST_OK
bash tests/tester-supervision.sh            # SUPERVISION_TEST_OK (démon Docker nécessaire : tourne en CI)
python3 tests/verifier-env-api.py --applis ..   # ENV_API_OK (env.schema.json de l'API ↔ compose)
shellcheck -x scripts/*.sh dokploy/sauvegarde/*.sh dokploy/umami/*.sh tests/*.sh maps/*.sh secours-caddy/*.sh
```
