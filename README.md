# wisal-deploy — mise en ligne et exploitation de Wisal.ma

Ce dépôt contient **tout ce qui sert à faire tourner Wisal sur le serveur**, et rien du code des applications :
la configuration du serveur (Dokploy, Traefik, base de données, sauvegardes), les scripts d'installation et de
vérification, le guide de mise en ligne, et la liste des **versions déployées** des trois applications.

| Dépôt | Contenu |
|---|---|
| `bicher20/wisal-backend` | API et tâches de fond (code, Dockerfile, migrations, scripts applicatifs) |
| `bicher20/wisal-front` | site public (code, Dockerfile) |
| `bicher20/wisal-admin` | back-office (code, Dockerfile) |
| **`bicher20/wisal-deploy`** (ici) | serveur, déploiement, sauvegardes, versions en ligne |

Propriété : ALL MEDICAL SARL AU, voir [LICENSE](LICENSE). Les quatre dépôts sont **publics** (décision du 22/12/2026,
`wisal-backend/docs/00-decisions.md`) : rien de secret ne doit y entrer (valeurs `FACTICE` dans les `*.exemple`) ; la
CI `securite.yml` cherche les secrets dans tout l'historique (gitleaks, exceptions justifiées dans `.gitleaks.toml`).
Conséquence pour le runner auto-hébergé (§ 19 du guide) : son script refuse les dépôts publics, la CI tourne donc sur
les machines GitHub, gratuites pour un dépôt public.

## En bref, pour un non-spécialiste

- **Mettre Wisal en ligne la première fois** : suivre [docs/09-deploiement.md](docs/09-deploiement.md), partie
  « Mise en ligne en 10 étapes ». Chaque étape dit qui fait quoi, combien de temps, et se vérifie avec
  `bash scripts/wisal-doctor.sh` qui finit par **« WISAL PRÊT »** ou par la liste des corrections.
- **Publier une nouvelle version** (10 à 15 minutes, § 11 du guide ; `main` est protégée, tout passe par une PR) :
  ```bash
  git pull
  bash scripts/versions.sh proposer --depuis-recette   # exactement les versions déjà essayées en recette (§ 18)
  bash scripts/versions.sh pr            # ouvre la PR et affiche les commandes pour attendre ses contrôles et la fusionner
  git pull                               # une fois la PR fusionnée
  bash scripts/versions.sh publier       # vérifie (code fusionné, CI verte) puis prépare la mise en ligne
  ```
  puis cliquer sur **Deploy** dans Dokploy pour les services indiqués.
- **Revenir en arrière** (§ 12) : `bash scripts/versions.sh retour`, `pr`, fusion, `git pull`, `publier`, Deploy. API en panne
  juste après un Deploy : `bash ~/preparer-api.sh --revenir` sur le serveur, environ une minute.
- **Restaurer une sauvegarde** : § 13.4 du guide, à répéter en recette avant l'ouverture.
- **Savoir ce qui est en ligne** : le fichier [`versions.env`](versions.env) (et son historique Git : qui a mis quoi en
  ligne, et quand)  ; `bash scripts/versions.sh etat` confirme que
  les branches GitHub suivent ce fichier, et `wisal-doctor` sur le serveur compare ce qui tourne vraiment.

Prérequis sur l'ordinateur : `git`, [GitHub CLI](https://cli.github.com) connecté (`gh auth login`), bash (macOS,
Linux, ou « Git Bash » sous Windows).

## Comment les versions sont appliquées

```
versions.env (ce dépôt)            branche « production » de chaque dépôt          Dokploy
WISAL_BACKEND_VERSION=<commit>  →  wisal-backend@production = <commit>  →  Compose « wisal » (api, worker)
WISAL_FRONT_VERSION=<commit>    →  wisal-front@production   = <commit>  →  Application « wisal-front »
WISAL_ADMIN_VERSION=<commit>    →  wisal-admin@production   = <commit>  →  Application « wisal-admin »
              scripts/versions.sh publier                       bouton Deploy
```

- `versions.env` est la **seule source de vérité** : des commits exacts (40 caractères), jamais « la dernière version ».
  `versions-recette.env` fait de même pour l'environnement de recette `test.wisal.ma` (branche `recette`).
- Chaque image est construite **depuis le dépôt de son application, avec son propre Dockerfile** : ce dépôt ne copie
  aucun code applicatif. Le Compose construit l'API depuis
  `https://github.com/bicher20/wisal-backend.git#production` (jeton de lecture seule `WISAL_GITHUB_TOKEN`, transmis
  comme secret de construction) ; le site et l'admin sont des Applications Dokploy qui suivent la branche `production`.
- Les branches `production` et `recette` ne reçoivent jamais de commit : seul `versions.sh publier` les déplace, après
  avoir vérifié que `versions.env` est celui de `main`, que chaque commit est sur `main` (production) et que les contrôles
  `qualite`, `secrets` et `dependances` de GitHub Actions sont réussis.
- Retour arrière = remettre `versions.env` dans un état précédent ; l'historique Git du fichier est le journal des
  mises en ligne.

## Pourquoi un dépôt séparé (choix du 21/12/2026)

Deux pratiques existent : tout dans le dépôt de l'application (monorepo, ex. Kamal avec `config/deploy.yml`), ou un
dépôt de configuration séparé (« dépôt d'environnement » du GitOps). Le guide de bonnes pratiques d'Argo CD
recommande le second pour cinq raisons, toutes vraies pour Wisal
([Argo CD — Best Practices](https://argo-cd.readthedocs.io/en/stable/user-guide/best_practices/)) :

1. **séparation** : changer un réglage du serveur ne relance pas la CI de l'API (minutes GitHub Actions comptées) ;
2. **historique propre** : ce dépôt ne contient que des changements d'exploitation, `versions.env` compris ;
3. **application à plusieurs dépôts** : Wisal = 3 dépôts aux rythmes différents ; leur configuration commune
   (routage, jetons partagés, recette) n'avait pas sa place dans l'API ;
4. **droits** : on peut ouvrir les dépôts de code à un développeur sans lui donner la main sur la production ;
5. **pas de boucle** : la CI d'une application ne modifie jamais ce dépôt.

Contrepartie : une cohérence entre dépôts à surveiller. Elle est **vérifiée automatiquement** : l'API publie son
contrat de variables d'environnement (`env.schema.json`, généré et testé dans `wisal-backend`) ; la CI de ce dépôt le lit
à la version de `versions.env` et échoue si le compose oublie une variable obligatoire, en passe une inconnue, ou une
valeur interdite (`tests/verifier-env-api.py`).

L'historique Git des fichiers déplacés a été conservé (import depuis `wisal-backend/deploy/` au commit `a13995b`).

## Changer de système de déploiement (Dokploy → Coolify, Kamal, k3s…)

Seul ce dépôt change ; les trois dépôts applicatifs n'ont rien à savoir de l'outil. Ce qui reste valable quel que
soit l'outil :

- **les images** : chaque application se construit avec son Dockerfile, depuis sa branche d'environnement (ou
  directement depuis le commit de `versions.env`) ; les arguments de construction du site et de l'admin
  (`NEXT_PUBLIC_*`) sont listés au § 8.2–8.3 du guide ;
- **`versions.env` et `scripts/versions.sh`** : indépendants de Dokploy (ils ne parlent qu'à GitHub) ;
- **les variables** : `dokploy/env.exemple` et le contrat `env.schema.json` de l'API ;
- **les services et leurs protections** : `dokploy/docker-compose.yml` est un Compose standard (aucune extension
  Dokploy hormis le réseau externe `dokploy-network` et l'absence de ports publiés) ; `dokploy/traefik/wisal.yml` est
  un fichier dynamique Traefik standard ; `dokploy/sauvegarde/` et `dokploy/statique/` sont des images autonomes ;
- **les sauvegardes** : restic, indépendant de l'outil (dépôts sur Storage Space / S3).

Marche à suivre :
1. créer un dossier à côté de `dokploy/` (ex. `coolify/`, `kamal/`, `k3s/`) en partant du compose et du fichier
   Traefik : Coolify lit le même Compose (remplacer le réseau `dokploy-network` par le sien) ; Kamal demande un
   `deploy.yml` par application (services = api, worker ; accessoires = postgres, redis, openfga, clamav) et un
   registre d'images ; k3s demande des manifestes (ou `kompose convert` comme point de départ) et un Ingress Traefik
   reprenant les règles de `wisal.yml` ;
2. si l'outil a besoin d'un registre (Kamal, k3s) : publier les images `ghcr.io/bicher20/<appli>:<commit>` depuis
   la CI de chaque application (job « image » déjà présent, actif sur `main`) et les référencer par les commits de
   `versions.env` au lieu des branches ;
3. adapter `scripts/wisal-doctor.sh` (groupes `services` et `env`, qui lisent l'état des conteneurs Dokploy) et la
   partie Dokploy du guide ; garder `tests/verifier-config.py` et `tests/verifier-env-api.py` en les pointant sur
   les nouveaux fichiers ;
4. installer le nouvel outil sur un **serveur neuf**, restaurer la dernière sauvegarde (guide § 13.5), vérifier avec
   `wisal-doctor`, puis basculer le DNS ; ne jamais faire tourner deux outils sur le même serveur (ports 80/443).

## Arborescence

```
versions.env, versions-recette.env   versions déployées (production, recette)
dokploy/                             Compose Dokploy (prod et recette), env.exemple, routage Traefik, images
                                     postgres (PostGIS), statique (Caddy : media + tuiles), sauvegarde (restic)
scripts/                             bootstrap-ubuntu.sh (serveur), wisal-doctor.sh (vérification), generer-secrets.sh,
                                     installer-runner-github.sh, versions.sh, preparer-api.sh (mise à jour de l'API)
maps/, photon/                       carte de secours PMTiles (construite sur l'hôte) et géocodeur de secours
secours-caddy/                       ancienne voie sans Dokploy (plan B, annexe A du guide)
docs/                                09-deploiement.md (guide + annexes), sauvegardes.md, kit-deploiement.md,
                                     securite-serveur.md
tests/                               verifier-config.py, verifier-env-api.py, tester-*.sh
```

## CI

`.github/workflows/ci.yml` (PR et `main`, exécution dépassée annulée, aucun job d'image) : compose et routage Traefik
simulé (`verifier-config.py`), cohérence avec le contrat de l'API à la version déployée (`verifier-env-api.py`, avec
contrôle négatif), shellcheck, tests du kit (`tester-doctor`, `tester-secrets`, `tester-runner`, `tester-versions`).

- **Secret de dépôt `WISAL_LECTURE_DEPOTS`** (facultatif depuis que les dépôts sont publics, 22/12/2026) : jeton GitHub
  à granularité fine, *Contents : Read-only* sur `wisal-backend`, `wisal-front` et `wisal-admin`. Sans lui, la CI lit
  ces dépôts publics avec le jeton par défaut du workflow ; à créer seulement si un dépôt repasse en privé.
- **Variable `RUNNER=self-hosted`** (facultative) : la CI tourne sur le serveur (runner auto-hébergé, guide § 19).
- Tant que GitHub Actions est bloqué : CI locale `/home/claude/tools-ci/ci-local.sh wisal-deploy <branche> --publier`
  (mêmes étapes, statut « ci-locale » publié sur le commit).

Contrôles locaux (depuis ce dossier, les 3 dépôts applicatifs clonés à côté) :

```bash
python3 tests/verifier-config.py                       # CONFIG_DOKPLOY_OK
python3 tests/verifier-env-api.py --applis ..          # ENV_API_OK
bash tests/tester-doctor.sh && bash tests/tester-secrets.sh && bash tests/tester-versions.sh
WISAL_APPLIS=.. bash tests/tester-runner.sh            # RUNNER_TEST_OK
shellcheck -x scripts/*.sh dokploy/sauvegarde/*.sh tests/*.sh maps/*.sh secours-caddy/*.sh
```

## Liens

- Guide complet : [docs/09-deploiement.md](docs/09-deploiement.md) — sauvegardes : § 13 et [docs/sauvegardes.md](docs/sauvegardes.md)
- Sécurité du serveur : [docs/securite-serveur.md](docs/securite-serveur.md) ; sécurité applicative : `wisal-backend/docs/securite.md`
- Décisions du projet : `wisal-backend/docs/00-decisions.md`
- Règles pour les contributeurs (humains et IA) : [AGENTS.md](AGENTS.md)

## Tester Wisal en local sur Windows (sans droits administrateur)

Voir [local/LISEZ-MOI.md](local/LISEZ-MOI.md) : double-clic sur `local/Wisal-installer.cmd`, puis `Wisal-demarrer.cmd` → http://localhost:3000 (site), http://localhost:3200 (admin).
En ligne de commande : `local\wisal help` (démarrer, sauvegarder, restaurer, diagnostiquer…). Tests du kit : `tests/tester-kit-local.ps1`.
