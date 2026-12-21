# AGENTS.md — wisal-deploy

Instructions pour toute IA ou tout développeur qui travaille sur ce dépôt. À lire en entier avant de modifier quoi que ce soit.

## Rôle du dépôt
Infrastructure et exploitation de Wisal.ma : Compose Dokploy (production et recette), routage Traefik, images de
service (PostGIS, Caddy statique, sauvegarde restic), scripts serveur et poste, guide de mise en ligne, versions
déployées (`versions.env`, `versions-recette.env`). **Aucun code applicatif** : chaque application (wisal-backend,
wisal-front, wisal-admin) se construit depuis son propre dépôt et son propre Dockerfile. Langue : **français**
(commentaires, messages, docs). Responsable : Marouane. Décisions du projet : `wisal-backend/docs/00-decisions.md`.

## Règles non négociables
- **Jamais de secret** dans le dépôt, un commit, une PR, un ticket ou un chat : uniquement des valeurs FACTICES dans
  `*.exemple` (marquées `FACTICE`/`remplacer`). Les vraies valeurs vont dans l'onglet Environment de Dokploy.
  `tests/verifier-config.py` recherche les formats de clés réels (Resend, Google, GitHub, age).
- **Versions** : ne jamais écrire une branche ou « latest » dans `versions*.env` ; passer par `scripts/versions.sh`.
  Ne jamais committer sur les branches `production` / `recette` des dépôts applicatifs : seul `versions.sh publier`
  les déplace. Aucune version en dur dans `dokploy/docker-compose.yml`.
- **Cohérence avec l'API** : toute variable ajoutée au compose doit exister dans le contrat `env.schema.json` de
  l'API (à la version de `versions.env`) ; toute variable obligatoire de l'API doit être fournie
  (`tests/verifier-env-api.py`). Une nouvelle variable de l'API se livre donc en deux temps : PR backend (contrat
  régénéré), puis ici (compose + `env.exemple` + guide § 8) avec la nouvelle version dans `versions.env`.
- Chaque variable du compose figure dans `dokploy/env.exemple`, `dokploy/recette/env.exemple` et est expliquée dans
  `docs/09-deploiement.md` (contrôlé).
- Durcissement du compose conservé : aucun port publié, `no-new-privileges`, lecture seule et `cap_drop: ALL` pour
  api/worker/statique/sauvegarde, bases sur le réseau interne `backend`.
- Scripts : bash compatible 3.2 pour ce qui tourne sur le poste (macOS), shellcheck sans avertissement, test dans `tests/`.

## Méthode de travail
- **Un seul push par mission** et une seule PR, quand tout est vert en local (minutes GitHub Actions limitées à 2 000/mois).
- **CI locale obligatoire avant fusion** tant qu'Actions est bloqué : `/home/claude/tools-ci/ci-local.sh wisal-deploy <branche> --publier`
  (rejoue `.github/workflows/ci.yml` : verifier-config, verifier-env-api + contrôle négatif, shellcheck, tester-doctor,
  tester-secrets, tester-runner, tester-versions). Fusion sans CI GitHub notée dans `CI-A-REJOUER.md` de l'orchestrateur.
- Toute décision d'exploitation : datée dans le guide (`docs/09-deploiement.md`) et, si elle engage le projet, dans
  `wisal-backend/docs/00-decisions.md`.
- Ce qui ne peut être testé qu'au serveur réel : l'ajouter au § 16 du guide (« Points à vérifier sur le serveur réel »).
