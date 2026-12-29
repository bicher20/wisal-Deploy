# Déploiement de Wisal sur wisal.ma (Dokploy sur netcup)

> **Dépôt `bicher20/wisal-deploy` (21/12/2026)** : toute l'infrastructure (ce guide, le compose, Traefik, les sauvegardes, les scripts) vit dans ce dépôt, séparé du code des 3 applications. Les versions déployées des applications sont notées dans `versions.env` et appliquées par `scripts/versions.sh` (§ 11 et 12). Historique de ces fichiers avant la séparation : dépôt `wisal-backend`, dossier `deploy/` (commit `a13995b`).

> **Décision du 18/12/2026 (Marouane, option B)** : le serveur netcup dédié à Wisal est piloté par **Dokploy**. Pour publier un changement : on pousse sur GitHub, puis on clique sur **Deploy** dans Dokploy. Les clés (Resend, Google, CMI, jetons internes) se saisissent dans l'interface Dokploy, jamais dans le code ni dans un chat.

Ce document a deux parties :
- **Mise en ligne en 10 étapes** (juste en dessous) : la marche à suivre, écrite pour être suivie **sans être spécialiste serveur**. Chaque étape dit qui fait quoi, combien de temps cela prend, quoi cliquer ou copier, et comment la vérifier avec **`wisal-doctor`**.
- **Annexe technique** (sections 1 à 21) : le détail de chaque brique, pour comprendre ou dépanner. Les étapes y renvoient (« § 13.2 »).

Toutes les valeurs montrées sont **factices**. Aucun secret ne doit jamais être écrit dans un e-mail, un chat (y compris avec Claude), un ticket ou un fichier du dépôt.

## Mise en ligne en 10 étapes

**Qui fait quoi.** **Marouane** détient les comptes (netcup, Cloudflare, GitHub, Resend, Google, CMI) : il clique, colle les clés et lance les commandes indiquées. **Claude** a préparé les scripts et la configuration ; il relit les résultats de `wisal-doctor` que Marouane lui colle (ils ne contiennent **aucun secret** : seules la présence et la cohérence des clés sont affichées), explique chaque ✘ et corrige le code si besoin. Claude n'a accès ni au serveur ni aux comptes.

**Déjà essayé pour de vrai, à chaque PR** (job « essais-reels ») : certificats HTTPS avec l'autorité d'essai de Let's Encrypt et les fichiers `dokploy/traefik/*.yml` tels quels (`tests/tester-certificats.sh`) ; antivirus avec l'image, le démarrage et la mémoire du compose (`tests/tester-antivirus.sh`).

**L'outil de vérification.** `scripts/wisal-doctor.sh` contrôle tout ce qui peut l'être et termine par **« WISAL PRÊT »** ou par la liste numérotée des points à corriger, chacun avec sa correction (✔ conforme, ✘ à corriger, ⚠ conseil non bloquant). Deux façons de le lancer :
- **depuis votre ordinateur** (macOS : Terminal ; Windows : « Git Bash », installé avec [Git pour Windows](https://git-scm.com/download/win)) : `bash scripts/wisal-doctor.sh --depuis-mon-poste https://wisal.ma` — DNS, certificats, en-têtes, ports fermés, Cloudflare Access, API ;
- **sur le serveur** (`ssh wisal@IP_DU_SERVEUR`, puis `bash ~/wisal-doctor.sh`) : tout, y compris services, variables, CMI, Google, sauvegardes, système.
Option `--seulement dns,mail,…` pour ne vérifier qu'un groupe. Détail : § 20.

**Avant de commencer** : télécharger le dépôt une fois sur votre ordinateur (GitHub → `bicher20/wisal-deploy` → bouton vert **Code** → **Download ZIP** → décompresser, par ex. dans `Documents/wisal-deploy` ; ou `git clone https://github.com/bicher20/wisal-deploy.git`, nécessaire pour `scripts/versions.sh`, avec [GitHub CLI](https://cli.github.com) connecté par `gh auth login`). Toutes les commandes `bash scripts/…` se lancent depuis ce dossier.

| # | Étape | Qui | Temps |
|---|---|---|---|
| 1 | Générer les secrets | Marouane | 5 min |
| 2 | Créer la clé SSH et commander le serveur netcup | Marouane | 20 min (+ livraison, souvent < 1 h) |
| 3 | Activer le Storage Space (sauvegardes) | Marouane | 10 min |
| 4 | Créer les enregistrements DNS chez Cloudflare | Marouane | 15 min (+ propagation, 5 à 30 min) |
| 5 | Préparer et sécuriser le serveur | Marouane (copier-coller) | 15 min |
| 6 | Installer et verrouiller le panneau Dokploy | Marouane | 30 min |
| 7 | Relier GitHub et créer les 3 services | Marouane | 20 min |
| 8 | Coller les clés | Marouane | 25 min |
| 9 | Premier déploiement et textes légaux | Marouane, Claude relit | 45 min |
| 10 | Sauvegarde initiale et vérification finale | Marouane, Claude relit | 20 min |

### Étape 1 — Générer les secrets

**Qui** : Marouane, sur son ordinateur. **Temps** : 5 minutes.

Les secrets internes (mots de passe de la base, de Redis, jetons de session, mot de passe des sauvegardes…) sont générés **sur votre ordinateur**, jamais envoyés nulle part.

- **macOS / Linux** (Terminal, dans le dossier du dépôt) : `bash scripts/generer-secrets.sh`
- **Windows** : dans « Git Bash », la même commande ; ou dans PowerShell, le bloc du § 21.

Résultat : un fichier `wisal-secrets-AAAA-MM-JJ.env` (lisible par vous seul) avec un **bloc 1** (à coller dans le Compose, étape 8), un **bloc 2** (à coller dans le site) et la liste des clés tierces à obtenir. Le script refuse d'écraser un fichier existant.

1. Faire **2 copies hors ligne** de ce fichier (ex. gestionnaire de mots de passe + clé USB rangée, ou impression sous enveloppe au coffre). Le mot de passe des sauvegardes (`BACKUP_RESTIC_PASSWORD`) est **le seul moyen** de relire les sauvegardes.
2. Garder le fichier sous la main jusqu'à l'étape 8, puis le supprimer de l'ordinateur.

**Vérification** : à l'étape 9, `wisal-doctor` (section « Variables d'environnement ») confirme que chaque secret est présent, assez long, différent des autres et identique entre le Compose et le site — sans jamais afficher de valeur.

### Étape 2 — Créer la clé SSH et commander le serveur netcup

**Qui** : Marouane. **Temps** : 20 minutes, plus la livraison du serveur (e-mail de netcup).

**Clé SSH** (la « clé » qui remplace le mot de passe pour se connecter au serveur ; à faire une seule fois) :
- **Windows** (PowerShell, OpenSSH est intégré à Windows 10 et 11) :
  ```powershell
  ssh-keygen -t ed25519 -C "marouane-wisal"
  Get-Content $env:USERPROFILE\.ssh\id_ed25519.pub | Set-Clipboard
  ```
- **macOS** (Terminal) :
  ```bash
  ssh-keygen -t ed25519 -C "marouane-wisal"
  pbcopy < ~/.ssh/id_ed25519.pub
  ```
Choisir une **phrase de passe** quand elle est demandée (elle protège la clé si l'ordinateur est volé). La seconde ligne copie la **clé publique** (une ligne qui commence par `ssh-ed25519`) : c'est elle, et elle seule, que l'on colle chez netcup. Le fichier `id_ed25519` sans `.pub` est la clé privée : ne jamais la transmettre.

**Commande** (§ 2) :
1. [netcup.com](https://www.netcup.com/en/server/vps) → **VPS 2000 G12.5**, durée **12 mois**, emplacement **Nuremberg** (jamais « No preference »), système **Ubuntu 24.04**.
2. Une fois livré : panneau **SCP** (Server Control Panel) → le serveur → *Media* → *Images* → **Ubuntu 24.04 LTS** → coller la clé publique SSH → installer.
3. SCP → *Firewall* : n'autoriser en entrée que **22/tcp, 80/tcp, 443/tcp et 443/udp**.
4. SCP → *Snapshots* : créer un **instantané** « installation ».
5. Noter l'**adresse IPv4** du serveur : on l'appelle `IP_DU_SERVEUR` dans la suite.

**Vérification** : `ssh root@IP_DU_SERVEUR` ouvre une session sans mot de passe du serveur (seule la phrase de passe de la clé est demandée). `wisal-doctor` prend le relais à partir de l'étape 4.

### Étape 3 — Activer le Storage Space (sauvegardes)

**Qui** : Marouane. **Temps** : 10 minutes.

Le Storage Space est un disque **séparé** du serveur où partent les sauvegardes chiffrées (250 Go, décision du 17/12).
1. Panneau client netcup **CCP** → *Products* → loupe du serveur → onglet **Storage** → **Order storage** → 250 Go.
2. Activer l'**IP principale du serveur** pour le Storage Space dans ce même onglet (sans cela, l'accès est refusé) ([aide netcup](https://helpcenter.netcup.com/en/wiki/server/storagespace-usage)).
3. Noter les **données de connexion NFS** affichées, de la forme `ADRESSE:/CHEMIN` (ex. `46.38.0.1:/voln123a4`).

**Vérification** : à l'étape 5, `bash ~/wisal-doctor.sh --seulement sauvegarde` affiche « ✔ netcup Storage Space monté ».

### Étape 4 — Créer les enregistrements DNS chez Cloudflare

**Qui** : Marouane. **Temps** : 15 minutes, puis 5 à 30 minutes de propagation.

Cloudflare → `wisal.ma` → **DNS** → **Records** → **Add record**, une ligne par nom. **Proxy status : « DNS only » (nuage gris) pour toutes au départ**, TTL Auto :

| Type | Name | Contenu | Proxy | Plus tard |
|---|---|---|---|---|
| A | `@` | IP_DU_SERVEUR | DNS only | — |
| A | `www` | IP_DU_SERVEUR | DNS only | — |
| A | `api` | IP_DU_SERVEUR | DNS only | — |
| A | `admin` | IP_DU_SERVEUR | DNS only | — |
| A | `media` | IP_DU_SERVEUR | DNS only | — |
| A | `tiles` | IP_DU_SERVEUR | DNS only | — |
| A | `deploy` | IP_DU_SERVEUR | DNS only | **Proxied à l'étape 6** (Cloudflare Access) |
| A | `stats` | IP_DU_SERVEUR | DNS only | **Proxied à l'étape 6** (Cloudflare Access : tableau de la mesure d'audience, § 22) |
| CAA | `@` | Flags `0`, Tag « Only allow specific hostnames » (`issue`), CA `letsencrypt.org` | — | — |

Ne pas toucher aux enregistrements **Resend** déjà en place (`resend._domainkey.mail`, `rsend.mail`, `send.mail`, `_dmarc`). Pas d'enregistrement **AAAA** (IPv6) pour l'instant. Les noms de la recette (`test`, `admin-test`, `api-test`, `media-test`, `stats-test`) se créent plus tard (§ 18).

**Vérification** (depuis votre ordinateur, dans le dossier du dépôt) :
```bash
bash scripts/wisal-doctor.sh --depuis-mon-poste https://wisal.ma --ip IP_DU_SERVEUR --seulement dns,mail
```
Attendu : ✔ partout, **sauf** « deploy.wisal.ma n'est pas Proxied » et « stats.wisal.ma n'est pas Proxied » (normal jusqu'à l'étape 6).

### Étape 5 — Préparer et sécuriser le serveur

**Qui** : Marouane (copier-coller). **Temps** : 15 minutes.

Le script `scripts/bootstrap-ubuntu.sh` fait tout le durcissement (utilisateur `wisal`, SSH par clé seulement, pare-feu, fail2ban, mises à jour de sécurité automatiques, Docker), installe Dokploy et monte le Storage Space (§ 4). Depuis votre ordinateur, dans le dossier du dépôt :

```bash
scp scripts/bootstrap-ubuntu.sh root@IP_DU_SERVEUR:/root/
ssh root@IP_DU_SERVEUR
bash /root/bootstrap-ubuntu.sh --dry-run --dokploy --nfs-sauvegardes ADRESSE:/CHEMIN   # montre ce qui sera fait
bash /root/bootstrap-ubuntu.sh --dokploy --nfs-sauvegardes ADRESSE:/CHEMIN             # applique (5 à 10 min)
```
`ADRESSE:/CHEMIN` = les données NFS de l'étape 3. **Sans fermer cette session**, ouvrir un second terminal et vérifier `ssh wisal@IP_DU_SERVEUR`. Puis, depuis votre ordinateur, copier l'outil de vérification sur le serveur :
```bash
scp scripts/wisal-doctor.sh scripts/preparer-api.sh scripts/epingler-umami.sh wisal@IP_DU_SERVEUR:~/
```

**Vérification** (connecté en `wisal`) : `bash ~/wisal-doctor.sh --seulement systeme,sauvegarde` → ✔ pare-feu ufw, fail2ban, mises à jour automatiques, disque, **Storage Space monté** ; le seul ✘ attendu à ce stade est « Aucun Compose Dokploy » (créé à l'étape 7).

### Étape 6 — Installer et verrouiller le panneau Dokploy

**Qui** : Marouane. **Temps** : 30 minutes.

1. **Premier accès par tunnel** (le port 3000 reste fermé au public). Sur votre ordinateur, laisser tourner `ssh -N -L 3000:127.0.0.1:3000 wisal@IP_DU_SERVEUR`, ouvrir **http://localhost:3000** et **créer immédiatement le compte administrateur** (votre e-mail, mot de passe long et unique).
2. **2FA** : Dokploy → *Settings* → *Profile* → **2FA** → scanner le QR code avec l'application d'authentification → ranger les codes de secours (§ 5.2).
3. **Domaine du panneau** : *Web Server* → **Server Domain** `deploy.wisal.ma`, certificat Let's Encrypt → Save. Ouvrir **https://deploy.wisal.ma**, se connecter, puis *Web Server* → **Disable Port 3000**. Le tunnel n'est plus utile.
4. **Fichier de routage** : *Traefik File System* → dossier **dynamic** → nouveau fichier **`wisal.yml`** → coller le contenu de `dokploy/traefik/wisal.yml` → Save (§ 7.4). Les certificats des 6 noms publics arrivent dans la minute.
5. **Cloudflare Access** :
   - Cloudflare → *SSL/TLS* → mode **Full (strict)** ; *SSL/TLS* → *Edge Certificates* → **Always Use HTTPS : Off** (Traefik redirige déjà vers HTTPS ; activé, il casserait le renouvellement des certificats) ;
   - *DNS* → ligne `deploy` → **Proxied** (nuage orange) ;
   - **Zero Trust** (offre Free, jusqu'à 50 utilisateurs) → *Access* → *Applications* → **Add an application** → *Self-hosted* : nom « Panneau Wisal », domaine `deploy.wisal.ma`, politique **Allow** → *Include* → *Emails* : votre adresse (code à usage unique reçu par e-mail) ;
   - seconde application *Self-hosted* « Renouvellement certificat » : domaine `deploy.wisal.ma`, chemin **`.well-known/acme-challenge/`**, politique **Bypass** → *Include* → *Everyone*. Sans elle, Access bloquerait le renouvellement du certificat du panneau (tous les 60 jours).
6. **Fermer le contournement** (seulement une fois https://deploy.wisal.ma ouvert **via** l'écran Cloudflare Access) : *Traefik File System* → `dynamic/dokploy.yml` → au routeur HTTPS du panneau, ajouter `middlewares: [wisal-panneau-cloudflare@file]` → Save. Le panneau n'accepte alors que le trafic venu de Cloudflare. En cas de blocage : § 5.3 (« perte d'accès »).

**Vérification** (depuis votre ordinateur) : `bash scripts/wisal-doctor.sh --depuis-mon-poste https://wisal.ma --seulement dns,acces,ports` → ✔ « Cloudflare Access protège deploy.wisal.ma », « pas joignable en contournant Cloudflare », « renouvellement possible », « aucun port interne joignable ».

### Étape 7 — Relier GitHub et créer les 3 services

**Qui** : Marouane. **Temps** : 20 minutes.

> **D'abord la recette.** Une fois le point 1 ci-dessous fait, installer et essayer `test.wisal.ma` (§ 18), puis revenir ici au point 2 pour la production. L'ordre complet est au § 11.4, parcours A.

1. Dokploy → **Git** → **GitHub** → *Personal Account* → **Create GitHub App** (`Dokploy-Wisal`) → **Install** → **Only select repositories** : `wisal-deploy`, `wisal-front`, `wisal-admin` (§ 6). Créer aussi le **jeton de lecture** `WISAL_GITHUB_TOKEN` (§ 6, 3 minutes).
2. Sur votre ordinateur, dans le dossier `wisal-deploy` (cloné avec git), une fois la recette essayée et votre accord donné (§ 11.2, points 4 et 5) : `bash scripts/versions.sh proposer --depuis-recette`, `bash scripts/versions.sh pr`, fusionner la PR, `git pull`, puis `bash scripts/versions.sh publier` → crée la branche `production` des 3 dépôts sur **exactement les versions essayées en recette** (§ 11). Attendu : `VERSIONS_PUBLIEES`. Garder `--depuis-recette` : sans lui, `proposer` prend le dernier code de `main`, que personne n'a essayé. Ne pas sauter `proposer` : `versions.env` contient encore les versions du 21/12, dont la CI est en échec, et `publier` les refuse. Déjà fait au § 11.4 (parcours A, point 11) ? Passer au point 3.
3. **Projects** → projet `Wisal`, créé avec la recette (sinon **Create Project** `Wisal`), puis dans ce projet (§ 7) :
   - **Compose** `wisal` : dépôt **`wisal-deploy`**, branche `main`, Compose Path `./dokploy/docker-compose.yml`, type Docker Compose, **Autodeploy désactivé**, onglet *Domains* vide ;
   - **Application** `wisal-front` : **App Name exactement `wisal-front`** (effacer le suffixe proposé), dépôt `wisal-front`, branche **`production`**, Build Type **Dockerfile** ; *Domains* vide ;
   - **Application** `wisal-admin` : **App Name exactement `wisal-admin`**, dépôt `wisal-admin`, branche **`production`**, Dockerfile.
4. Pour les deux Applications : *Advanced* → *Swarm Settings* → **Update Config** (texte du § 7.3) et limites mémoire (768 Mo site, 512 Mo admin).

**Vérification** : les 3 services apparaissent dans le projet Wisal ; `bash scripts/versions.sh etat` → `VERSIONS_A_JOUR` ; `wisal-doctor` les contrôle à l'étape 9 (section « Services » : « Application wisal-front : en ligne »).

### Étape 8 — Coller les clés

**Qui** : Marouane. **Temps** : 25 minutes.

1. **Compose `wisal`** → onglet **Environment** : coller le contenu de `dokploy/env.exemple`, puis **en dessous** le **bloc 1** du fichier de secrets (les lignes du bas remplacent les valeurs d'exemple du haut) → Save.
2. Dans ce même onglet, remplacer les clés tierces (où les obtenir : fin du fichier de secrets et § 8.1) :
   - `WISAL_GITHUB_TOKEN` : le jeton de lecture créé à l'étape 7 (§ 6) ;
   - `RESEND_API_KEY` : Resend → *API Keys* → *Create* (permission **Sending access**, domaine `mail.wisal.ma`) ;
   - `RESEND_WEBHOOK_SECRET` : Resend → *Webhooks* → *Add endpoint* `https://api.wisal.ma/api/webhooks/resend`, événements `email.*` → *Signing secret* ;
   - `GOOGLE_CLIENT_ID`, `GOOGLE_MAPS_BROWSER_KEY`, `GOOGLE_PLACES_API_KEY` (et, dans Google Cloud, restriction de la clé serveur à **IP_DU_SERVEUR**) ;
   - `CMI_CLIENT_ID`, `CMI_STORE_KEY` : identifiants de **test** du CMI s'ils sont arrivés (sinon vides : paiement par carte désactivé) ;
   - `BACKUP_ALERT_EMAIL` et `SUPERVISION_ALERT_EMAIL` : votre adresse (de préférence hors `wisal.ma`) ;
   - `BACKUP_PING_URL` : adresse du contrôle externe des sauvegardes, à créer en 5 minutes (§ 13.9).
   `UMAMI_IMAGE` est déjà juste, les `BACKUP_S3_*` restent vides sauf si vous avez un second stockage (§ 13.2).
3. **Application `wisal-front`** → *Environment* : *Build-time Arguments* et variables du § 8.2, avec le **bloc 2** du fichier de secrets (mêmes `API_INTERNAL_TOKEN` et `REVALIDATE_TOKEN` que le Compose).
4. **Application `wisal-admin`** → *Build-time Arguments* du § 8.3.
5. Ranger le fichier de secrets (2 copies hors ligne faites à l'étape 1) puis le **supprimer** de l'ordinateur.

**Vérification** : après le déploiement (étape 9), `bash ~/wisal-doctor.sh --seulement env,cmi,google` → ✔ « Variables obligatoires de l'API présentes », « Secrets internes tous différents », « API_INTERNAL_TOKEN identique dans le Compose et wisal-front », « Clé serveur Google : appel Places (New) réussi ».

### Étape 9 — Premier déploiement et textes légaux

**Qui** : Marouane ; Claude relit la sortie de `wisal-doctor`. **Temps** : 45 minutes (dont 15 à 25 min de construction).

1. **Compose `wisal` → Deploy** (5 à 10 min ; ClamAV met jusqu'à 5 min à démarrer). Suivre l'onglet *Deployments*.
2. **`wisal-admin` → Deploy**, attendre « Done ». Le site vient en dernier (point 5).
3. Compose `wisal` → onglet *Docker* → conteneur `api` → *Terminal* (`sh`) :
   ```sh
   node dist/scripts/seed-legal.js                 # textes légaux FR + AR (v1 validée le 21/12/2026, sans bandeau) → SEED_LEGAL_OK
   node dist/scripts/create-super-admin.js --email prenom@wisal.ma --first Prénom --last Nom --phone 06XXXXXXXX
   node dist/scripts/seed-articles.js              # articles d'Actualités, APRÈS le super admin → SEED_ARTICLES_OK (--brouillon : à relire avant publication)
   ```
   Le mot de passe du super administrateur est demandé dans le terminal ; se connecter ensuite sur https://admin.wisal.ma et **activer la double authentification**.
4. Admin → *CRM → Partenaires* : **saisir les partenaires** (liste préparée au § 11.4, préalable 4). Sans eux, le site ne propose aucun partenaire et aucune demande ne peut être transmise.
5. **`wisal-front` → Deploy**.
6. Ouvrir une fois https://wisal.ma et chaque rubrique (§ 9 point 7) : les pages pré-rendues se remplissent en une minute.

**Vérification** (sur le serveur) : `bash ~/wisal-doctor.sh --sans-restic-check` → tout ✔ sauf la section « Sauvegardes » (« Aucune sauvegarde réussie à ce jour » : c'est l'étape 10). Coller la sortie à Claude en cas de ✘.

### Étape 10 — Sauvegarde initiale et vérification finale

**Qui** : Marouane ; Claude relit. **Temps** : 20 minutes.

1. Compose `wisal` → *Docker* → conteneur `sauvegarde` → *Terminal* → `wisal-sauvegarde --verifier` → attendu « vérification d'intégrité : OK » et « 1 destination(s) externe(s) » (§ 13.3).
2. Sur le serveur : `bash ~/wisal-doctor.sh --email-test votre@adresse` (envoie 2 e-mails de test réels via Resend : les vérifier dans la boîte principale).
3. Depuis votre ordinateur : `bash scripts/wisal-doctor.sh --depuis-mon-poste https://wisal.ma` (le pare-feu netcup ne se voit que de l'extérieur).
4. Panneau netcup SCP → **instantané** « J0 ».
5. Vérifications manuelles restantes du § 10 : SSL Labs (A/A+), carte Google sans erreur dans la console, paiement CMI de test, publication d'une annonce avec photo, dépôt d'un CV (antivirus).

**Vérification** : les deux `wisal-doctor` (serveur et poste) se terminent par **« WISAL PRÊT »**. Wisal est en ligne. Ouvrir au public seulement avec la **sonde externe** du § 14.3 en place. Ensuite : passage du CMI en production (§ 8.6), runner GitHub (§ 19), cases du § 17.

---

# Annexe technique

Sommaire : 1. Architecture · 2. Commander le serveur · 3. DNS Cloudflare · 4. Préparer le serveur · 5. Installer et sécuriser Dokploy · 6. Connecter GitHub · 7. Créer les services · 8. Variables à saisir · 9. Premier déploiement · 10. Vérifications J0 · 11. Publier un changement · 12. Retour arrière · 13. Sauvegardes et restauration · 14. Journaux, supervision, mises à jour · 15. Carte de secours et Photon · 16. Points à vérifier sur le serveur réel · 17. Recette (cases à cocher) · 18. Environnement de recette test.wisal.ma · 19. Runner GitHub Actions sur le serveur · 20. wisal-doctor · 21. Générer les secrets (dont Windows PowerShell) · Annexe A (ancienne voie Caddy)

## 1. Architecture

Dokploy installe sur le serveur un panneau web, **Traefik** (le « portier » HTTPS : il reçoit tout le trafic sur 80/443 et obtient les certificats Let's Encrypt) et Docker Swarm. Wisal y est découpé en **trois services Dokploy**, un par dépôt GitHub :

| Service Dokploy | Type | Dépôt GitHub | Contenu |
|---|---|---|---|
| **wisal** | Compose | `bicher20/wisal-deploy` (fichier `dokploy/docker-compose.yml`) ; l'API et le worker sont construits depuis `bicher20/wisal-backend`, branche `production` | api, worker, PostgreSQL + PostGIS, Redis, OpenFGA, ClamAV, Photon (secours, éteint par défaut), serveur de fichiers `statique` (media + tuiles), `sauvegarde`, `supervision` (sondes et alertes, § 14) |
| **wisal-front** | Application (Dockerfile) | `bicher20/wisal-front`, branche `production` | le site public |
| **wisal-admin** | Application (Dockerfile) | `bicher20/wisal-admin`, branche `production` | le back-office |

**Versions** : chaque application est construite depuis la **branche d'environnement** `production` de son dépôt (`recette` pour test.wisal.ma). Ces branches ne reçoivent jamais de commit : `scripts/versions.sh publier` les place sur les commits notés dans `versions.env` (`versions-recette.env`), fichier commité dans `wisal-deploy`. L'historique Git de ce fichier est donc le registre de tout ce qui a été mis en ligne, et le retour arrière consiste à le remettre dans un état précédent (§ 12).

Le routage public (quel nom va vers quel service, en-têtes de sécurité, liste d'IP de l'admin, limites) est dans **un seul fichier**, `dokploy/traefik/wisal.yml`, copié une fois dans Dokploy (section 7.4). Il remplace l'ancien `Caddyfile`.

| Adresse | Service | Protections |
|---|---|---|
| `https://wisal.ma` | wisal-front | en-têtes de sécurité, **limite de débit par IP** (50 req/s, pointes 150), compression ; `/api/revalidate` refusée depuis Internet (403) |
| `https://www.wisal.ma` | redirection 301 vers `https://wisal.ma` | |
| `https://api.wisal.ma` | api (`wisal-api:4000`) | en-têtes, **envois limités à 110 Mo** (POST/PUT/PATCH), `/api/admin/*` soumis à la liste d'IP facultative |
| `https://admin.wisal.ma` | wisal-admin | en-têtes, **liste d'IP facultative**, `X-Robots-Tag: noindex` |
| `https://media.wisal.ma` | statique (photos publiques uniquement) | en-têtes ; CSP `sandbox` et cache 1 an posés par le serveur statique |
| `https://tiles.wisal.ma` | statique (carte PMTiles) | en-têtes ; CORS limité aux origines Wisal, requêtes Range, jamais compressé |
| `https://deploy.wisal.ma` | panneau Dokploy | sous-domaine dédié, double authentification, option liste d'IP / Cloudflare Access (section 5) |

**Pourquoi trois services et pas un seul Compose ?** Dokploy relie un service à **un** dépôt. Le site et l'admin vivent dans leurs propres dépôts : en faire des « Applications » leur donne chacune un bouton Deploy, un déploiement automatique facultatif à chaque push, un historique et un retour automatique à la version précédente si la nouvelle ne démarre pas (section 7.3). La pile de l'API reste un Compose, car elle a besoin de ce que seul un Compose exprime : réseau interne sans Internet pour les bases, ordre de démarrage, durcissement (`read_only`, `cap_drop`), volumes partagés.

**Pourquoi un fichier Traefik plutôt que l'onglet « Domains » de Dokploy ?** L'onglet Domains ne permet pas d'attacher nos protections (liste d'IP, limite de débit, refus de `/api/revalidate`, limite de taille). Un fichier à notre nom (`wisal.yml`) n'est jamais réécrit par Dokploy (qui gère ses propres fichiers `<appName>.yml` et `middlewares.yml`), se relit dans GitHub comme l'ancien Caddyfile et est vérifié automatiquement (`tests/verifier-config.py`). **Ne saisissez donc aucun domaine dans les onglets « Domains »** des trois services.

**Limites de taille** : Traefik limite les envois vers l'API à 110 Mo, sur les seules méthodes d'écriture — sa mise en tampon s'applique aussi aux réponses et casserait les téléchargements en flux. Pour le site et l'admin, la limite est celle de Next.js (1 Mo par action serveur) : un tampon Traefik y retarderait l'affichage progressif des pages. L'API garde ses propres limites (`express.json` 200 ko, fichiers bornés un par un par multer).

**Réseaux** : PostgreSQL, Redis et OpenFGA sont sur un réseau Docker **interne** (sans Internet, invisible de Traefik) ; seuls l'API, le worker et la sauvegarde y accèdent. Le site et l'admin joignent l'API par le réseau de Dokploy (`http://wisal-api:4000`). Aucun port n'est publié, sauf ceux de Traefik (80/443).

**Autorisations (OpenFGA)** : à **chaque démarrage**, l'API publie automatiquement le modèle d'autorisation du dépôt (`authz/model.json`) s'il a changé, puis démarre avec cette version (script `scripts/authz-sync.ts`, idempotent ; le worker retrouve la même version). Il n'y a **plus rien à recopier** après une mise à jour qui touche aux droits (ce qui provoquait « Accès refusé » dans l'admin).

**Adresse IP des visiteurs** : Traefik est le seul proxy devant l'API (`TRUST_PROXY_HOPS=1`, imposé par le compose). Les rendus serveur du site s'identifient par le jeton `API_INTERNAL_TOKEN` et ne comptent pas dans la limite globale de l'API.

### Vidéos de la médiathèque (ffmpeg)
L'image de l'API (Dockerfile) installe **ffmpeg** : les vidéos courtes envoyées dans Contenus > Médiathèque y sont compressées
(MP4 H.264, 30 s et 20 Mo au plus, sans son, affiche WebP). Rien à installer sur le serveur. Le dossier temporaire de l'API
(`tmpfs /tmp`) est porté à 256 Mo pour contenir le fichier reçu et sa version compressée ; la mémoire n'est prise que pendant un envoi.
Vérification après déploiement : `docker compose exec api ffmpeg -version`.

### PDF (qpdf) et stockage léger
L'image de l'API installe aussi **qpdf** (paquet Debian officiel, Apache 2.0) : les PDF envoyés (CV, data room, devis,
pièces de financement) sont optimisés sans perte de lisibilité (photos internes réduites, flux recompressés, linéarisés) ;
un PDF signé ou chiffré n'est jamais modifié. Ghostscript n'est **pas** installé (failles fréquentes sur des fichiers
hostiles, licence AGPL) : voir `wisal-backend/docs/rubriques/stockage.md`. Vérification : `docker compose exec api qpdf --version`.
Réglages (qualité, tailles maximales, durées de conservation) : admin → Paramètres → **Stockage**, qui affiche aussi l'espace occupé par rubrique.
Après la première mise en production de cette version, reprendre une fois les fichiers existants (idempotent, simulation sans `--appliquer`) :
`docker compose exec api node dist/scripts/stockage-reprise.js --appliquer`.

### Cache des images du site
Le site (`wisal-front`) calcule les tailles d'écran des photos à la demande et les garde dans son cache disque
(`.next/cache/images`), plafonné à **2 Go** (`images.maximumDiskCacheSize`, `next.config.ts`) ; sans ce plafond, Next.js
s'autorise jusqu'à 50 % de l'espace libre du serveur. Les images les moins demandées sont effacées d'abord ; rien à faire.

## 2. Commander le serveur netcup

> Décision du 17/12/2026 : **netcup GmbH** (Allemagne), serveur **dédié à Wisal** (séparé d'allmedicaldental). Le domaine wisal.ma reste chez Capconnect ; son DNS est chez Cloudflare (décision du 18/12 11:55).

| Offre (relevé du 17/12/2026, 12 mois, HT/mois) | vCPU | RAM | Disque | € HT |
|---|---|---|---|---|
| VPS 1000 G12.5 | 4 | 8 Go | 128 Go | 14,50 |
| **VPS 2000 G12.5 (choisi)** | 8 | 16 Go | 256 Go | 26,92 |

Source : [netcup — VPS](https://www.netcup.com/en/server/vps). Dokploy demande au minimum 2 Go de RAM et 30 Go de disque ([installation Dokploy](https://docs.dokploy.com/docs/core/installation)) ; la pile Wisal (ClamAV ~2,5 Go en pointe, PostgreSQL, construction des images du site et de l'admin sur le serveur) tient largement dans 16 Go.

1. Commander le **VPS 2000 G12.5**, 12 mois, emplacement **Nuremberg** (Allemagne, UE). Ne jamais choisir « No preference » : l'emplacement ne se change plus après la commande et sert à la déclaration CNDP. Éviter Manassas (États-Unis) et Singapour. Réseau : **IPv4 + IPv6**.
2. Panneau netcup **SCP** → *Media* → *Images* : installer **Ubuntu 24.04 LTS** et **déposer votre clé SSH publique** (pas de mot de passe root). Si vous n'avez pas de clé : sur votre ordinateur, `ssh-keygen -t ed25519` (avec une phrase de passe), puis copier le contenu du fichier `~/.ssh/id_ed25519.pub`.
3. SCP → *Firewall* : n'autoriser en entrée que **22/tcp, 80/tcp, 443/tcp et 443/udp**. C'est ce pare-feu réseau qui garde le port 3000 du panneau fermé (Docker contourne le pare-feu interne ufw pour les ports qu'il publie).
4. SCP : faire un **instantané** (snapshot) juste après l'installation.
5. Noter l'**adresse IPv4** du serveur (appelée `IP_DU_SERVEUR` ci-dessous).

> **CNDP** : les données sont hébergées en Allemagne (UE) chez netcup GmbH. Le client déclare ce transfert hors du Maroc (loi 09-08) ; à faire confirmer par son conseil.

✅ `ssh root@IP_DU_SERVEUR` ouvre une session sans demander de mot de passe.

## 3. DNS chez Cloudflare (à créer AVANT d'installer les domaines)

Cloudflare → wisal.ma → *DNS* → *Records* → *Add record*. **Proxy status : « DNS only » (nuage gris) pour toutes ces lignes au départ** : Traefik obtient lui-même les certificats Let's Encrypt et voit la vraie adresse IP des visiteurs (limite de débit, liste d'IP de l'admin). TTL : Auto.

| Type | Name | Content | Proxy |
|---|---|---|---|
| A | `@` | IP_DU_SERVEUR | DNS only |
| A | `www` | IP_DU_SERVEUR | DNS only |
| A | `api` | IP_DU_SERVEUR | DNS only |
| A | `admin` | IP_DU_SERVEUR | DNS only |
| A | `media` | IP_DU_SERVEUR | DNS only |
| A | `tiles` | IP_DU_SERVEUR | DNS only |
| A | `deploy` | IP_DU_SERVEUR | DNS only, puis **Proxied** une fois le panneau en HTTPS (Cloudflare Access, étape 6 du guide et 5.4) |
| CAA | `@` | flags `0`, tag `issue`, value `letsencrypt.org` | — |

Les enregistrements **Resend** (`resend._domainkey.mail`, `rsend.mail`, `send.mail`, `_dmarc`) sont en place depuis le 18/12 : ne pas y toucher. Pas d'enregistrement AAAA au départ (une IPv6 mal configurée fait échouer les certificats) ; on les ajoutera après vérification.

Vérifier depuis votre ordinateur : `nslookup api.wisal.ma 1.1.1.1` doit afficher IP_DU_SERVEUR.

✅ Les 7 noms répondent avec l'IP du serveur. **Ne pas faire la section 7.4 avant** : un nom routé avant que son DNS pointe vers le serveur n'obtient pas de certificat ([Dokploy — Domains & Traefik](https://docs.dokploy.com/docs/core/troubleshooting/domains)).

## 4. Préparer le serveur (durcissement)

Le script **`scripts/bootstrap-ubuntu.sh`** (idempotent : on peut le relancer) fait tout le durcissement puis installe Dokploy :

- utilisateur `wisal` (sudo, clé SSH reprise de root) ; SSH **par clé uniquement**, root interdit, 3 essais, seules les redirections locales permises (tunnel du panneau) ;
- pare-feu **ufw** : 22, 80, 443 (+ 443/udp pour HTTP/3) ; **le port 3000 n'est pas ouvert** ;
- **fail2ban** (SSH, et récidivistes bannis une semaine) ; **mises à jour de sécurité automatiques** (unattended-upgrades) ;
- Docker Engine depuis le dépôt officiel Docker ; swap 4 Go ; journaux limités ; dossiers `/srv/wisal/maps` (carte) et `/srv/wisal/externe` (sauvegardes) ;
- avec `--dokploy` : installation **officielle** de Dokploy (`curl -sSL https://dokploy.com/install.sh | sh`, [documentation](https://docs.dokploy.com/docs/core/installation)) ; le script est d'abord téléchargé dans `/root/dokploy-install.sh` (lisible) puis exécuté ;
- avec `--nfs-sauvegardes ADRESSE:/chemin` : montage de netcup **Storage Space** pour les sauvegardes (section 13.2), en NFSv3 `nolock` comme le recommande netcup.

Depuis votre ordinateur, dans le dossier du dépôt wisal-deploy :

```bash
scp scripts/bootstrap-ubuntu.sh root@IP_DU_SERVEUR:/root/
ssh root@IP_DU_SERVEUR
bash /root/bootstrap-ubuntu.sh --dry-run --dokploy     # affiche ce qui serait fait, sans rien changer
bash /root/bootstrap-ubuntu.sh --dokploy               # applique (5 à 10 minutes)
```

**Sans fermer cette session root**, ouvrir un second terminal et vérifier : `ssh wisal@IP_DU_SERVEUR`. Si cela échoue, corriger depuis la session root encore ouverte (ou la console du SCP netcup).

✅ `ssh wisal@IP_DU_SERVEUR` fonctionne ; `ssh root@IP_DU_SERVEUR` est refusé ; `sudo ufw status` montre 22, 80, 443.

## 5. Installer et sécuriser le panneau Dokploy

Oui, le panneau a **son propre sous-domaine** (`deploy.wisal.ma`) : c'est la condition pour fermer le port 3000 et le servir uniquement en HTTPS.

### 5.1 Premier accès par tunnel SSH (le port 3000 reste fermé au public)

Sur votre ordinateur, laisser tourner :

```bash
ssh -N -L 3000:127.0.0.1:3000 wisal@IP_DU_SERVEUR
```

puis ouvrir **http://localhost:3000**. **Créer immédiatement le compte administrateur** (le premier compte créé devient propriétaire du panneau) : adresse e-mail de Marouane, mot de passe long et unique (gestionnaire de mots de passe).

### 5.2 Double authentification (obligatoire)

Dokploy → **Settings → Profile** → section **2FA** → activer, scanner le QR code avec une application d'authentification, confirmer avec un code, puis **ranger les codes de secours** hors du serveur ([Dokploy — Account Security](https://docs.dokploy.com/docs/core/account-security)). Recommandé en plus : une **passkey** (Touch ID, Windows Hello, clé de sécurité). Dokploy n'impose pas la 2FA à tous : chaque membre ajouté doit l'activer lui-même ; ne donner le rôle Admin qu'à Marouane.

### 5.3 Domaine du panneau et fermeture du port 3000

1. Dokploy → **Web Server** → **Server Domain** : `deploy.wisal.ma`, e-mail Let's Encrypt (une adresse lue régulièrement), certificat **Let's Encrypt** → Save. (Le DNS `deploy` doit déjà pointer vers le serveur, section 3.)
2. Ouvrir **https://deploy.wisal.ma** et se connecter (avec la 2FA).
3. **Seulement une fois connecté par https://deploy.wisal.ma** : Web Server → **Disable Port 3000** ([Dokploy — Installation](https://docs.dokploy.com/docs/core/installation), [Web Server](https://docs.dokploy.com/docs/core/web-server)). Le tunnel SSH n'est plus nécessaire.

En cas de perte d'accès (domaine du panneau cassé) : `ssh wisal@IP_DU_SERVEUR`, republier le port avec
`sudo docker service update --publish-add "published=3000,target=3000,mode=host" dokploy`
(inverse de la commande documentée `--publish-rm "published=3000,target=3000,mode=host"`), puis revenir par le tunnel 5.1.

### 5.4 Restreindre l'accès au panneau (choisir une option)

- **Option A — adresse IP fixe** (bureau) : dans *Traefik File System* (section 7.4), fichier `dynamic/wisal.yml`, dupliquer le middleware `wisal-admin-ip` sous le nom `wisal-panneau-ip` avec vos adresses ; puis dans `dynamic/dokploy.yml`, ajouter `middlewares: [wisal-panneau-ip@file]` au routeur HTTPS du panneau. ⚠️ Dokploy peut réécrire `dokploy.yml` si l'on change le domaine du panneau : revérifier après un tel changement.
- **Option B — Cloudflare Access** (si l'IP change souvent) : passer **uniquement** l'enregistrement `deploy` en « Proxied » (nuage orange) ; Cloudflare → SSL/TLS → **Full (strict)** (sans effet sur les enregistrements « DNS only ») ; Cloudflare **Zero Trust → Access → Applications → Self-hosted** : domaine `deploy.wisal.ma`, politique « Allow » limitée à l'e-mail de Marouane (code à usage unique par e-mail). Pour qu'on ne puisse pas contourner Access en visant directement l'IP du serveur, ajouter au routeur du panneau (dans `dokploy.yml`, comme l'option A) le middleware prêt à l'emploi **`wisal-panneau-cloudflare@file`** (plages IP officielles de Cloudflare). Créer aussi une application Access **Bypass** (Include : Everyone) pour le chemin `deploy.wisal.ma/.well-known/acme-challenge/` : sinon Access bloque le renouvellement Let's Encrypt du panneau (vérifié par `wisal-doctor`, groupe `acces`). Cloudflare → SSL/TLS → Edge Certificates → **Always Use HTTPS : Off** pour la même raison. Si le déploiement automatique sur push est activé un jour, créer une autre application « Bypass » pour le chemin `deploy.wisal.ma/api/deploy` (appels de GitHub).
- **Socle dans tous les cas** : 2FA, port 3000 fermé, mises à jour de Dokploy (section 14).

✅ https://deploy.wisal.ma demande mot de passe + code 2FA ; `http://IP_DU_SERVEUR:3000` ne répond pas depuis l'extérieur.

## 6. Connecter GitHub

Dokploy → **Git** → **GitHub** → type de compte **Personal Account** (les dépôts sont sous `bicher20`) → **Create GitHub App** (nom par ex. `Dokploy-Wisal`) → **Install** → **Only select repositories** : `wisal-deploy`, `wisal-front`, `wisal-admin` → **Install & Authorize** ([Dokploy — GitHub](https://docs.dokploy.com/docs/core/github)). Dokploy clone alors ces dépôts privés sans clé à gérer.

**Jeton de lecture `WISAL_GITHUB_TOKEN`** (le Compose construit l'API directement depuis `wisal-backend`) : GitHub → photo de profil → *Settings* → *Developer settings* → *Personal access tokens* → **Fine-grained tokens** → *Generate new token* : nom `wisal-lecture-backend`, expiration **1 an** (noter la date dans l'agenda), *Repository access* → **Only select repositories** → `wisal-backend`, *Permissions* → *Repository permissions* → **Contents : Read-only** (rien d'autre) → *Generate*. Coller la valeur (`github_pat_…`) **directement** dans Dokploy → Compose `wisal` → Environment → `WISAL_GITHUB_TOKEN` (étape 8), jamais ailleurs. Elle n'est utilisée que pendant la construction (secret BuildKit `GIT_AUTH_TOKEN`) : elle n'entre ni dans l'image ni dans l'environnement des conteneurs. À l'expiration : en créer un nouveau, le remplacer dans Dokploy, Deploy. Le même jeton, avec en plus `wisal-front` et `wisal-admin` en lecture, sert au secret de dépôt `WISAL_LECTURE_DEPOTS` de la CI de `wisal-deploy` (README du dépôt).

✅ Les trois dépôts apparaissent dans la liste lors de la création d'un service.

## 7. Créer les services

Dokploy → **Projects** → **Create Project** : nom `Wisal`. Un seul projet pour la production et la recette : il existe déjà si la recette a été installée d'abord (§ 18).

### 7.1 Compose « wisal » (API et données)

*Create Service* → **Compose** → nom `wisal` → onglet **General** :
- Provider **GitHub**, dépôt **`wisal-deploy`**, branche `main` ;
- **Compose Path** : `./dokploy/docker-compose.yml` ; type **Docker Compose** (pas Stack) ;
- l'API et le worker sont construits depuis `https://github.com/bicher20/wisal-backend.git#production` (lu avec `WISAL_GITHUB_TOKEN`) : rien d'autre à régler ;
- **Autodeploy : désactivé** (on déploie en cliquant, après la CI verte) ;
- onglet **Advanced** : ne **pas** activer *Isolated Deployment* ; onglet **Domains** : **vide**.

### 7.2 Application « wisal-front » (site)

*Create Service* → **Application** → nom `wisal-front`, **App Name : `wisal-front` exactement** (effacer le suffixe aléatoire proposé : c'est le nom que Traefik et le worker utilisent).
- General : Provider GitHub, dépôt `wisal-front`, branche **`production`** (jamais `main` : c'est `versions.env` qui décide de la version, § 11) ; **Build Type : Dockerfile**, Dockerfile Path `Dockerfile`, Docker Context Path `.` ; Autodeploy : désactivé (activable plus tard).
- Environment → **Build-time Arguments** et **Environment** : section 8.2.
- Domains : **vide**.

### 7.3 Application « wisal-admin » (back-office)

Comme 7.2 avec le dépôt `wisal-admin`, **App Name : `wisal-admin` exactement**, variables de la section 8.3.

**Pour les deux applications** — Advanced → *Cluster Settings* → *Swarm Settings* → **Update Config**, coller :

```json
{ "Parallelism": 1, "Delay": 10000000000, "FailureAction": "rollback", "Monitor": 60000000000, "Order": "start-first" }
```

Effet : la nouvelle version démarre **avant** l'arrêt de l'ancienne (pas de coupure), et si elle ne devient pas « healthy » (sonde `/connexion` déjà inscrite dans les images), Docker revient seul à la version précédente ([Dokploy — Rollbacks](https://docs.dokploy.com/docs/core/applications/rollbacks), [Advanced](https://docs.dokploy.com/docs/core/applications/advanced)). Advanced → *Resources* : Memory Limit `805306368` (768 Mo) pour le site, `536870912` (512 Mo) pour l'admin (Dokploy attend des octets).

### 7.4 Fichier de routage Traefik

Dokploy → **Traefik File System** (`/dashboard/traefik`) → dossier **dynamic** → nouveau fichier **`wisal.yml`** → coller le contenu de [`dokploy/traefik/wisal.yml`](../dokploy/traefik/wisal.yml) (bouton « Raw » sur GitHub, tout sélectionner) → **Save**. Traefik le relit seul. À refaire **à chaque modification** de ce fichier dans le dépôt (rare : changement d'IP autorisées, nouveau sous-domaine).

Liste d'IP de l'admin (facultative) : dans ce fichier, middleware `wisal-admin-ip`, remplacer `"0.0.0.0/0"` et `"::/0"` par vos adresses (ex. `"196.200.1.2/32"`). S'applique à `admin.wisal.ma` **et** à `/api/admin/*` ; les autres reçoivent **403**.

✅ (après le premier déploiement, section 9) `https://wisal.ma` affiche le site avec un cadenas valide.

## 8. Variables à saisir

Règles : chaque **secret** se génère sur votre ordinateur, **un différent par variable** — le plus simple : `bash scripts/generer-secrets.sh` (§ 21), qui les produit tous (64 caractères hexadécimaux, équivalent de `openssl rand -hex 32`) — et se colle directement dans Dokploy (jamais dans un e-mail, un chat, un ticket ou un fichier du dépôt). Modèle complet à copier-coller, avec des valeurs factices à remplacer : [`dokploy/env.exemple`](../dokploy/env.exemple). Après toute modification d'une variable : **Deploy** du service concerné.

### 8.1 Compose « wisal » → onglet Environment

| Variable | Rôle | Où l'obtenir | Exemple factice |
|---|---|---|---|
| `WISAL_DOMAIN` | domaine principal (adresses de l'API, du site, des médias) | fixe | `wisal.ma` |
| `WISAL_BRANCHE_APPLIS` | branche d'environnement de `wisal-backend` construite par le Compose | `production` (recette : `recette`) | `production` |
| `WISAL_GITHUB_TOKEN` | lecture du dépôt privé `wisal-backend` pendant la construction (jamais dans les conteneurs) | jeton à granularité fine, *Contents : Read-only* sur `wisal-backend` (§ 6) | `github_pat_FACTICE…` |
| `POSTGRES_PASSWORD` | mot de passe de la base | `openssl rand -hex 32` | `3f9a…` (64 car.) |
| `REDIS_PASSWORD` | mot de passe de Redis (files de tâches) | `openssl rand -hex 32` | `b81c…` |
| `OPENFGA_PRESHARED_KEY` | clé entre l'API et le moteur d'autorisations | `openssl rand -hex 32` | `0d4e…` |
| `JWT_SECRET` | signature des sessions (le changer déconnecte tout le monde) | `openssl rand -hex 32` | `9a7b…` |
| `TOKEN_PEPPER` | hachage des codes et des sessions (**ne jamais changer**, sauf fuite : invalide aussi la 2FA de l'équipe) | `openssl rand -hex 32` | `51e2…` |
| `API_INTERNAL_TOKEN` | jeton site ↔ API (rendus serveur hors limite de débit) — **même valeur dans wisal-front** | `openssl rand -hex 32` | `c3d0…` |
| `REVALIDATE_TOKEN` | jeton de rafraîchissement du site après publication — **même valeur dans wisal-front** | `openssl rand -hex 32` | `77aa…` |
| `OPENFGA_STORE_ID` | **à laisser vide** : le store d'autorisations « wisal » est trouvé ou créé automatiquement. Ne sert qu'à forcer un store précis (cas exceptionnel) | — | vide |
| `RESEND_API_KEY` | envoi des e-mails | Resend → *API Keys* → *Create* : permission **Sending access**, domaine `mail.wisal.ma` | `re_FACTICE…` |
| `EMAIL_FROM` | expéditeur | fixe | `Wisal <noreply@mail.wisal.ma>` |
| `RESEND_WEBHOOK_SECRET` | signature des retours Resend (délivré, rejeté, plainte → journal des e-mails et liste de suppression) ; vide = webhook refusé | Resend → *Webhooks* → *Add endpoint* : URL `https://api.wisal.ma/api/webhooks/resend`, événements `email.*` (au moins sent, delivered, delivery_delayed, bounced, complained, failed) → copier le *Signing secret* (`whsec_…`) et le saisir **dans Dokploy uniquement, jamais dans le dépôt** | `whsec_FACTICE…` |
| `EMAIL_ASSETS_URL` | adresse publique du logo des e-mails ; vide = `https://api.wisal.ma/email-assets` (servi par l'API). Si elle ne répond pas, le logo part en pièce jointe en ligne | fixe ; laisser vide sauf CDN dédié | vide |
| `EMAIL_RATE_PER_SECOND` | e-mails par seconde remis à Resend, de 1 à 10 ; vide = 5. Au-delà de 5, les pointes peuvent dépasser la limite de Resend (10) : l'envoi est alors repris quelques secondes plus tard, sans perte | fixe ; laisser vide |
| `GOOGLE_CLIENT_ID` | bouton « Continuer avec Google » (public, pas un secret) | Google Cloud → Identifiants → client OAuth « Web » | `000000-factice.apps.googleusercontent.com` |
| `GOOGLE_MAPS_BROWSER_KEY` | carte Google dans le navigateur | Google Cloud → clé « Wisal - navigateur (Maps JS) » ; vide = carte Wisal | `AIza…FACTICE` |
| `GOOGLE_MAPS_MAP_ID` | style de carte Google (facultatif) | Google Cloud → Map Management | vide |
| `GOOGLE_PLACES_API_KEY` | autocomplétion d'adresses (côté serveur) | clé « Wisal - serveur (Places, Geocoding) » ; **ajouter la restriction IP = IP_DU_SERVEUR** | `AIza…FACTICE` |
| `GOOGLE_GEOCODING_ENABLED` | géocodage Google côté serveur | `true` si l'API Geocoding est activée sur la clé serveur | `false` |
| `TILES_PUBLIC_URL` | carte de secours hébergée | `https://tiles.wisal.ma/current.pmtiles` une fois la carte construite (section 15), sinon vide | vide |
| `CMI_ENABLED` | interrupteur du paiement par carte | `true` seulement quand la documentation et les essais du CMI ont prouvé l'origine de ses rappels. Le couper refuse aussi les rappels des paiements en cours | `false` |
| `CMI_TEST_AUTORISE` | mode test avec un vrai serveur | `true` en recette, jamais en production | `false` |
| `CMI_CLIENT_ID`, `CMI_STORE_KEY` | paiement par carte | contrat CMI du client (espace marchand) ; vides = paiement par carte désactivé | vides |
| `CMI_GATEWAY_URL` | passerelle CMI | test : `https://testpayment.cmi.co.ma/fim/est3Dgate` ; production : URL fournie par le CMI (allmedicaldental.ma utilise `https://attijari-payment.cmi.co.ma/fim/est3Dgate`, banque Attijariwafa) | (test) |
| `CMI_TEST_MODE` | mode test | `true` jusqu'à la validation par le CMI | `true` |
| `CMI_CALLBACK_RESPONSE` | réponse au rappel du CMI | `POSTAUTH` ou `APPROVED` selon le contrat | `POSTAUTH` |
| `UMAMI_DB_PASSWORD` | mot de passe du rôle PostgreSQL `umami` (base dédiée `umami` de la mesure d'audience, aucun accès aux autres bases) | `scripts/generer-secrets.sh` | `5e0c…` (64 car.) |
| `UMAMI_APP_SECRET` | secret d'Umami (signature de ses sessions et du sel des visites) | `scripts/generer-secrets.sh` | `a2f7…` |
| `UMAMI_ADMIN_PASSWORD` | mot de passe du compte `admin` d'Umami (posé automatiquement par le service `umami-admin`) ; l'API s'en sert pour lire les chiffres de l'écran Statistiques ; connexion de l'équipe à `https://stats.wisal.ma` | `scripts/generer-secrets.sh` | `6b19…` |
| `UMAMI_IMAGE` | image d'Umami **épinglée par empreinte** (valeur publique déjà juste dans `env.exemple`) | à ne changer que pour une mise à jour (§ 22.2) | `ghcr.io/umami-software/umami:3.5.1@sha256:…` |
| `UMAMI_API_KEY` | facultatif : clé d'API Umami à la place du compte `admin` pour la lecture | Umami → Réglages → Clés d'API | vide |
| `UMAMI_WEBSITE_ID` | facultatif : identifiant du site dans Umami (vide = trouvé ou créé par domaine) | Umami → Sites → wisal.ma | vide |
| `UMAMI_DASHBOARD_URL` | facultatif : lien « Tableau Umami » de l'admin | défaut `https://stats.<domaine>` | (absente) |
| `UMAMI_SALT_ROTATION` | facultatif : renouvellement du sel des identifiants de visite (`month` par défaut ; `day` = plus discret, visiteurs uniques moins précis) | décision juridique | (absente) |
| `GOOGLE_SEARCH_CONSOLE_CREDENTIALS` | clé JSON du compte de service Google Search Console (onglet Référencement, lecture seule) ; vide = onglet « non connecté » | § 22.3 ; coller le JSON (une ligne) ou son encodage base64, **jamais dans le dépôt ni un chat** | vide |
| `DATABASE_TIMEOUT_MS` | délai maximal d'une connexion et d'une requête de l'API à PostgreSQL (ms, de 1000 à 120000) ; au-delà, réponse 503. Le worker et les migrations ne sont pas bornés | facultatif ; une API antérieure à cette variable l'ignore | `10000` |
| `VISUELS_FOURNISSEUR` | studio visuel de l'admin : `sdcpp` (serveur stable-diffusion.cpp séparé), `openai` (API d'images, payante) ou `factice` (aplats de test, **jamais en production**) ; aucun service de génération dans ce compose | défaut sûr `sdcpp` sans `SDCPP_URL` : studio « indisponible » | (absente) |
| `VISUELS_FACTICE_AUTORISE` | `true` autorise `factice` malgré `NODE_ENV=production` (recette, essais seulement ; API ≥ PR backend #61) | | `false` |
| `VISUELS_DELAI_MS` | délai maximal d'un appel au fournisseur (ms), 2 essais | sur CPU, stable-diffusion.cpp peut dépasser 120 s par image : mesurer avant de choisir | `120000` |
| `SDCPP_URL` / `SDCPP_API_KEY` / `SDCPP_MODELE` | serveur stable-diffusion.cpp (réseau interne, jamais public), sa clé (en-tête `Authorization: Bearer`, option `--api-key` de `sd-server`) et le nom du modèle consigné avec chaque image | serveur à installer hors de ce compose | vides |
| `OPENAI_API_KEY` / `VISUELS_OPENAI_MODELE` | API d'images OpenAI (côté serveur seulement) et modèle ; le coût par image doit être saisi dans l'admin (réglage `visuels.budget`), sinon toute génération est refusée | compte OpenAI, **jamais dans le dépôt ni un chat** | vides |
| `BACKUP_RESTIC_PASSWORD` | mot de passe du dépôt de sauvegardes (chiffrement) | généré par Marouane (section 13.1), **2 copies hors ligne** ; 24 caractères au moins | `FACTICE_…` (refusé) |
| `BACKUP_TIME_UTC` | heure de la sauvegarde (UTC) | | `03:30` |
| `BACKUP_KEEP_DAILY` / `BACKUP_KEEP_WEEKLY` / `BACKUP_KEEP_MONTHLY` | rotation GFS : sauvegardes quotidiennes, hebdomadaires, mensuelles gardées | | `7` / `4` / `6` |
| `BACKUP_CHECK_WEEKDAY`, `BACKUP_CHECK_SUBSET`, `BACKUP_SAMPLE_FILES` | vérification d'intégrité : jour (1 = lundi … 7 = dimanche), part des données relue, fichiers restaurés pour test | | `7`, `5%`, `20` |
| `BACKUP_RETENTION_DAYS` / `BACKUP_REMOTE_RETENTION_DAYS` | ancien format age seulement : jours avant effacement des anciennes archives sur le serveur / à l'extérieur (13.8) | | `14` / `60` |
| `BACKUP_ALERT_EMAIL` | destinataire des alertes d'échec de sauvegarde ; vide = aucune alerte (✘ de `wisal-doctor` en production) | adresse de Marouane | vide |
| `BACKUP_PING_URL` | adresse `https://` d'un contrôle externe, appelée après chaque sauvegarde réussie ; ce service prévient si elle se tait (§ 13.9). Transmise au seul service `sauvegarde`, jamais écrite dans le journal | service gratuit, § 13.9 | vide |
| `SUPERVISION_ALERT_EMAIL` | destinataire(s) des alertes de la supervision (site, API, admin ou médias injoignables, lents ou certificat proche de l'échéance), séparés par des virgules ; envoi par le SMTP de Resend avec `RESEND_API_KEY` et l'expéditeur `EMAIL_FROM` ; **vide = aucune alerte** (recette) | adresse de Marouane, de préférence une boîte **hors** `wisal.ma` (§ 14) | vide |
| `BACKUP_S3_ENDPOINT`, `BACKUP_S3_REGION`, `BACKUP_S3_BUCKET`, `BACKUP_S3_PREFIX`, `BACKUP_S3_ACCESS_KEY`, `BACKUP_S3_SECRET_KEY` | stockage externe S3 compatible | console du fournisseur choisi (section 13.2) ; clé limitée à ce seul bucket | `https://s3.exemple-fournisseur.eu`, `wisal-sauvegardes`… |
| `EMAIL_REDIRECT_TO` | **recette seulement** : tous les e-mails vers cette adresse (objet « [Recette → destinataire d'origine] ») ; **vide en production** (`wisal-doctor` le signale sinon) | votre adresse (§ 18) | vide |
| `DEMO_DATA_ALLOWED` | **recette seulement** : autorise `seed-demo-client` (toujours refusé sur l'adresse wisal.ma) | `true` en recette | `false` |
| `WISAL_SUFFIXE`, `WEB_URL`, `ADMIN_URL`, `API_PUBLIC_URL`, `MEDIA_PUBLIC_URL` | **recette seulement** : suffixe `-test` des images et alias réseau, adresses publiques à un seul niveau ; en production, ne pas les saisir (adresses déduites de `WISAL_DOMAIN`) | `dokploy/recette/env.exemple` | (absentes) |
| `COMPOSE_PROFILES` | démarre Photon (adresses de secours) | `secours`, une fois l'index importé (section 15) ; absente sinon | (absente) |
| `GEOCODER_PROVIDER`, `GEOCODER_LANGUAGES`, `PHOTON_VERSION`, `PHOTON_JAVA_OPTS`, `PHOTON_MEMORY_LIMIT` | réglages Photon | valeurs de `env.exemple` | |

Imposées par le compose (ne pas saisir) : `NODE_ENV=production`, `DATABASE_URL`, `REDIS_URL`, `OPENFGA_API_URL`, `OPENFGA_MODEL_ID` (calculé au démarrage), `WEB_URL`, `ADMIN_URL`, `API_PUBLIC_URL`, `MEDIA_PUBLIC_URL`, `CLAMAV_HOST`, `STORAGE_*`, `TRUST_PROXY_HOPS=1`, `SITE_REVALIDATE_URL=http://wisal-front:3000/api/revalidate`, `BACKUP_STATUS_FILE=/sauvegardes/.derniere-reussite` (worker seulement : fichier témoin de la dernière sauvegarde réussie, volume `sauvegardes` monté en lecture seule, lu par l'automatisation « Contrôle des sauvegardes »), `SUPERVISION_URL_SITE`, `SUPERVISION_URL_API`, `SUPERVISION_URL_ADMIN`, `SUPERVISION_URL_MEDIA`, `SUPERVISION_EMAIL_FROM` (service `supervision` seulement : adresses sondées, recopiées de `WEB_URL`… ou déduites de `WISAL_DOMAIN`, et expéditeur = `EMAIL_FROM`).

### 8.2 Application « wisal-front »

**Build-time Arguments** (figés dans le site à la construction ; publics, pas des secrets) :

| Argument | Valeur |
|---|---|
| `NEXT_PUBLIC_API_URL` | `https://api.wisal.ma` |
| `NEXT_PUBLIC_SITE_URL` | `https://wisal.ma` |
| `NEXT_PUBLIC_MEDIA_URL` | `https://media.wisal.ma` |
| `NEXT_PUBLIC_GOOGLE_CLIENT_ID` | même valeur que `GOOGLE_CLIENT_ID` |
| `NEXT_PUBLIC_TILES_URL` | `https://tiles.wisal.ma` une fois la carte construite (section 15), sinon ne pas la mettre. Même serveur que `TILES_PUBLIC_URL` du Compose : sans elle, le navigateur refuse la carte |

**Environment** (lues au démarrage, jamais envoyées au navigateur) :

| Variable | Valeur |
|---|---|
| `API_INTERNAL_URL` | `http://wisal-api:4000` |
| `API_INTERNAL_TOKEN` | **la même valeur** que dans le Compose |
| `REVALIDATE_TOKEN` | **la même valeur** que dans le Compose |

Les clés Google Maps ne vont pas ici : le site les reçoit de l'API, qui choisit Google ou la carte Wisal selon le quota.

### 8.3 Application « wisal-admin »

Build-time Arguments : `NEXT_PUBLIC_API_URL=https://api.wisal.ma`, `NEXT_PUBLIC_SITE_URL=https://wisal.ma`, `NEXT_PUBLIC_MEDIA_URL=https://media.wisal.ma`. Aucune variable d'environnement d'exécution (l'admin appelle l'API depuis le navigateur ; `API_INTERNAL_URL` n'est pas utilisée).

### 8.4 Google (connexion)

Google Cloud → Identifiants → client OAuth « Web » → **Origines JavaScript autorisées** : `https://wisal.ma`, `https://www.wisal.ma`, `http://localhost:3000`. Aucune URI de redirection ni secret client.

### 8.5 Paiement CMI : ce qu'il faut demander à la banque

Le protocole est le même que sur allmedicaldental.ma (3D Pay Hosting, `PreAuth`, empreinte SHA-512 ver3, devise 504) : aucun développement supplémentaire.
1. **Un magasin CMI dédié à wisal.ma** (nouveau `clientid` et `storekey` sous le contrat ALL MEDICAL), car un magasin est validé pour un site précis ; ne pas réutiliser celui d'allmedicaldental.ma.
2. **Les identifiants de test** (`testpayment.cmi.co.ma`) et des cartes de test, pour la recette.
3. Confirmer la réponse attendue au rappel serveur (`POSTAUTH` ou `APPROVED`) et l'URL de production.
URLs à déclarer si la banque les demande : `https://api.wisal.ma/api/payments/cmi/ok`, `…/fail`, `…/callback`.

### 8.6 Passer le paiement CMI du mode test à la production (après la recette J0 n° 12)

À faire seulement quand la banque a validé le magasin wisal.ma en production (e-mail du CMI avec les identifiants de production).
1. Compose wisal → *Environment* : remplacer `CMI_CLIENT_ID` et `CMI_STORE_KEY` par les valeurs **de production** (jamais celles d'allmedicaldental.ma), `CMI_GATEWAY_URL` par l'adresse de production fournie par le CMI, passer `CMI_TEST_MODE=false`, puis ouvrir le paiement avec `CMI_ENABLED=true`.
2. **Deploy** du Compose wisal (10 à 30 s de coupure de l'API).
3. Paiement réel de faible montant (le pack de crédits le moins cher, avec votre propre carte) : retour « paiement accepté », crédits ajoutés, paiement « payé » dans Admin → Paiements.
4. Rembourser ce paiement depuis l'espace marchand du CMI, puis le noter dans Admin → Paiements (remboursement, avec note).
5. En cas d'échec (« empreinte invalide », retour « fail ») : couper le paiement (`CMI_ENABLED=false`), Deploy, puis contacter le CMI avec la référence du paiement (Admin → Paiements).

## 9. Premier déploiement (dans cet ordre)

1. **Compose wisal → Deploy.** Dokploy clone le dépôt, construit l'API, la base, le serveur statique et la sauvegarde (5 à 10 min la première fois), puis démarre tout. Suivre les onglets *Deployments* et *Logs*. ClamAV met jusqu'à 5 min à devenir « healthy ». Au démarrage, le journal de l'API affiche `authz-sync : store … (créé), modèle … (nouvelle version publiée)` : les autorisations sont prêtes, rien à recopier.
2. **wisal-admin → Deploy** (3 à 6 min). Le site vient après les partenaires (point 6) ; un seul à la fois, la machine construit les images.
3. **Fichier Traefik** (section 7.4), s'il n'est pas encore en place. Les certificats arrivent en moins d'une minute.
4. **Textes légaux** (obligatoires avant l'ouverture : l'inscription, l'acceptation des CGU et le paiement y renvoient) : Compose wisal → onglet *Docker* → conteneur `api` → *Terminal* (`sh`) →
   ```sh
   node dist/scripts/seed-legal.js
   ```
   Attendu : `Textes légaux créés et publiés : fr/mentions-legales, …`, la ligne `Mis à niveau (version provisoire → version définitive) : …` puis `SEED_LEGAL_OK`. Les 5 textes (mentions légales, confidentialité, CGU, cookies, CGV) sont **publiés en français et en arabe, sans bandeau** : version v1 validée par le client (ALL MEDICAL) le 21/12/2026 (`wisal-backend/docs/legal/NOTE-VALIDATION.md` ; ce n'est pas un avis d'avocat, relecture recommandée). Une page encore marquée « version provisoire » est mise à niveau ; une page déjà modifiée dans l'admin n'est jamais écrasée. Correction ultérieure (relecture d'avocat, numéros de récépissés CNDP) : Admin → Contenus → Pages → texte concerné → corriger, publier (et, si le changement est important, augmenter la version des CGU dans Paramètres pour faire ré-accepter les clients). Variante sans publication : `node dist/scripts/seed-legal.js --brouillon`.
5. **Premier super administrateur** : Compose wisal → onglet *Docker* → conteneur `api` → *Terminal* (`sh`) →
   ```sh
   node dist/scripts/create-super-admin.js --email prenom@wisal.ma --first Prénom --last Nom --phone 06XXXXXXXX
   ```
   Le mot de passe est demandé dans le terminal (jamais en argument). Se connecter sur https://admin.wisal.ma et **activer la double authentification**.
6. **Partenaires** (admin → *CRM → Partenaires*), puis **wisal-front → Deploy**.
7. **Pages du site à jour** : le site est construit sans appeler l'API ; ses pages pré-rendues peuvent être vides pendant environ une minute. Ouvrir une fois https://wisal.ma, https://wisal.ma/immo, /transfer, /finance, /equip, /career, /academy, /media, /design, /build, /supply, /lab et https://wisal.ma/sitemap.xml : chaque page se met à jour seule (revalidation à la minute) ; recharger au bout d'une minute si l'une est vide. Même geste après chaque **Deploy de wisal-front** fait pendant une coupure de l'API.
8. **Sauvegarde initiale** : terminal du conteneur `sauvegarde` → `wisal-sauvegarde` (section 13).
9. **Instantané netcup** (SCP) : point de retour « J0 ».

**Modèle d'autorisation modifié par une mise à jour** (`authz/model.fga`, par ex. droits des tags ou de l'équipe) : rien à faire. Au Deploy suivant, le journal de l'API indique `(nouvelle version publiée)`, sinon `(inchangé)`. Si l'API refuse de démarrer avec `authz-sync : échec…`, OpenFGA est injoignable : voir le journal du service `openfga`.

## 10. Vérifications J0

| # | Vérification | Comment | Attendu |
|---|---|---|---|
| 1 | Santé des services | Compose wisal → onglet *Docker* / *Monitoring* | api, worker, postgres, redis, openfga, clamav, statique, sauvegarde « healthy » (openfga-migrate « exited 0 ») ; wisal-front et wisal-admin « running » |
| 2 | API | https://api.wisal.ma/health | `{"status":"ok"…}` (base et Redis) |
| 3 | Autorisations | journal de l'API : ligne `authz-sync` ; se connecter à l'admin et ouvrir plusieurs rubriques (annonces, utilisateurs, réglages) | pas d'« Accès refusé » pour un super admin |
| 4 | Redirections | http://wisal.ma et https://www.wisal.ma/immo | → `https://wisal.ma/…` |
| 5 | Revalidation fermée | https://wisal.ma/api/revalidate | **403** |
| 6 | Admin non indexé | outils du navigateur (F12) → Réseau → en-têtes de https://admin.wisal.ma | `X-Robots-Tag: noindex, nofollow` |
| 7 | HTTPS | [SSL Labs](https://www.ssllabs.com/ssltest/) sur `wisal.ma`, puis `api.wisal.ma` | note **A** ou **A+** |
| 8 | En-têtes | [securityheaders.com](https://securityheaders.com) sur `https://wisal.ma` | HSTS, nosniff, Referrer-Policy, X-Frame-Options ; CSP (activée le 18/12 par Marouane) |
| 9 | Resend (configuration) | GitHub → wisal-backend → **Actions** → « Test envoi e-mail (Resend) » → *Run workflow* → votre adresse (nécessite le secret de dépôt `RESEND_API_KEY`) | e-mail reçu en boîte principale ; Resend → Logs « Delivered » |
| 10 | Resend (application) | créer un compte sur https://wisal.ma | code de confirmation reçu en moins d'une minute |
| 11 | Carte Google | ouvrir une annonce avec carte ; console du navigateur (F12) | carte Google affichée, **aucune** erreur « Content Security Policy » ni « RefererNotAllowed » ; l'autocomplétion d'adresse fonctionne à la publication |
| 12 | Paiement CMI (test) | acheter un pack de crédits avec une **carte de test fournie par le CMI** | retour « paiement accepté », crédits ajoutés, paiement « payé » dans l'admin |
| 13 | Fichiers | publier une annonce test avec photo, la valider dans l'admin | photo servie par `https://media.wisal.ma/…` |
| 14 | Antivirus | déposer un CV (PDF) dans Career | accepté ; journal de l'API sans erreur ClamAV |
| 15 | Sauvegarde | `wisal-sauvegarde --verifier` dans le conteneur `sauvegarde` | « vérification d'intégrité : OK » puis « terminée … 1 destination(s) externe(s) » ; dossier `wisal-restic` visible sur le Storage Space |
| 16 | Panneau | https://deploy.wisal.ma | mot de passe + 2FA ; `http://IP_DU_SERVEUR:3000` injoignable |
| 17 | Restauration | section 13.4, variante « base temporaire » | comptes de lignes identiques |
| 18 | Textes légaux | https://wisal.ma/conditions, /confidentialite, /cgv, /mentions-legales, /cookies et /ar/conditions | texte v1 affiché, sans bandeau « Version provisoire » (et jamais « Page en cours de validation ») ; liens de l'inscription et de la commande Fournitures vers ces pages |
| 19 | Webhook Resend | Resend → *Webhooks* → l'adresse `https://api.wisal.ma/api/webhooks/resend` → onglet des livraisons ; puis Admin → E-mails → journal : le code de l'inscription test (J0 n° 10) | livraisons en **2xx** (jamais 401/503 : secret `RESEND_WEBHOOK_SECRET` absent ou faux) ; statut de l'e-mail « Délivré » (et non « Envoyé » indéfiniment) |
| 20 | Pages pré-rendues | ouvrir l'accueil et chaque rubrique (point 7 de la section 9) | contenu affiché (annonces, textes), jamais une page vide |
| 21 | Plan du site | https://wisal.ma/sitemaps/pages.xml | aucune adresse `/rubrique-…` ; chaque adresse répond 200 |
| 22 | Contrôle automatique | `bash ~/wisal-doctor.sh --email-test votre@adresse` (serveur) et `bash scripts/wisal-doctor.sh --depuis-mon-poste https://wisal.ma` (ordinateur), § 20 | **WISAL PRÊT** aux deux |

## 11. Publier un changement (demande du client)

Principe : **on ne déploie jamais « ce qu'il y a sur main »**, mais des versions précises, notées dans `versions.env` du dépôt `wisal-deploy`. Chaque mise en ligne laisse ainsi une trace (qui, quand, quelles versions) et peut être annulée exactement.

`main` de `wisal-deploy` est **protégée** (décision du 23/12/2026) : rien n'y entre sans PR ni contrôles verts, car Dokploy lit cette branche. `versions.env` change donc par une petite PR, que `versions.sh pr` prépare entièrement. Les branches `production` et `recette` des dépôts applicatifs ne sont pas concernées : seul `versions.sh publier` les déplace.

1. Le développeur fait la modification dans le bon dépôt, ouvre une PR ; la **CI doit être verte** ; il fusionne dans `main`.
2. **D'abord en recette** (§ 18, « Utilisation ») : `proposer --recette`, `pr --recette`, fusion, `git pull`, `publier --recette`, Deploy des services `-test`, essai. Puis, sur votre ordinateur, dans le dossier `wisal-deploy` (`git pull` d'abord) :
   ```bash
   bash scripts/versions.sh proposer --depuis-recette   # versions.env ← les commits publiés en recette, et eux seuls ; affiche les liens des changements
   bash scripts/versions.sh pr                  # branche + PR ; affiche les commandes à recopier pour la suite
   gh pr checks ADRESSE_DE_LA_PR --watch        # attendre les contrôles (quelques minutes)
   gh pr merge ADRESSE_DE_LA_PR --merge --delete-branch
   git pull
   bash scripts/versions.sh publier             # contrôles puis branche « production » de chaque dépôt → VERSIONS_PUBLIEES
   ```
   **Après une coupure du réseau**, relancer la même commande : `pr` reprend la branche déjà envoyée si elle contient exactement votre fichier, `publier` termine. Si votre fichier est déjà celui de `main`, `pr` n'ouvre rien : il montre les branches restées sans PR (date, versions) et la commande pour ouvrir celle que vous choisissez. `versions.sh` ne voit que GitHub, pas le serveur : si `publier` répond que les branches étaient déjà à jour, vérifier ce qui tourne avec `bash ~/wisal-doctor.sh --seulement services` (`--recette` pour la recette) avant de conclure que tout est déployé.

   `proposer --depuis-recette` lit la recette notée dans `main` et vérifie que c'est bien elle qui est publiée ; un essai resté sur votre ordinateur est ignoré. Sans cette option, `proposer` prend le dernier `main` de chaque dépôt (ou `front=main` pour une seule application, `backend=v1.4.0` pour une étiquette) et avertit que ces versions n'ont pas été essayées : à garder pour la recette, ou pour une correction urgente assumée, écrite dans la PR.

   `publier` refuse (sans rien toucher) si `versions.env` n'est pas celui de `main`, si un commit n'est pas sur `main` de son dépôt, ou si sa CI n'est pas verte. **CI verte** veut dire : les contrôles `qualite`, `secrets` et `dependances` de **GitHub Actions** sont présents et réussis ; à défaut, le statut exact `ci-locale` (CI locale, quand Actions ne tourne pas). Le statut d'un autre service ne compte jamais, et un contrôle en échec, quel qu'il soit, fait toujours refuser. `--sans-controle-ci` passe outre en connaissance de cause ; écrire la raison dans la PR. Cas prévu : revenir à un commit trop ancien pour avoir ces trois contrôles. **Avant chaque publication** : `bash scripts/versions.sh publier --simulation` (mêmes contrôles, rien n'est écrit sur GitHub ; `SIMULATION_OK`, code 1 si un contrôle échoue). Première publication : `etat` indique « branche … absente » et `publier` crée les branches.

   **Windows sans droits administrateur** (ni Docker ni WSL) : lanceur PowerShell `scripts/versions.ps1`, qui trouve le `bash.exe` de Git pour Windows (installation « pour moi seul » ou portable) et `gh`, puis lance `versions.sh` ; outils nécessaires : Git pour Windows et GitHub CLI (archives sans installation) — ni jq ni curl. `publier` et `retour` demandent de taper une confirmation (`PUBLIER PRODUCTION`, `RETOUR RECETTE`…) :
   ```powershell
   powershell -ExecutionPolicy Bypass -File scripts\versions.ps1 etat [-Recette]
   powershell -ExecutionPolicy Bypass -File scripts\versions.ps1 proposer [-Recette] [-DepuisRecette] [backend=REF front=REF admin=REF]
   powershell -ExecutionPolicy Bypass -File scripts\versions.ps1 pr [-Recette]
   powershell -ExecutionPolicy Bypass -File scripts\versions.ps1 publier [-Recette] -Simulation
   powershell -ExecutionPolicy Bypass -File scripts\versions.ps1 publier [-Recette]
   powershell -ExecutionPolicy Bypass -File scripts\versions.ps1 retour [-Recette] [COMMIT]
   ```
   (`-ExecutionPolicy Bypass` ne vaut que pour la commande lancée.) Les contrôles du dépôt se lancent aussi sans Docker : `python tests/verifier-config.py` et `python tests/verifier-env-api.py --applis DOSSIER` passent en « MODE SANS DOCKER » (compose rendu par `tests/compose_sans_docker.py`, PyYAML) ; `tests/tester-supervision.sh` se limite alors aux contrôles statiques. Ce qui exige Docker (construction et lancement de l'image Gatus, `docker compose config`) reste vérifié par la CI, qui compare aussi les deux rendus.
3. Si la PR de l'API contient une migration de base : **instantané netcup** puis `wisal-sauvegarde` (§ 13.3), **avant** l'étape 4, qui applique déjà les migrations.
4. Si l'API change : recopier les scripts sur le serveur (`scp scripts/wisal-doctor.sh scripts/preparer-api.sh scripts/epingler-umami.sh wisal@IP_DU_SERVEUR:~/`), puis y préparer la mise à jour (§ 11.1), l'ancienne API restant en ligne.
5. Dans Dokploy, cliquer sur **Deploy** des services que `publier` indique (seulement ceux qui ont changé), **dans l'ordre API, admin, site** (§ 11.3) :

| Changement dans… | Service à déployer | Coupure |
|---|---|---|
| `wisal-front` (site) | **wisal-front** | aucune (la nouvelle version démarre avant l'arrêt de l'ancienne) |
| `wisal-admin` | **wisal-admin** | aucune |
| `wisal-backend` (API, e-mails, tâches, droits) | **wisal** (Compose) | 10 à 30 s pour l'API ; migrations de la base et modèle d'autorisation appliqués automatiquement au démarrage |
| `wisal-deploy` : `dokploy/docker-compose.yml` ou variables | **wisal** (Compose) | 10 à 30 s |
| `wisal-deploy` : `dokploy/traefik/wisal.yml` | recopier le fichier (7.4) | aucune |

6. Suivre l'onglet *Deployments* (« Done »), vérifier la page concernée, puis sur le serveur `bash ~/wisal-doctor.sh --seulement services` : il compare la version **qui tourne** à `versions.env`. `versions.sh etat` → `VERSIONS_A_JOUR` ne prouve que l'état des branches GitHub, pas qu'un Deploy a été fait.

**La production reçoit exactement ce qui a été essayé** pour les trois applications. Le reste de `wisal-deploy` (Compose, sauvegardes, supervision) n'est pas dans `versions.env` : Dokploy le lit dans `main` au moment du Deploy. Entre l'essai en recette et la mise en ligne, ne rien y fusionner d'autre que la PR des versions ; sinon, refaire le Deploy et l'essai de la recette.

Autodeploy : laisser **désactivé** partout (le clic sur Deploy après `publier` est le moment choisi de la mise en ligne).

### 11.1 Préparer l'API avant le Deploy (migrations avant le nouveau code)

Au Deploy, Docker arrête l'ancienne API, puis la nouvelle applique les migrations. Si la construction ou une migration échoue à ce moment, l'API reste coupée. Pour l'éviter, sur le serveur, après `publier` :

```bash
bash ~/preparer-api.sh              # production
bash ~/preparer-api.sh --recette    # recette
```

Le script garde l'image en service (`wisal-backend:precedente`), construit la nouvelle, puis applique ses migrations dans un conteneur à part. L'ancienne API répond pendant ce temps. `API_PREPAREE` : cliquer sur **Deploy**, la coupure se limite au redémarrage. Échec : rien n'a changé pour les visiteurs, ne pas cliquer sur Deploy. L'image gardée n'est remplacée qu'à la fin, quand une image différente est prête et que l'API en service est en bonne santé (« healthy ») au lancement du script : relancer le script sans nouveauté ne la change pas, et après un Deploy raté, relancer le script pour préparer un correctif ne fait pas perdre la bonne image. Limite : une API qui répond mais fonctionne mal est « healthy » ; dans ce cas, `--revenir` **avant** de préparer le correctif.

- **Migration additive** (nouvelles tables, colonnes ou valeurs, comme `0059_outbox_echecs` et `0060_accords_invitations`) : l'ancienne API et l'ancien worker continuent de fonctionner sur la base migrée. C'est le cas normal.
- **Toute autre migration** : le script s'arrête et montre les instructions. Il n'accepte qu'une liste courte de simples ajouts : table et énumération nouvelles, index non unique sur des colonnes simples, colonne facultative ou avec valeur par défaut, valeur d'énumération, commentaire ; toute contrainte et tout index sur une table créée par la même migration ; une clé étrangère sur une colonne ajoutée par elle, sans valeur par défaut. Un index unique ou une contrainte `UNIQUE` sur une nouvelle colonne d'une table existante arrête le script, par prudence. Il s'arrête aussi si une migration déjà appliquée a changé de contenu : elle ne serait pas rejouée. Suivre la PR : soit elle déclare l'ancienne version compatible (`--migrations-verifiees`), soit prendre une sauvegarde et faire le Deploy directement, avec une courte coupure. S'arrêter n'est pas un signe de défaut : beaucoup de migrations modifient aussi des données. Sur les 61 migrations de l'API (0000 à 0060), 33 passent, dont `0059_outbox_echecs` et `0060_accords_invitations`, et 28 s'arrêtent, la plupart parce qu'elles écrivent des données (`INSERT`, `UPDATE`, `DELETE`), les autres pour une contrainte, un index unique, un trigger, une extension, ou une colonne d'une énumération créée par une migration plus ancienne (le script ne peut pas la distinguer d'un type qui interdit le vide).
- **Contrôle des données** : quand il y a une nouvelle migration, le script lance avec la nouvelle image `controle-durcissement` (lecture seule), qui compte les lignes que de nouvelles contraintes refuseraient. Un total différent de 0 arrête tout, même avec `--migrations-verifiees` : corriger chaque ligne citée à la main dans l'admin. Une réponse vide ou sans total arrête aussi. Une image sans ce contrôle est signalée (« contrôle des données absent de cette image ») et la préparation continue : si des lignes sont refusées, la base annule la migration.
- Le script lit le Compose du **dernier** Deploy. Si `wisal-deploy` change aussi `docker-compose.yml`, ce changement n'arrive qu'au Deploy lui-même.
- Un nettoyage des images par Dokploy (*Docker Cleanup*) peut effacer l'image gardée : ne pas le lancer entre la préparation et la vérification.

Le script est essayé avec un faux Docker (`tests/tester-versions.sh`), pas encore sur un vrai serveur (§ 16).

### 11.2 Première version à mettre en ligne (version candidate)

`versions-recette.env` déclare les commits testés et fusionnés le 26/12 (étapes 1 et 2 ci-dessous) ; rien n'est encore installé sur un serveur. `versions.env` déclare toujours les anciens commits, dont la CI est en échec : `publier` les refuse, et il ne se remplit qu'à l'étape 4, depuis la recette validée. **La mise en ligne attend l'accord écrit de Marouane.**

1. Toutes les corrections prévues sont fusionnées, `main` est vert dans les trois dépôts (§ 11.4, préalables).
2. **Versions de la recette** : `bash scripts/versions.sh proposer --recette`, `pr --recette`, fusion, `git pull`, `publier --recette --simulation`, puis **accord de Marouane** et `publier --recette`.
3. **Recette d'abord** : première installation (§ 11.4, parcours A) ou mise à jour (parcours B), puis essai complet sur `test.wisal.ma` (§ 10). Une correction refait un tour depuis l'étape 1.
4. **Versions de la production** : `bash scripts/versions.sh proposer --depuis-recette`, donc exactement les commits essayés. Aucun autre `proposer` ensuite pour la production. `pr`, fusion, `git pull`, `publier --simulation`.
5. **Accord de Marouane pour la mise en ligne**, puis `publier`, et le même parcours pour la production.
6. `wisal-doctor` sur le serveur et depuis le poste : WISAL PRÊT.

Ne jamais forcer les anciennes versions avec `--sans-controle-ci` : cette API n'a ni mesure d'audience, ni `/health/ready`, et ses textes légaux sont provisoires.

### 11.3 Ordre de mise en ligne

1. **Base** : à une mise à jour, migrations appliquées par `preparer-api.sh` avant le nouveau code. À la première installation, l'API crée tout à son premier démarrage.
2. **API et worker** : Compose `wisal` → Deploy. Attendre `api` et `worker` « healthy » (jusqu'à 2 min pour le worker).
3. **Admin** : `wisal-admin` → Deploy. **Saisir les partenaires** ici, avant le site.
4. **Site** : `wisal-front` → Deploy.

L'ancien admin et l'ancien site tournent quelques minutes avec la nouvelle API : elle doit donc rester compatible avec eux. L'inverse n'est pas garanti : un site plus récent que l'API peut appeler une route absente. Les trois Deploy se font **dans la même séance**, sans pause : certaines corrections de l'API attendent la version du site qui les accompagne. Exemple : l'API qui répond 401 à une session expirée ; tant que le site n'a pas suivi, un visiteur dans ce cas peut voir une erreur au lieu d'une reconnexion automatique. L'ordre reste API, admin, site, même si une PR parle de livraison « après le site ». Pour un **retour arrière**, suivre l'ordre inverse (site, admin, puis API), même si `publier` affiche toujours l'API en premier.

### 11.4 Liste d'exploitation : deux parcours

Écrite le 24/12/2026. **Parcours A** : première installation, base **vide**. C'est le cas de Wisal aujourd'hui, pour la recette puis pour la production. **Parcours B** : mise à jour d'une base qui contient déjà des données ; il servira à partir de la deuxième version. Suivre un seul des deux, dans l'ordre.

Chaque point dit ce qui est **vérifié** ou seulement *supposé*. Rien n'a encore été exécuté sur un serveur. Commandes `node dist/scripts/…`, `wisal-sauvegarde` et `psql` : terminal du service `api`, `sauvegarde` ou `postgres`, dans le Compose **`wisal-recette`** pour la recette, **`wisal`** pour la production. Commandes `bash ~/…` : sur le serveur, en SSH.

#### Préalables communs

1. **Livré ensemble** : API avec les migrations 0059, 0060 et 0061 et l'état `openfga` de `/health/ready` ; admin avec *Partenaires* et les clés d'envoi qui empêchent d'ajouter deux fois des crédits ; site avec les accords et les pages `/accords` et `/invitation`. **Vérifié** au 24/12 : 0059 et 0060 sont dans `main` de l'API. **Pas encore livré** : 0061, l'état `openfga` (sa sonde resterait rouge), l'écran *Partenaires*, l'écran *Annonces à attribuer*, le site des accords.
2. **Choix « au nom de qui »** à la publication d'une cession, demandé par le site puis exigé par l'API, avant l'ouverture au public. *Supposé* : lots en cours.
3. **Relecture par le juriste** : texte d'accord des partenaires, texte Academy sur le partage des coordonnées, cookie `wisal_at` dans la politique de confidentialité (30 jours pour le cookie, 15 minutes pour le jeton), pièces gardées à la suppression d'un compte. *Supposé* : aucune réponse à ce jour.
4. **Liste des partenaires** : pour chacun, le nom exact montré aux clients (160 caractères au plus), sa structure Wisal s'il en a une, ses rubriques. Une fois accepté par un client, son nom et sa structure **ne changent plus** : il faut en créer un autre et désactiver l'ancien. **Vérifié** dans le code de l'API.

#### Parcours A : première installation, base vide

Ne pas lancer `preparer-api.sh` : sans API en service, il répond « première installation » et s'arrête. Pas de sauvegarde avant, pas de comptage, pas de reprise : il n'y a encore aucune donnée.

**Serveur**
1. Étapes 1 à 6 du guide, puis étape 7, point 1 (GitHub et jeton de lecture).

**Recette**
2. Versions de recette publiées (§ 11.2, points 1 et 2).
3. Services, variables, DNS et routage de la recette : § 18, points 1 à 7.
4. Compose `wisal-recette` → **Deploy**. Au premier démarrage, l'API crée la base et applique **toutes** les migrations, 0061 comprise : aucun contrôle ni option, il n'y a rien à refuser. **Vérifié** : migrations 0000 à 0060 appliquées sur un PostgreSQL vide. Attendre `api` et `worker` « healthy » (jusqu'à 5 minutes avec ClamAV).
5. Terminal `api` : `node dist/scripts/seed-legal.js`, puis `node dist/scripts/create-super-admin.js --email … --first … --last … --phone …`, puis `node dist/scripts/seed-articles.js` ; données d'exemple : § 18, point 8.
6. Application `wisal-admin-test` → **Deploy** ; se connecter, activer la double authentification, saisir des partenaires d'essai (*CRM → Partenaires*).
7. Application `wisal-front-test` → **Deploy**, puis Cloudflare Access (§ 18, point 9).
8. Contrôles : `bash ~/wisal-doctor.sh --recette` ; une demande avec accord d'un partenaire puis sa transmission, une invitation dans une structure, un paiement de test, § 10.
9. Terminal `sauvegarde` : `wisal-sauvegarde --verifier`. Puis **répéter ici** ce qui n'a jamais tourné sur un vrai serveur : la restauration (§ 13.4) et une mise à jour (parcours B, commandes de la recette). Pour cette mise à jour, il faut une **version nouvelle de l'API** : publier d'abord en recette un commit plus récent (§ 18, « Utilisation »). Sans nouveauté, `preparer-api.sh --recette` répond `API_INCHANGEE` et il n'y a rien à répéter. Ce commit devient la version essayée, celle que la production recevra : refaire ensuite le point 8.
10. Corriger et recommencer si besoin, puis arrêter la recette (Dokploy → *Stop*) pour rendre la mémoire.

**Production**
11. Versions de production publiées (§ 11.2, points 4 et 5, **accord de Marouane**).
12. Étapes 7 (**points 3 et 4 seulement** : le point 2 est déjà fait, ne pas relancer `proposer`) et 8 du guide : services et clés.
13. Étape 9 : Compose `wisal` → **Deploy** ; `wisal-admin` → **Deploy** ; textes légaux et super administrateur ; **partenaires** ; puis `wisal-front` → **Deploy**. Les sondes `site` et `admin` alertent tant que ces deux applications ne sont pas en ligne : normal ce jour-là. Contrôle des partenaires, terminal `postgres` : `psql -U wisal -d wisal -Atc "select name, rubrics from partners where active"`.
14. Étape 10 : `wisal-sauvegarde --verifier`, `bash ~/wisal-doctor.sh`, contrôle depuis votre ordinateur, instantané netcup « J0 ».
15. Ouverture au public : cases du § 17, sonde externe (§ 14.3) et contrôle externe des sauvegardes (§ 13.9) au vert.

#### Parcours B : mise à jour d'une base existante

1. **Versions publiées** (§ 11.2). Toujours la recette d'abord. Puis **recopier les scripts sur le serveur**, à chaque mise à jour : ceux d'une ancienne copie n'ont pas les corrections. Depuis votre ordinateur, dans `wisal-deploy`, après `git pull` :
   ```bash
   scp scripts/wisal-doctor.sh scripts/preparer-api.sh scripts/epingler-umami.sh wisal@IP_DU_SERVEUR:~/
   ```
2. **Instantané netcup**, puis terminal `sauvegarde` : `wisal-sauvegarde`.
3. **Comptages avant**, à noter, seulement pour une base créée avant la migration 0060 (lecture seule ; **vérifié** : requêtes essayées sur une base vide). Terminal `postgres` :
   ```bash
   # candidats déjà « Masqués » dont un recruteur a débloqué le profil : ce recruteur garde l'accès, les prévenir avant [juriste]
   psql -U wisal -d wisal -Atc "select count(distinct u.candidate_id) from cv_unlocks u join candidate_profiles p on p.user_id = u.candidate_id where p.visibility = 'hidden'"
   # projets déjà transmis avec l'ancien accord général : coordonnées et pièces se referment jusqu'à l'accord nommé
   psql -U wisal -d wisal -Atc "select count(distinct r.id) from project_forwards f join project_requests r on r.id = f.request_id join leads l on l.id = r.lead_id where l.partner_consent_at is not null and f.status <> 'declined'"
   ```
4. **Préparer l'API**, l'ancienne restant en ligne ; attendre `API_PREPAREE` (`API_INCHANGEE` : l'API publiée est déjà en service, passer au point 6) :
   ```bash
   bash ~/preparer-api.sh              # production
   bash ~/preparer-api.sh --recette    # recette
   ```
   - Le script compte d'abord les lignes que de nouvelles contraintes refuseraient. `"total": 0` : il continue. « contrôle des données absent de cette image » : cette version de l'API n'a pas ce contrôle, il continue aussi. Réponse vide ou illisible : il s'arrête. Total non nul : corriger chaque ligne citée à la main dans l'admin et relancer.
   - Il s'arrête ensuite si une migration n'est pas un simple ajout, et la montre. C'est attendu pour la **0061** (contraintes sur des tables existantes, index remplacé), donc pour une base créée avant elle. Avec un total à 0, la sauvegarde du point 2 et l'accord écrit dans sa PR, relancer avec l'option : `bash ~/preparer-api.sh --migrations-verifiees`, ou `bash ~/preparer-api.sh --recette --migrations-verifiees`.
   - « Journal des migrations incomplet » : la base a perdu une ligne de son journal. Ne rien forcer, l'ancienne API reste en ligne ; demander de l'aide.
5. **Deploy de l'API** : Compose `wisal`, ou `wisal-recette`. Attendre `api` et `worker` « healthy ».
6. **Deploy de l'admin** : `wisal-admin`, ou `wisal-admin-test`. Saisir les partenaires s'il n'y en a pas encore.
7. **Deploy du site**, tout de suite après : `wisal-front`, ou `wisal-front-test`.
8. **Versions en service** : `bash ~/wisal-doctor.sh --seulement services,api`, avec `--recette` pour la recette. **Vérifié** : les trois Dockerfile écrivent `/app/VERSION`. *Supposé* : que BuildKit fournisse le commit à celui de l'API ; sinon « version inconnue », sans bloquer.
9. **Anciens membres de structures**, une fois, pour une base créée avant le 23/12/2026. Terminal `api` : `node dist/scripts/structures-reprise.js` (simulation). Lire `transferees` (annonces qui changeraient de titulaire) et `aDecider` (cas douteux, jamais modifiés), puis `node dist/scripts/structures-reprise.js --appliquer`. Les cas `aDecider` se tranchent dans l'admin, *Annonces à attribuer* : **pas encore livré**.
10. **Dates inversées** (jour et mois), pour la même base : relire dans l'admin les événements Campus, les codes promo et les ventes flash. Aucune requête ne détecte une date plausible.
11. **Contrôles** du parcours A, point 8, puis terminal `sauvegarde` : `wisal-sauvegarde`.

#### Revenir en arrière

**Première version : il n'y a pas de version précédente.**
- **Possible** : fermer ce qui ne va pas, corriger, republier. Dokploy → `wisal-front` → *Stop* ferme le site ; Compose `wisal` → *Stop* arrête aussi l'API, si des données sont en danger. Les données restent dans les volumes. La correction passe par une PR, la recette (`proposer --recette`…, essai), puis `proposer --depuis-recette`, `pr`, `publier`, et le parcours B : compter 30 minutes à 1 heure, plus le temps de corriger (*supposé*, jamais mesuré).
- **Possible, avec perte** : l'instantané netcup « J0 » ramène tout le serveur à ce moment-là. Comptes, annonces, paiements et accords saisis depuis sont perdus.
- **Impossible** : `preparer-api.sh --revenir` (aucune image gardée) et `versions.sh retour`. Les seuls états antérieurs de `versions.env` sont ceux du 21/12 : leur CI est en échec, `publier` les refuse, et ils ne doivent pas être forcés. Cette ancienne API ignore l'accord nommé par partenaire et rendrait lisibles des annonces mises en attente.

**À partir de la deuxième version** : marche normale du § 12, dans l'ordre site, admin, API. `preparer-api.sh --revenir` en une minute environ, ou `versions.sh retour`. `publier` accepte déjà de revenir à une version publiée et verte : aucune option à ajouter. Si un contrôle de cette version est devenu rouge depuis, par exemple une faille publiée après coup dans une dépendance, il refuse ; `--sans-controle-ci` passe outre, raison écrite dans la PR. Ne jamais redescendre sous la première version mise en ligne.

**La base ne recule pas.** Les scripts `drizzle/rollback/` ne servent qu'à annuler un essai avant l'ouverture. Après, celui de la **0060 efface les preuves d'accord et de retrait** des clients : ne jamais le lancer. Restaurer une sauvegarde (§ 13.4) efface aussi les accords donnés depuis : seulement pour une perte de données, en l'écrivant dans le registre, et les clients concernés devront redonner leur accord.

**Sonde du worker** : elle suit le témoin de progression `/tmp/worker-sante` quand l'image le contient, sinon l'ancienne règle (processus présent). Ce dépôt et `wisal-backend` peuvent donc être livrés dans n'importe quel ordre, et un retour vers une ancienne API ne demande aucun réglage.

## 12. Retour arrière

**Première version mise en ligne** : rien de ce qui suit ne s'applique, voir la fin du § 11.4 (fermer, corriger, republier).

- **API en panne juste après un Deploy** (le plus rapide, environ 1 minute, ni GitHub ni construction) : sur le serveur, `bash ~/preparer-api.sh --revenir`, **sans relancer** `preparer-api.sh` avant. La base n'est pas touchée : possible seulement si la migration était additive. Faire ensuite le retour des versions ci-dessous, sinon le prochain Deploy remettra la version retirée.
- **Revenir aux versions précédentes** (cas normal, 10 à 15 minutes, contrôles de la PR compris) :
  ```bash
  bash scripts/versions.sh retour              # versions.env ← état d'avant la dernière mise en ligne, sur votre ordinateur
  # ou : bash scripts/versions.sh retour <commit de wisal-deploy>   (n'importe quel état passé, voir git log versions.env)
  # Deux retours de suite : le script refuse et liste les états possibles, pour ne pas remettre la version retirée
  bash scripts/versions.sh pr                  # PR « Retour arrière des versions… » ; attendre les contrôles, fusionner
  git pull
  bash scripts/versions.sh publier             # les branches « production » reculent sur les anciens commits
  ```
  puis **Deploy** des services indiqués. Le modèle d'autorisation suit automatiquement (l'ancien contenu est republié comme version courante).
- **Urgence, contrôles de la PR bloqués ou trop lents** : le propriétaire du dépôt peut fusionner **cette PR** sans attendre, avec `gh pr merge ADRESSE_DE_LA_PR --merge --admin` (ou sur GitHub, case « Merge without waiting for requirements to be met »). La trace reste dans la PR ; y écrire la raison. L'envoi direct sur `main` reste refusé, même dans ce cas. Puis `git pull` et `publier`, qui garde ses propres contrôles.
- **Migration de base incompatible** dans la version retirée (rare, signalée dans la PR). L'ordre compte :
  1. `versions.sh retour`, `pr`, fusion, `git pull`, `publier` : **l'ancienne version est publiée d'abord**. Sinon le Deploy final reconstruirait la nouvelle, qui rejouerait sa migration ;
  2. arrêter les services et restaurer la sauvegarde faite juste avant la mise à jour (§ 13.4, étapes 2 à 6) ;
  3. seulement ensuite, Deploy (§ 13.4, étape 7).
  Ou l'instantané netcup pris avant la mise à jour, qui ramène tout le serveur : publier aussi l'ancienne version avant le premier Deploy qui suit.
- **Site ou admin qui ne démarre pas** : Docker revient seul à la version précédente (Update Config 7.3), sans rien faire.
- **Tout le serveur** : SCP netcup → restaurer l'**instantané** (retour complet en quelques minutes ; les données saisies depuis sont perdues).
- **Variables** : remettre l'ancienne valeur dans l'onglet Environment → Deploy.
- **Configuration du serveur** (compose, Traefik) : *Revert* de la PR concernée dans `wisal-deploy`, puis Deploy du Compose (ou recopie de `wisal.yml`).

## 13. Sauvegardes et restauration

> Depuis le 20/12/2026 (#65) : sauvegardes **incrémentales et dédupliquées** avec [restic](https://restic.net) à la place d'une archive age complète chaque nuit. Choix, comparatif et gain d'espace : 13.0.

Le service **`sauvegarde`** du Compose fait chaque nuit (`BACKUP_TIME_UTC`, 03:30 UTC par défaut) :
1. `pg_dump` **cohérent** (instantané transactionnel, format personnalisé) des bases `wisal`, `openfga` et `umami` (mesure d'audience, § 22 ; liste : `SAUVEGARDE_BASES` du compose), vérifié par `pg_restore --list` ;
2. **une photographie restic** (« snapshot ») qui contient ces vidages et les fichiers (photos et documents privés) **sans** ce qui se régénère ou ne sert plus : vignettes `*-sm.webp` (recréées après restauration, 13.4 étape 6), écritures interrompues `*.tmp-*`, dossier `quarantaine/`. Seuls les **morceaux nouveaux** partent : une photo déjà sauvegardée n'est jamais recopiée, une base qui a peu changé n'ajoute que quelques Mo. Tout est **chiffré** (AES-256, authentifié) et compressé avant d'être écrit ; aucun vidage en clair ne reste sur le serveur ;
3. **relecture quotidienne** : chaque base est déchiffrée depuis le dépôt et relue entièrement (`pg_restore`) ;
4. **rotation GFS** : 7 quotidiennes, 4 hebdomadaires, 6 mensuelles (`BACKUP_KEEP_DAILY`, `BACKUP_KEEP_WEEKLY`, `BACKUP_KEEP_MONTHLY`), puis récupération de la place libérée (`prune`) ;
5. **vérification d'intégrité hebdomadaire** (`BACKUP_CHECK_WEEKDAY`, 7 = dimanche) : `restic check` (structure) + relecture de `BACKUP_CHECK_SUBSET` (5 %) des données, différente chaque semaine, + **restauration test** de `BACKUP_SAMPLE_FILES` (20) fichiers tirés au hasard, comparés octet par octet aux originaux ;
6. **journal** lisible `/sauvegardes/journal.log` (5 000 dernières lignes : fichiers nouveaux/modifiés, volume ajouté, photographies gardées, vérifications) ;
7. en cas d'échec : e-mail à `BACKUP_ALERT_EMAIL` (le journal note « alerte e-mail non envoyée » avec le code de réponse si Resend le refuse, par exemple quand le quota est atteint), silence du contrôle externe (§ 13.9), et service « unhealthy » dans Dokploy si aucune sauvegarde complète depuis 26 h (y compris quand **aucune** destination externe n'est configurée) ;
8. double contrôle par l'application : chaque jour à 9 h 10, le worker lit le fichier témoin `/sauvegardes/.derniere-reussite` (variable `BACKUP_STATUS_FILE`, imposée par le compose) et alerte l'équipe (centre de notifications + e-mail, catégorie « Alertes de sauvegarde » de Paramètres → Notifications) si la dernière réussite a plus de 26 h (réglable dans Admin → Automatisations → « Contrôle des sauvegardes »). Le témoin n'est écrit que si **toutes** les étapes ont réussi (vérification hebdomadaire comprise) et qu'au moins une destination est hors du serveur.

Sauvegarde et restauration sont testées automatiquement (vraie base PostgreSQL, vrai restic de la même version que l'image) : `RESTIC_BIN=/chemin/restic tests/tester-sauvegarde.sh` → incrémental (la 2e sauvegarde ne stocke que la différence), restauration exacte sur base vierge, mauvais mot de passe refusé, rotation, corruption détectée, refus de configuration, sauvegarde tuée en route, restauration sur une base déjà migrée plus loin.

**Une seule sauvegarde ou restauration à la fois** : le verrou `/sauvegardes/.verrou-sauvegarde` est tenu par le système et tombe tout seul si le conteneur est arrêté ou tué. Il n'y a jamais de fichier à supprimer à la main (jusqu'au 23/12/2026, un arrêt brutal bloquait toutes les nuits suivantes).

### 13.0 Pourquoi restic (comparatif du 20/12/2026)

| | **restic 0.18** (retenu) | BorgBackup 1.4 | Kopia 0.21 |
|---|---|---|---|
| Incrémental + déduplication + compression | oui (morceaux de taille variable, zstd) | oui (zstd/lz4) | oui |
| Chiffrement | AES-256-CTR + Poly1305, clé maîtresse protégée par mot de passe (scrypt) | AES-CTR + HMAC (repokey/keyfile) | AES-256-GCM ou ChaCha20 |
| Dépôt sur NFS (Storage Space) | oui, dossier local | oui, mais verrouillage sur NFS déconseillé ; à distance il faut `borg` côté serveur (SSH) | oui |
| S3 natif (2e copie possible) | **oui** | non (rclone mount) | oui |
| Rotation GFS | `forget --keep-daily/weekly/monthly --prune` | `prune --keep-*` | politiques `keep-*` |
| Vérification partielle des données | **`check --read-data-subset=5%`** (tournante) | `check --verify-data` (tout) ou `--max-duration` | `snapshot verify --verify-files-percent` |
| Distribution | binaire officiel signé (GPG) + paquets Debian/Alpine | paquets Debian/Alpine (Python) | binaire signé, dépôt APT de l'éditeur |
| Maturité / communauté | très large, format stable depuis 2015 | très large, Borg 2 encore en bêta (format incompatible) | plus jeune |

**Pourquoi restic** : un seul binaire statique (aucune dépendance dans l'image Alpine), dépôt sur simple dossier NFS **et** S3 natif (une seconde destination ne coûte qu'une variable), vérification **partielle tournante** des données chaque semaine sans tout relire, restauration d'un seul fichier ou d'une base par `restic dump` en flux. Borg perd sur le S3 et le verrouillage NFS, Kopia sur la maturité. Le binaire est le **binaire officiel** de GitHub, version épinglée et **vérifiée par empreinte SHA-256** à la construction de l'image (`dokploy/sauvegarde/Dockerfile`).

**Sécurité comparée à l'ancien modèle age** — à lire par Marouane :

| Menace | age (avant) | restic (maintenant) |
|---|---|---|
| Vol ou fuite du Storage Space / du bucket S3 | illisible | **illisible** (identique) : sans le mot de passe, rien n'est déchiffrable ; noms de fichiers et contenus chiffrés |
| Modification silencieuse d'une sauvegarde | détectée (SHA256SUMS) | **détectée** (chaque morceau est authentifié + vérification hebdomadaire) |
| Perte du serveur | restauration avec la clé privée hors ligne | **restauration avec le mot de passe hors ligne** (identique : 2 copies hors ligne obligatoires) |
| Prise de contrôle du serveur (root) | l'attaquant lit les données **actuelles** du serveur, pas l'historique (clé privée absente) | l'attaquant lit les données actuelles **et** l'historique des sauvegardes (≤ 6 mois) : le mot de passe est dans l'environnement du service |
| Suppression des sauvegardes par un attaquant root | possible | possible (identique : seul l'instantané netcup ou une copie S3 à rétention verrouillée protège) |

Aucun des trois outils (restic, Borg, Kopia) ne sait chiffrer avec une clé publique seule : un outil qui déduplique doit pouvoir relire son dépôt, donc détenir la clé. L'écart porte **uniquement** sur l'historique en cas de prise de contrôle du serveur ; il est limité par la rotation (6 mois au plus) et par le fait que cet attaquant lit déjà toute la base actuelle. Alternatives qui gardent une clé publique seule, écartées : **bupstash** (clés « put » en écriture seule, mais logiciel en bêta et peu maintenu), **Duplicacy** (chiffrement RSA, mais licence commerciale payante), ou garder **age avec rotation GFS** sans déduplication (17 archives complètes au lieu de 60 : gain bien moindre, et aucune restauration test possible sur le serveur). Décision à confirmer par Marouane (rapport SAUVEGARDES du 20/12).

**Gain d'espace** (estimation pour S = fichiers sauvegardés, B = vidages de bases ; volume réel aujourd'hui : quelques dizaines de Mo, mais les fichiers grossissent avec les rubriques) :
- avant : chaque nuit une archive complète, 14 gardées sur le serveur **et** 60 sur le Storage Space → 14 × (S + B) sur le disque du serveur + 60 × (S + B) à l'extérieur. Avec S = 20 Go : 280 Go sur un disque de 256 Go et 1,2 To sur 250 Go — **impossible** ;
- maintenant : rien sur le disque du serveur (hormis le cache restic, quelques centaines de Mo, et les vidages pendant la sauvegarde) ; à l'extérieur ≈ S × 0,98 (photos déjà compressées) + fichiers supprimés gardés ≤ 6 mois + B × 0,3 (compression zstd) + ~1 à 3 % de B par jour conservé. Avec S = 20 Go et B = 1 Go : ≈ 21 à 23 Go pour 17 points de restauration, soit **≈ 98 % de place en moins à l'extérieur et ≈ 280 Go libérés sur le serveur**. Mesuré en test : 2e sauvegarde après l'ajout d'une photo de 150 ko et la modification de 21 lignes = **+164 ko** sur un dépôt de 3 Mo.

### 13.1 Mot de passe du dépôt (J0, une fois, sur votre ordinateur)

1. Générer un mot de passe fort : il est déjà dans le fichier produit par `scripts/generer-secrets.sh` (§ 21, 48 caractères) ; sinon (ou laisser le gestionnaire de mots de passe le générer : 40 caractères au moins) :
   ```bash
   openssl rand -base64 33
   ```
2. **Le garder hors ligne en 2 copies** (Marouane ; et une seconde, par ex. gestionnaire de mots de passe + papier sous enveloppe au coffre, ou le client) avec la mention « Wisal — mot de passe des sauvegardes restic — dépôt /externe/wisal-restic ». **Sans lui, les sauvegardes sont irrécupérables** ; il ne figure dans aucun dépôt Git, aucun ticket, aucun chat.
3. Le coller dans Dokploy → Compose wisal → *Environment* → `BACKUP_RESTIC_PASSWORD`, puis **Deploy**.
4. Première sauvegarde (13.3) : le dépôt est créé automatiquement sur le Storage Space. Le script refuse un mot de passe vide, de moins de 24 caractères ou laissé à la valeur d'exemple, et ne crée **jamais** un nouveau dépôt par-dessus un dépôt existant dont le mot de passe diffère (« mot de passe refusé par le dépôt »).

### 13.2 Destination externe (au moins une)

Dokploy n'envoie ses propres sauvegardes que vers un stockage **S3** ([Database Backups](https://docs.dokploy.com/docs/core/databases/backups), [Volume Backups](https://docs.dokploy.com/docs/core/volume-backups)) ; netcup **Storage Space** ne parle que **NFS** ([netcup — Storage Space](https://netcup.com/en/server/storage-space)). Notre service de sauvegarde accepte les deux (chacun reçoit son propre dépôt restic, avec le même mot de passe) :

- **netcup Storage Space** (validé le 17/12, 250 Go à 5 €/mois) : panneau client **CCP** → *Products* → loupe du serveur → onglet **Storage** : activer l'IP principale du serveur et relever l'adresse NFS ([aide netcup](https://helpcenter.netcup.com/en/wiki/server/storagespace-usage)) ; sur le serveur, `sudo bash /root/bootstrap-ubuntu.sh --nfs-sauvegardes ADRESSE:/chemin`, puis **Deploy** du Compose (le montage doit exister au démarrage du conteneur). Un fichier témoin `.wisal-externe` garantit qu'on n'écrit jamais sur le disque local en croyant écrire à l'extérieur. Dépôt : `/externe/wisal-restic` (sur l'hôte : `/srv/wisal/externe/wisal-restic`).
- **S3 compatible (seconde copie conseillée)** : un fournisseur européen indépendant de netcup (Backblaze B2 région EU, Scaleway, OVHcloud, Cloudflare R2…). Créer un bucket privé `wisal-sauvegardes` et une clé limitée à ce bucket, puis renseigner les variables `BACKUP_S3_*` (dépôt `BACKUP_S3_PREFIX-restic` dans le bucket). Avantages : une suspension du compte netcup n'emporte pas les sauvegardes ; le **verrouillage d'objets** du fournisseur (Object Lock) protège contre l'effacement par un attaquant ; la même destination sert à la **sauvegarde du panneau Dokploy** ([documentation](https://docs.dokploy.com/docs/core/backups)). Vérifier le pays de stockage pour la CNDP.

Sans aucune destination externe, la sauvegarde va dans un dépôt de secours sur le serveur (`/sauvegardes/depot-local`), sort en code 3 et alerte : à corriger. Si le disque du serveur est alors à **90 % ou plus**, elle est refusée (code 1, alerte « aucune sauvegarde cette nuit ») : remplir ce disque arrêterait PostgreSQL et le site.

### 13.3 Lancer et contrôler

Dokploy → Compose wisal → terminal du conteneur **sauvegarde** :
- `wisal-sauvegarde` : sauvegarde complète maintenant ; `wisal-sauvegarde --verifier` : la même + vérification d'intégrité et restauration test. Codes de sortie : 0 = réussite complète ; 3 = dépôt local seulement (aucune destination externe : à corriger) ; 1 = échec (voir le message et `/sauvegardes/journal.log`).
- `tail -n 50 /sauvegardes/journal.log` : journal des dernières nuits.
- Photographies disponibles : `export RESTIC_PASSWORD="$BACKUP_RESTIC_PASSWORD"; restic -r /externe/wisal-restic snapshots` (date, identifiant court) ; place occupée : `restic -r /externe/wisal-restic stats --mode raw-data`.

### 13.4 Restaurer (pas à pas)

Tout se fait sur le serveur avec la commande **`wisal-restauration`** du conteneur `sauvegarde` (décision du 23/12/2026). Elle restaure chaque base **à côté**, dans une base neuve, la contrôle, puis met les trois en place d'un seul coup. Un échec avant ce moment laisse la production telle quelle. L'ancienne procédure, `pg_restore` par-dessus la base existante, est **abandonnée** : après une migration plus récente que la sauvegarde, elle échouait en route, laissait un mélange de deux dates, sautait les autorisations, et l'API ne pouvait plus démarrer.

Il faut sur le disque de PostgreSQL une place libre un peu supérieure à la taille des bases, jusqu'à l'étape 8 : la commande la contrôle avant de commencer et refuse sinon (un disque plein arrêterait la base).

1. **Si la nouvelle version est la cause** : publier d'abord l'ancienne (`versions.sh retour`, `pr`, fusion, `git pull`, `publier`, § 12), **sans** Deploy. Règle générale : la version publiée ne doit jamais être plus ancienne que celle qui tournait au moment de la sauvegarde ; plus récente, elle applique ses migrations au démarrage.
2. **Instantané netcup, obligatoire** : c'est le seul retour possible pour les fichiers (étape 5). Puis raccourcis pour la suite (à garder dans la même session SSH ; recette : terminer le motif par `-test`) :
   ```bash
   P=$(for i in $(docker ps -aq --filter label=com.docker.compose.service=api); do docker inspect -f '{{.Config.Image}} {{index .Config.Labels "com.docker.compose.project"}}' "$i"; done | awk '$1 == "wisal-backend:dokploy" { print $2 }')
   c() { docker ps -aq --filter "label=com.docker.compose.project=$P" --filter "label=com.docker.compose.service=$1"; }
   echo "$P"; docker exec "$(c sauvegarde)" wisal-restauration liste      # une ligne pour P, puis les photographies
   ```
   Choisir l'identifiant d'une photographie **antérieure à l'incident**. Pas `latest` les yeux fermés : la sauvegarde de la nuit suivante contient déjà les données abîmées.
   Une photographie étiquetée `incomplete` vient d'une nuit où des fichiers n'ont pas pu être lus (alerte « échec ») : ses bases sont complètes, ses fichiers non. `latest` ne la choisit jamais, et signale celle qui est plus récente ; avec elle, l'étape 5 rétablit les fichiers présents mais ne retire rien.
3. **Arrêter ce qui écrit**, dans cet ordre ; PostgreSQL, Redis et `sauvegarde` restent allumés. Le site affiche des erreurs à partir d'ici.
   ```bash
   docker stop -t 40 $(c worker); docker stop $(c api) $(c umami) $(c openfga)
   ```
4. **Bases** `wisal`, `openfga` et `umami` (taper `RESTAURER` quand c'est demandé) :
   ```bash
   docker exec -it "$(c sauvegarde)" wisal-restauration bases --photographie IDENTIFIANT
   ```
   La commande refuse si un service est encore connecté, ou si la photographie est incomplète. `wisal` et `openfga` se restaurent **ensemble** : comptes et droits doivent être de la même date ; la commande refuse l'une sans l'autre, sauf `--separement`. Si un service se reconnecte en route, elle le nomme et attend une minute qu'on l'arrête ; si une écriture est arrivée pendant ce temps, elle le signale (« ATTENTION »), et la donnée se trouve dans la base `*_avant_*`. `umami` garde son propre rôle propriétaire (sans quoi l'écran Statistiques serait vide) ; une photographie d'avant le 22/12/2026 ne la contient pas, elle est alors laissée telle quelle.
   Puis relancer la préparation de la base d'audience (rôle, mot de passe, accès fermés ; sans danger si tout est déjà en place), et vider Redis, dont les tâches en attente datent d'après la sauvegarde (planifications recréées au démarrage du worker ; les sessions sont dans la base, personne n'est déconnecté de ce fait) :
   ```bash
   docker start -a $(c umami-init)                                                # attendu : « base umami prête »
   docker exec "$(c redis)" sh -c 'REDISCLI_AUTH="$REDIS_PASSWORD" redis-cli flushall'   # attendu : OK
   ```
5. **Fichiers**, seulement s'ils sont perdus ou abîmés, ou si la base revient en arrière (sinon des annonces peuvent citer des photos absentes, et l'inverse). Le dépôt est monté en lecture seule, le volume en écriture ; ce qui a été ajouté depuis la photographie est retiré. **Effacés définitivement**, sans copie : les fichiers ajoutés depuis, les vignettes et le dossier `quarantaine/`. Le volume des sauvegardes est monté aussi : il porte le verrou commun, qui empêche une sauvegarde de photographier des fichiers à moitié rétablis, et le journal. Le mot de passe est repris du conteneur, sans s'afficher :
   ```bash
   VOL=$(docker inspect -f '{{range .Mounts}}{{if eq .Destination "/donnees/storage"}}{{.Name}}{{end}}{{end}}' "$(c sauvegarde)")
   DEPOT=$(docker inspect -f '{{range .Mounts}}{{if eq .Destination "/externe"}}{{.Source}}{{end}}{{end}}' "$(c sauvegarde)")
   VOLS=$(docker inspect -f '{{range .Mounts}}{{if eq .Destination "/sauvegardes"}}{{.Name}}{{end}}{{end}}' "$(c sauvegarde)")
   IMG=$(docker inspect -f '{{.Config.Image}}' "$(c sauvegarde)"); echo "$VOL $DEPOT $VOLS $IMG"      # quatre valeurs non vides
   BACKUP_RESTIC_PASSWORD=$(docker exec "$(c sauvegarde)" printenv BACKUP_RESTIC_PASSWORD) \
     docker run --rm -it --user 0:0 -e BACKUP_RESTIC_PASSWORD -v "$VOL":/donnees/storage -v "$DEPOT":/externe:ro -v "$VOLS":/sauvegardes \
     --entrypoint wisal-restauration "$IMG" fichiers --photographie IDENTIFIANT
   ```
6. **Contrôle avant redémarrage** : le nombre de tables et de lignes de chaque base est affiché à l'étape 4 et dans `/sauvegardes/journal.log`.
7. **Redémarrer** : Dokploy → Compose `wisal` → **Deploy** (il démarre `openfga`, puis `api`, `worker` et `umami` dans le bon ordre, et applique les migrations de la version publiée). Puis `wisal-admin` et `wisal-front` si leur version a changé. Recréer les vignettes, non sauvegardées, si l'étape 5 a été faite : terminal du service `api` → `node dist/scripts/stockage-reprise.js --appliquer`. Vérifications J0 n° 1, 2, 3, 10 et 13 ; ouvrir une cession privée et l'écran Statistiques ; nombre d'annonces et de comptes cohérent avec la date choisie.
8. **Quand tout est vérifié** : `docker exec -it "$(c sauvegarde)" wisal-restauration purger`. Les bases d'avant (`wisal_avant_…`) contiennent des données personnelles et prennent de la place : ne pas les garder. La même commande retire les copies de travail laissées par une opération interrompue (`…_restauration`, `…_essai`). Puis `wisal-sauvegarde`.

**Mauvaise photographie, ou restauration regrettée** (avant `purger`) : arrêter les services comme à l'étape 3, puis `docker exec -it "$(c sauvegarde)" wisal-restauration revenir` (taper `REVENIR`). Les bases d'avant la dernière restauration reprennent leur place, toutes ensemble ; celles qui sont retirées restent sous le nom `*_annulee_*` jusqu'à `purger`. Continuer à l'étape 4 (umami-init, Redis), puis à l'étape 7. Les **fichiers** ne reviennent pas : pour eux, l'instantané netcup de l'étape 2.

**Copie S3** au lieu du Storage Space : ajouter `--depot s3` à `liste` et `bases` ; pour les fichiers, ajouter aussi à `docker run` les variables `-e BACKUP_S3_ENDPOINT -e BACKUP_S3_BUCKET -e BACKUP_S3_PREFIX -e BACKUP_S3_ACCESS_KEY -e BACKUP_S3_SECRET_KEY` (exportées avant dans la session).

**Un seul fichier perdu** : dans le conteneur `sauvegarde`, `export RESTIC_PASSWORD="$BACKUP_RESTIC_PASSWORD"; restic -r /externe/wisal-restic --no-lock restore latest --host wisal --tag nocturne --target /sauvegardes/extrait --include /donnees/storage/private/…`, le recopier avec `docker cp`, puis supprimer `/sauvegardes/extrait`.

**Test mensuel, sans toucher à la production** : `docker exec "$(c sauvegarde)" wisal-restauration essai` restaure les trois bases dans des bases temporaires, compare le nombre de lignes de chaque table avec la production, affiche la durée, puis efface tout. Aucun service à arrêter ; la place libre est contrôlée avant. Noter la date et la durée.

**Répétition du 23/12/2026** (poste de développement, PostgreSQL 16.16 et restic 0.18.1, noms réels des bases) : base `wisal` créée par les 59 vraies migrations jusqu'à `0058`, PostGIS et 134 clés étrangères compris, 40 000 comptes, 200 000 lignes de journal ; vraie base OpenFGA 1.18.1 ; base `umami` avec son rôle, 150 000 visites. Sauvegarde, migration `0059`, comptes modifiés, droit supprimé, visites effacées, puis restauration des trois bases : **148 s** sur un poste très chargé, comptes identiques octet par octet, droits relus par OpenFGA, statistiques lisibles par le rôle `umami`, migration `0059` rejouée sans erreur. Les commandes `docker` de ce paragraphe et la durée réelle sur le serveur restent à vérifier (§ 16).

### 13.5 Restaurer sur un serveur neuf (perte totale)

1. Sections 2 à 8 sur le nouveau serveur avec **les mêmes** valeurs de variables (en particulier `JWT_SECRET`, `TOKEN_PEPPER`, `UMAMI_APP_SECRET`, `UMAMI_ADMIN_PASSWORD` ; elles figurent aussi dans la sauvegarde du panneau Dokploy si elle est configurée) et `BACKUP_RESTIC_PASSWORD` = **la copie hors ligne de Marouane**.
2. Panneau netcup → Storage Space : autoriser l'**IP du nouveau serveur**, puis `bootstrap-ubuntu.sh --nfs-sauvegardes ADRESSE:/chemin` (même partage : le dépôt `wisal-restic` y est). Si le Storage Space est perdu aussi : la copie S3 (variables `BACKUP_S3_*`, option `--depot s3`).
3. **Version publiée** : celle qui tournait à la date de la sauvegarde, ou une plus récente, jamais une plus ancienne (historique de `versions.env`). Corriger au besoin par `versions.sh` (§ 12) avant le Deploy.
4. Premier **Deploy** du Compose : il crée les bases vides, le rôle `umami` (service `umami-init`) et le volume des fichiers. **Ne pas lancer de sauvegarde** et restaurer avant 03:30 UTC : une sauvegarde de cette base vide deviendrait la photographie la plus récente. Si c'est arrivé, choisir l'identifiant de la précédente avec `wisal-restauration liste`.
5. § 13.4 étapes 2 à 8, **fichiers compris** ; l'étape Redis est sans effet sur un serveur neuf. Le store d'autorisations restauré est retrouvé par son nom « wisal » au redémarrage de l'API ; ne rien saisir dans `OPENFGA_STORE_ID`.
6. `wisal-admin` → Deploy, `wisal-front` → Deploy, fichier Traefik, `wisal-doctor` avec l'IP du serveur, et enfin DNS vers la nouvelle IP.

Sans serveur du tout (lecture depuis un ordinateur) : installer restic (`winget install restic.restic`, `brew install restic`), récupérer le dossier `wisal-restic` (S3 : `restic -r s3:https://ENDPOINT/BUCKET/wisal-restic`), puis `restic -r CHEMIN snapshots`, `dump` ou `restore`.

### 13.6 Changer le mot de passe (rotation, fuite, départ d'un détenteur)

- **Rotation ordinaire** (départ d'une personne qui le connaissait) : dans le conteneur `sauvegarde`, `export RESTIC_PASSWORD="$BACKUP_RESTIC_PASSWORD"; restic -r /externe/wisal-restic key add` (saisir le nouveau mot de passe), `restic -r … key list`, puis `restic -r … key remove ID_DE_L_ANCIENNE` ; remplacer `BACKUP_RESTIC_PASSWORD` dans Dokploy et les 2 copies hors ligne ; Deploy ; `wisal-sauvegarde`. Le dépôt n'est pas réécrit (la clé maîtresse ne change pas).
- **Fuite suspectée avec accès possible au dépôt** (ou prise de contrôle du serveur) : changer de mot de passe ne suffit pas (la clé maîtresse a pu être lue). Créer un **nouveau dépôt** : renommer l'ancien (`mv /srv/wisal/externe/wisal-restic /srv/wisal/externe/wisal-restic-ancien`), nouveau mot de passe (13.1), `wisal-sauvegarde` (crée le nouveau dépôt). Garder l'ancien dépôt le temps de la rotation (6 mois) puis le supprimer.
- Une copie S3 suit la même règle (un `key add/remove` par dépôt).

### 13.7 Mettre à jour restic

Dans `dokploy/sauvegarde/Dockerfile` : `RESTIC_VERSION` et les deux empreintes `RESTIC_SHA256_AMD64` / `RESTIC_SHA256_ARM64`, recopiées depuis le fichier `SHA256SUMS` de la [page de la version](https://github.com/restic/restic/releases) après vérification de sa signature (`gpg --verify SHA256SUMS.asc SHA256SUMS`, clé des mainteneurs `CF8F18F2844575973F79D4E191A6868BD3F7A907`). Lancer `tester-sauvegarde.sh` avec ce binaire, puis Deploy. Le format de dépôt v2 est stable : une nouvelle version relit les anciens dépôts.

### 13.8 Archives de l'ancien format (age, avant le 20/12/2026)

Les dossiers horodatés `AAAAMMJJ-HHMMSS` (fichiers `.age`) déjà présents restent restaurables avec la clé privée age (procédure dans l'historique Git de ce fichier) et sont effacés automatiquement après `BACKUP_RETENTION_DAYS` (14) jours sur le serveur et `BACKUP_REMOTE_RETENTION_DAYS` (60) jours sur le Storage Space. Garder la clé privée age jusqu'à cette date, puis la détruire. Une copie S3 de l'ancien format (rclone) n'est plus nettoyée automatiquement : supprimer le préfixe `wisal/` du bucket après 60 jours.

### 13.9 Contrôle externe (obligatoire avant l'ouverture)

Les alertes de sauvegarde, de la supervision et du worker partent toutes du serveur, par Resend. Si le serveur ou Resend tombe, ou si le quota d'e-mails est atteint (partagé avec la recette), personne n'est prévenu. Un contrôle externe fonctionne à l'envers : la sauvegarde l'appelle quand elle a **réussi**, et c'est lui qui écrit s'il n'entend plus rien.

1. Créer un compte sur un service de ce type, par exemple [Healthchecks.io](https://healthchecks.io) (logiciel libre, offre gratuite ; vérifier à l'inscription qu'elle convient à un site commercial), avec votre adresse hors `wisal.ma`.
2. Ajouter un contrôle « Wisal sauvegarde » : période **1 jour**, délai de grâce **3 heures**.
3. Copier son adresse `https://…` dans Dokploy → Compose `wisal` → *Environment* → `BACKUP_PING_URL`, puis Deploy. Qui connaît cette adresse peut simuler une réussite : ne pas la publier.
4. Lancer `wisal-sauvegarde` : le journal écrit « contrôle externe prévenu de la réussite » et le service passe au vert.

L'appel ne transmet aucune donnée de Wisal. S'il échoue, la sauvegarde reste valable et le journal le note.

## 14. Journaux, supervision, mises à jour

- **Journaux** : chaque service → onglet *Logs* (rotation 5 × 10 Mo par conteneur). *Monitoring* : mémoire et CPU.
- **Supervision sur le serveur** : service `supervision` du Compose (détails ci-dessous, § 14.1 à 14.4).
- **Sonde externe** (hors du serveur) : **obligatoire avant l'ouverture**, voir § 14.3 et § 13.9. **Disques** : alerte quotidienne à 80 et 90 % (§ 14.4).
- **Mises à jour de Dokploy** : Web Server → *Updates* → lire les notes de version → mettre à jour **après un instantané netcup**, hors heures de pointe. Une fois par mois.
- **Système** : correctifs de sécurité automatiques ; redémarrer après les mises à jour du noyau (`sudo reboot` après instantané), un dimanche matin : tous les services redémarrent seuls.

### 14.1 Service `supervision` (Gatus) — décision du 22/12/2026

**Choix** : [Gatus](https://github.com/TwiN/gatus) v5.38.0 (licence Apache-2.0, comparatif dans `wisal-backend/docs/OPEN_SOURCE_REGISTER.md` § P5) : un seul binaire, **configuration en fichier versionné** dans ce dépôt (`dokploy/supervision/config.yaml`), aucune base externe. **Coût : aucun** (logiciel libre, même serveur, e-mails par le compte Resend existant). **Mémoire** : limite de 128 Mo ; environ 30 Mo annoncés par le projet (mesure réelle : § 16).

**Image** : `dokploy/supervision/Dockerfile` part de l'image officielle `twinproduction/gatus:v5.38.0`, **épinglée par son digest** `sha256:085ed63da963728965d00a3c78aa6167e3bf135218485b893201758e079e8415` (index multi-architecture, relevé le 22/12/2026 sur le registre Docker Hub), y copie `config.yaml` (Dokploy reclone le dépôt : rien n'est monté) et un `busybox` statique, lui aussi épinglé par digest, pour la seule sonde de santé du conteneur. Le service tourne **sans root** (utilisateur 65534), en lecture seule, sans capacité Linux, sur le seul réseau `default` (Internet et service `api` du Compose ; ni les bases, ni Traefik). **Mise à jour** : relever la nouvelle version sur https://github.com/TwiN/gatus/releases, lire les notes, remplacer tag et digest (`docker buildx imagetools inspect twinproduction/gatus:vX.Y.Z` ou l'onglet *Tags* de Docker Hub) dans le Dockerfile, PR (la CI construit et lance l'image : `tests/tester-supervision.sh`), puis Deploy.

**Sondes** (toutes les minutes) :

| Sonde | Adresse | Conditions |
|---|---|---|
| site | `https://wisal.ma` | code 200, < 3 s, certificat valable > 10 jours |
| api | `https://api.wisal.ma/health/live` | code 200, < 1,5 s, certificat > 10 jours |
| admin | `https://admin.wisal.ma` (redirection vers la connexion suivie) | code 200, < 3 s, certificat > 10 jours |
| media | `https://media.wisal.ma/sante` (route fixe du serveur `statique`, réponse « ok ») | code 200, corps « ok », < 1,5 s, certificat > 10 jours |
| api-interne | `http://api:4000/health/live` (réseau interne du Compose, sans Traefik) | code 200, < 1 s |
| api-pret | `http://api:4000/health/ready` (réseau interne) : base (`select 1`), Redis (`PING`), retard de l'outbox OpenFGA | code 200, corps `status`, `database`, `redis` et `outbox` = `ok`, < 2 s |
| openfga | même adresse, état `checks.openfga` : lecture du magasin des autorisations par l'API | égal à `ok` (alerte après 3 minutes) |
| worker | même adresse, état `checks.worker` | égal à `ok` (alerte après 5 minutes) |
| droits | même adresse, état `checks.outbox_echecs` | égal à `ok` (alerte après 5 minutes) |
| antivirus | port de ClamAV, `clamav:3310` | connexion acceptée (alerte après 10 minutes : ClamAV charge ses signatures pendant 5 minutes au démarrage) |

**worker rouge** : le worker ne s'est pas déclaré actif depuis 3 minutes (e-mails, codes de connexion, tâches planifiées). Il se relance seul après 15 minutes de blocage ; sinon Logs puis *Restart* du service `worker`. **droits rouge** : un droit d'accès n'a pas pu être appliqué après plusieurs essais ; terminal du service `api` → `node dist/scripts/outbox.js lister`, puis `rejouer` ou `acquitter`. Un seul e-mail par incident, la sonde redevient verte une fois la liste traitée. **antivirus rouge** : tous les dépôts de documents sont refusés. Depuis le 24/12/2026, un état absent ou illisible compte comme une panne : avec une API antérieure à la migration 0059, ces deux sondes sont rouges en permanence ; de même **openfga** tant que l'API n'expose pas `checks.openfga`.

| Panne | Ce que répond l'API | Alerte |
|---|---|---|
| PostgreSQL coupé | `database: ko`, code 503 (`select 1` à chaque appel, 1 s au plus) | **api-pret**, après 3 échecs ; l'e-mail nomme `database`. **openfga** (qui range ses données dans PostgreSQL) et **droits** suivent |
| Redis coupé | `redis: ko`, code 503 (`PING` à chaque appel) | **api-pret**, après 3 échecs ; l'e-mail nomme `redis`. **worker** suit |
| Worker arrêté ou bloqué | `worker: ko` au plus 3 minutes après, code 200 | **worker**, après 5 échecs ; puis **api-pret** si un droit attend depuis plus de 5 minutes |
| Message d'outbox refusé (10 essais) | `outbox_echecs: a_traiter`, code 200 | **droits**, après 5 échecs |
| OpenFGA coupé | `openfga: ko`, code 200 (la lecture publique continue) ; si un droit attend depuis 5 minutes, aussi `outbox: en_retard`, code 503 | **openfga**, après 3 échecs, même sans droit en attente ; puis **api-pret** si un droit attend |
| Disque du serveur ou Storage Space à 80 %, puis 90 % | rien : mesuré par le service `sauvegarde`, une fois par jour (§ 14.4) | e-mail « Disque presque plein », puis « Disque plein », un par jour au plus |
| API arrêtée | pas de réponse | **api-interne**, **api-pret** et **openfga** après 3 échecs ; **worker** et **droits** après 5 minutes |

**Pourquoi Gatus n'interroge pas OpenFGA, PostgreSQL et Redis lui-même** : ils sont sur le réseau `backend`, sans Internet, et Gatus a besoin d'Internet pour ses sondes publiques et ses e-mails. L'y brancher ouvrirait un chemin d'Internet vers les bases. L'API, qui y est déjà, les lit à chaque appel, une fois par minute : c'est une mesure directe, pas un symptôme. Ces alertes partent de Gatus par le SMTP de Resend et ne dépendent ni du worker, ni de PostgreSQL, ni de Redis. Si l'API est arrêtée en même temps, **api-interne** alerte. Une base qui répond mais dont le disque se remplit est signalée autrement, une fois par jour (§ 14.4).

**Plusieurs e-mails à la fois** : commencer par **api-interne** (API arrêtée), puis **api-pret** (PostgreSQL ou Redis nommé). Les sondes `openfga`, `worker` et `droits` lisent l'état donné par l'API ; elles suivent quand l'API ou PostgreSQL est la vraie cause, et leurs e-mails le rappellent.

**Redéploiement** : le worker s'annonce arrêté, puis attend que la nouvelle API soit saine et exécute une première tâche. Le seuil de 5 minutes couvre ce délai (1 à 2 minutes estimées, à mesurer). Une construction n'arrête rien : elle a lieu avant. La sonde `antivirus` vérifie que ClamAV accepte une connexion, pas qu'il analyse un fichier.

Lecture : **api rouge et api-interne verte** = problème de Traefik, de DNS ou de certificat ; **les deux rouges** = l'API elle-même (Dokploy → Compose → *Logs* du service `api`). **api-pret rouge seule** (22/12/2026) : l'API répond mais une dépendance manque ; l'e-mail la nomme parmi les conditions en échec ; détail : `https://api.wisal.ma/health/ready` (navigateur, ou `wisal-doctor` qui cite les vérifications en échec) répond `{"status":"degraded","checks":{"database":"ok|ko","redis":"ok|ko","outbox":"ok|ko|en_retard"}}`. `outbox: en_retard` = un message de droits OpenFGA attend depuis plus de `HEALTH_OUTBOX_MAX_LAG_S` secondes (300 par défaut) : **worker arrêté** ou OpenFGA injoignable (Logs des services `worker` et `openfga`). Si Redis est en panne, l'API continue de servir la lecture publique (limites de tentatives suspendues et journalisées), mais refuse la connexion et les codes de vérification en 503 (décision du 22/12/2026, `wisal-backend/docs/00-decisions.md`). En recette, les mêmes sondes visent `test.`, `api-test.`, `admin-test.` et `media-test.wisal.ma` (adresses de `dokploy/recette/env.exemple`). Le seuil de 10 jours sur le certificat laisse le temps d'agir : Traefik renouvelle 30 jours avant l'échéance.

**Historique** : SQLite sur le volume nommé `supervision` (quelques Mo : 100 derniers résultats et 50 événements par sonde, disponibilité 24 h / 7 j / 30 j), conservé aux redéploiements. Le stockage en mémoire a été écarté : chaque Deploy du Compose effacerait l'historique et les taux de disponibilité. Perdre ce volume n'a aucune conséquence sur Wisal (il n'est pas sauvegardé).

**Alertes** : par e-mail, via le SMTP de Resend (`smtp.resend.com:465`, utilisateur `resend`, mot de passe = `RESEND_API_KEY`, expéditeur = `EMAIL_FROM`), à `SUPERVISION_ALERT_EMAIL`, après **3 échecs consécutifs** (3 minutes), puis un message « resolved » après 2 succès. Les messages de Gatus sont en anglais (« Alert triggered » / « Alert resolved ») avec le nom de la sonde et les conditions en échec. Identifiants uniquement par variables (`${…}` remplacées au démarrage, jamais écrites dans `config.yaml`). `SUPERVISION_ALERT_EMAIL` vide : Gatus ignore l'alerte (journal « Ignoring provider=email »), les sondes continuent. Choisir de préférence une boîte **hors `wisal.ma`** (si le domaine ou Resend tombe, l'alerte doit encore arriver ailleurs) et noter qu'une panne de Resend empêche aussi ces alertes : d'où la sonde externe du § 14.3.

### 14.2 Consulter le tableau de bord (tunnel SSH, non publié)

Le tableau de bord **n'est pas exposé sur Internet** : pas de domaine, pas de port publié, pas sur le réseau de Traefik. Pour le consulter depuis votre ordinateur :

```bash
# 1. Sur le serveur (ssh wisal@IP_DU_SERVEUR) : adresse du conteneur sur le réseau du Compose
docker inspect -f '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}' "$(docker ps -qf name=supervision | head -n 1)"
# 2. Sur votre ordinateur, laisser tourner (remplacer ADRESSE par la réponse ci-dessus), puis ouvrir http://localhost:8080
ssh -N -L 8080:ADRESSE:8080 wisal@IP_DU_SERVEUR
```

L'adresse change à chaque redéploiement : refaire l'étape 1. Si la recette tourne aussi, `docker ps -f name=supervision` liste deux conteneurs : prendre celui du projet voulu. **Publier un jour `statut.wisal.ma`** (page d'état) : brancher le service sur `dokploy-network` avec un alias `wisal-supervision`, ajouter un routeur ``Host(`statut.wisal.ma`)`` dans `traefik/wisal.yml` avec `wisal-securite`, `wisal-noindex` et **`wisal-admin-ip`** restreint à vos adresses (sinon tout Internet voit l'état et les temps de réponse), plus l'enregistrement DNS ; mettre à jour `tests/verifier-config.py` (il refuse aujourd'hui `dokploy-network` pour ce service).

### 14.3 Limites d'une sonde sur le même serveur, et sonde externe gratuite

Gatus tourne **sur le serveur qu'il surveille**. Il ne voit donc pas : une **panne complète** du serveur (arrêt, noyau, disque plein qui bloque Docker, incident netcup) — il tombe avec le reste et ne peut rien envoyer ; une **coupure réseau** du centre de données ou un problème de **DNS public / Cloudflare** — il joint le serveur par l'intérieur (même machine) et peut répondre « tout va bien » alors que personne d'autre n'y accède ; le **pare-feu netcup** (SCP) mal réglé ; une panne de **Resend** (pas d'alerte). Il reste utile pour la lenteur, une API arrêtée, un conteneur qui redémarre en boucle, un certificat qui ne se renouvelle pas.

**Complément gratuit, hors du serveur (obligatoire avant l'ouverture)** : un service de sonde hébergé avec une offre gratuite (par exemple [Better Stack Uptime](https://betterstack.com/uptime) ou [UptimeRobot](https://uptimerobot.com) ; **vérifier à l'inscription** que l'offre gratuite autorise un site commercial et envoie des e-mails) avec deux sondes HTTPS toutes les 3 à 5 minutes : `https://wisal.ma` et `https://api.wisal.ma/health/live`, alerte vers la même adresse que `SUPERVISION_ALERT_EMAIL`. Aucune installation, aucun secret Wisal à confier. Les deux se complètent : la sonde externe détecte « Wisal injoignable depuis Internet », Gatus indique quel maillon est en cause.

### 14.4 Disque

Le service `sauvegarde` mesure les disques **chaque jour** au début de la sauvegarde (03:30 UTC), même si celle-ci est ensuite refusée ou échoue, et sans jamais l'empêcher (décision du 24/12/2026). **80 %** : avertissement « Disque presque plein ». **90 %** : alerte « Disque plein ». Un seul e-mail par jour, pour les deux disques, à `BACKUP_ALERT_EMAIL` ; s'il est refusé par Resend, nouvel essai au passage suivant. Les valeurs sont écrites chaque jour dans `/sauvegardes/journal.log`.

| Mesuré | Comment | Limite |
|---|---|---|
| Disque du serveur | `df` sur `/sauvegardes`, volume Docker : occupation du disque qui porte Docker, donc aussi PostgreSQL, les fichiers, les images et les journaux | si Docker était un jour sur un autre disque que le système, celui du système ne serait pas vu |
| Storage Space | `df` sur `/externe`, seulement si le partage est monté ; s'il ne répond plus en 20 secondes, c'est écrit au journal et signalé par e-mail, et la sauvegarde se fait sans lui : sur le second stockage S3 s'il existe, sinon sur le serveur, sauf si son disque est à 90 % ou plus (aucune sauvegarde cette nuit-là, alerte) | la valeur est celle qu'annonce le serveur NFS de netcup : à comparer une fois au panneau CCP |
| **Non mesurés** | second stockage S3 ; nombre de fichiers (inodes) ; un remplissage en quelques heures, entre deux passages | `wisal-doctor` (§ 20) à la demande |

**Que faire** : sur le serveur, `df -h /` puis `docker system df`. À libérer dans l'ordre : cache de construction (`docker builder prune`, souvent le plus gros ; il contient le code des dépôts, ne jamais le publier), images inutilisées (`docker image prune -a`, en sachant que l'image gardée pour `--revenir` part aussi), bases `*_avant_*` d'une restauration terminée (`wisal-restauration purger`), cache du site. Storage Space : baisser `BACKUP_KEEP_MONTHLY`, ou l'agrandir. Ne jamais supprimer un fichier de `/var/lib/docker` à la main.

### 14.5 Images externes et processeurs (chaque mois)

Toutes les images externes (PostGIS, Redis, OpenFGA, ClamAV, Caddy, PostgreSQL, Umami, Gatus) sont épinglées par **empreinte** : deux Deploy de la même version donnent les mêmes images. En contrepartie, leurs correctifs de sécurité n'arrivent plus seuls. Une fois par mois : pour chaque ligne `image:` ou `FROM` portant `@sha256:`, lire la nouvelle empreinte (`docker buildx imagetools inspect redis:7.4-alpine --format '{{.Manifest.Digest}}'`, ou l'onglet *Tags* de Docker Hub), la remplacer dans `dokploy/` et `secours-caddy/`, ouvrir une PR, essayer en recette, puis Deploy après une sauvegarde. Changer de version majeure de PostgreSQL ou de Redis n'est pas une mise à jour mensuelle. Les signatures de ClamAV, elles, se mettent à jour toutes seules. Les images de l'API, du site et de l'admin partent de `node:22`, non épinglée, dans leurs propres dépôts.

Limites de processeur (8 cœurs) : `api` 3, `worker` 2, `clamav` 2, `sauvegarde` 2. À ajuster après mesure (`docker stats`).

**Mémoire** (décision du 23/12/2026 : l'API passe de 768 Mo à **1 Go**, pour accepter les vidéos 4K et ne plus faire attendre une photo pendant une conversion). Plafonds, en Mo :

| Service | Plafond | Service | Plafond |
|---|---:|---|---:|
| clamav | 3072 | umami | 512 |
| postgres | 1536 | sauvegarde | 512 |
| **api** | **1024** | redis | 384 |
| wisal-front | 768 | statique | 128 |
| openfga | 512 | supervision | 128 |
| worker | 512 | wisal-admin | 512 |

| Situation | Somme des plafonds | Sur 16 Go (16 384 Mo) |
|---|---:|---|
| Production | **9 600** | reste environ 6,7 Go pour le système, Dokploy et les constructions |
| Production + Photon (2 Go) | 11 648 | reste environ 4,7 Go |
| Production + recette | 19 200 | dépasse de 2,8 Go (c'était déjà 18 688 avant ce changement) |

Un plafond n'est pas une réservation : la production et la recette tiennent ensemble tant que tous les services n'atteignent pas le leur en même temps, et l'usage courant de la recette est estimé à 5 Go. Les 256 Mo de plus ne servent que pendant un envoi. La recette garde la même valeur que la production, car c'est le même code qui répartit cette mémoire. Règles : arrêter la recette hors des séances de test ; ne pas y laisser Photon ; pas de construction ni de CI sur le serveur (plafond du runner : 6 Go) pendant un essai de charge. Le fichier d'échange de 4 Go amortit un pic, il ne remplace pas ces règles. À mesurer sur le serveur (§ 16, n° 8).

L'ordre compte : ce Compose à 1 Go doit être en service **avant ou en même temps** que l'API qui utilise les nouvelles bornes. Le même Deploy fait les deux. Pour un retour du Compose à 768 Mo, revenir d'abord à une API qui a les anciennes bornes.

## 15. Carte de secours et Photon (facultatif, par l'intégrateur)

Tant que les clés Google sont dans le quota gratuit, ces deux briques peuvent attendre.

- **Carte PMTiles** (`tiles.wisal.ma`) : construite **sur l'hôte**, hors Dokploy, par `maps/build-morocco.sh` dans `/srv/wisal/maps/public` (monté en lecture seule dans `statique`). En SSH (`wisal`) : cloner le dépôt `wisal-deploy` dans `/opt/wisal/wisal-deploy` (clé de déploiement GitHub en lecture seule), lancer `maps/build-morocco.sh`, puis installer le minuteur `maps/systemd/` (mise à jour mensuelle). Renseigner ensuite `TILES_PUBLIC_URL=https://tiles.wisal.ma/current.pmtiles` → Deploy. Détails : `wisal-backend/docs/10-cartes.md`.
- **Photon** (adresses de secours) : importer l'index (procédure `photon/README.md`, en remplaçant `docker compose -f secours-caddy/docker-compose.yml` par `docker compose -p <nom du projet Dokploy> -f /etc/dokploy/compose/<nom>/code/dokploy/docker-compose.yml`), puis ajouter `COMPOSE_PROFILES=secours` aux variables → Deploy.

## 16. Points à vérifier sur le serveur réel (non testables avant)

Validés hors serveur : syntaxe et contenu du compose (`docker compose config`), simulation du routage Traefik, commande de démarrage de l'API (publication du modèle, arrêt en cas d'échec), publication idempotente du modèle contre un vrai OpenFGA, serveur statique (vrai Caddy), sauvegarde incrémentale et restauration (vraie base, vrai restic 0.18.1), scripts (shellcheck). À confirmer au premier déploiement :

1. Le Traefik de Dokploy (v3.6) charge `wisal.yml` sans erreur (Dokploy → Traefik → *View Logs* : aucune ligne « error » citant `wisal`) et délivre les 6 certificats.
2. Les noms `wisal-front` / `wisal-admin` (services Swarm) et `wisal-api` / `wisal-statique` (alias du Compose) se résolvent depuis Traefik et depuis le worker (sinon « Bad Gateway » : vérifier l'App Name exact, 7.2).
3. API et worker démarrent en **lecture seule** (`read_only`) ; sinon le journal l'indique : retirer `read_only: true` de ces deux services et prévenir l'équipe.
4. Le premier démarrage crée le volume `storage` avec le propriétaire 1000 (l'API démarre avant `statique` et `sauvegarde`) : une photo publiée doit s'afficher sur media.
5. La sauvegarde atteint le bucket S3 (fournisseur réel) ou le Storage Space (droits NFS : l'utilisateur 1000 doit pouvoir écrire ; sinon `chown 1000:1000` sur la racine du partage). L'image `sauvegarde` télécharge restic depuis GitHub à la construction (empreinte vérifiée) : construction non testée ici faute de démon Docker.
6. Dokploy n'ajoute pas de suffixe aux App Names `wisal-front` / `wisal-admin`.
7. La limite de débit du site (50/s, pointes 150) ne gêne pas une navigation normale (sinon augmenter `average`/`burst` dans `wisal.yml`).
8. Mesures réelles de mémoire (`docker stats`), recette allumée puis éteinte, pour ajuster les limites (§ 14.5) ; mémoire de l'API pendant l'envoi d'une vidéo 4K et de photos en même temps, sans redémarrage du conteneur.
9. La construction de l'API depuis le dépôt privé (`context: https://github.com/bicher20/wisal-backend.git#production` + secret `GIT_AUTH_TOKEN`) réussit dans Dokploy (onglet *Deployments* du Compose : la ligne `load git source` doit aboutir). En cas de refus d'authentification : vérifier `WISAL_GITHUB_TOKEN` (expiré ? accès à `wisal-backend` ? *Contents : Read-only*), puis la version de Docker du serveur (BuildKit ≥ 0.13). Contournement provisoire : dans Dokploy, faire pointer le Compose sur un fichier où `build.context` est un dossier cloné sur le serveur (`/opt/wisal/wisal-backend`, mis sur la branche `production`), à signaler à l'équipe.
10. **Supervision** (validée hors serveur : image construite et lancée avec le même durcissement par la CI, `tests/tester-supervision.sh`) : le service `supervision` est *healthy* ; depuis le tableau de bord (tunnel, § 14.2), les 10 sondes sont vertes. Les sondes HTTPS passent par l'adresse publique **depuis le serveur lui-même** : si elles échouent toutes (délai dépassé) alors que le site répond depuis l'extérieur, le retour vers sa propre IP publique (« hairpin ») est bloqué ; la sonde interne `api-interne` reste alors seule valable, à signaler à l'équipe.
11. Si la liste d'IP de l'admin (`wisal-admin-ip`) est restreinte, la sonde `admin` reçoit 403 : ajouter l'adresse sous laquelle Traefik voit le serveur (lue dans le journal d'accès de Traefik ou testée avec `curl -sI https://admin.wisal.ma` depuis le serveur) ou accepter cette sonde en rouge.
12. Alerte de bout en bout : arrêter le service `api` (Dokploy → Compose → *Stop* sur `api`, hors heures de pointe) ; un e-mail « api: Alert triggered » doit arriver à `SUPERVISION_ALERT_EMAIL` en 3 à 4 minutes (sinon : journal du service `supervision`, ligne `configuredProviders=[email]` au démarrage, et quota Resend), puis « Alert resolved » après le redémarrage.
13. Mémoire réelle du service `supervision` (`docker stats`), à comparer à la limite de 128 Mo.
14. Vidéos de la médiathèque et sous-titres (lot L-VIDEO, 22/12/2026 ; serveur statique validé par `tests/tester-statique.sh`, joué aussi en CI) : `curl -sI -H 'Origin: https://wisal.ma' https://media.wisal.ma/cms/<uuid>.vtt` renvoie `access-control-allow-origin: https://wisal.ma` et `content-type: text/vtt` (Traefik et Cloudflare ne doivent ni retirer ces en-têtes ni mettre en cache une réponse sans tenir compte de `Vary: Origin`) ; sur une page avec une vidéo sous-titrée, la vidéo se lit et la piste « Français » s'affiche.
15. Sonde `api-pret` (`/health/ready`, 22/12/2026) : verte une fois l'API déployée à une version qui contient la route (avant : 404, sonde rouge). Arrêter le service `worker` puis créer un droit (ex. ajout d'un membre) : la sonde passe au rouge (`outbox` en retard) après `HEALTH_OUTBOX_MAX_LAG_S` (300 s) + 3 minutes, puis revient au vert au redémarrage du worker. Le comportement de l'API quand Redis est arrêté (lecture servie, connexion refusée en 503) est testé en CI avec un Redis simulé, pas sur le serveur.

16. Mesure d'audience : les services `umami-init` (base `umami`) puis `umami-admin` (mot de passe administrateur) se terminent en « exited (0) » ; `umami` est « healthy » ; `https://stats.wisal.ma` demande la connexion Cloudflare Access ; `https://stats.wisal.ma/api/send` répond 403 ou la page Access ; l'écran Statistiques de l'admin affiche des chiffres après une visite du site (non testé ici : image Umami non téléchargeable dans l'environnement de développement).

17. Contrôle de la place libre par la restauration (lu par PostgreSQL avec `df`). Restauration (§ 13.4) : la suite complète en **recette**, commandes `docker` comprises, avec la durée ; `wisal-restauration essai` en production ; droits du Storage Space pour la lecture par root (étape 5 : un partage NFS avec *root squash* peut refuser ; copier alors d'abord le dossier `wisal-restic` sur le serveur, avec l'utilisateur 1000).
18. `preparer-api.sh` (§ 11.1) en recette : construction, migration, image gardée, `--revenir` ; lecture de `/etc/dokploy/compose/…` et de son `.env` par l'utilisateur `wisal` (sinon `sudo`) ; une migration volontairement fausse doit laisser l'ancienne API en ligne.
19. Sonde du worker : `healthy` en moins de 2 minutes après un Deploy ; `docker exec … ls -l /tmp/worker-sante` montre une heure récente ; `docker stop` du worker dure moins de 35 s et finit sans arrêt forcé.
20. Sondes `worker`, `droits` et `antivirus` vertes ; aucune alerte pendant un redéploiement complet (mesurer la durée où `worker` reste rouge, seuil 5 minutes) ; alerte reçue après `docker stop` du worker. Contrôle externe des sauvegardes (§ 13.9) au vert après la première nuit, puis en alerte si l'on suspend la sauvegarde un jour.
21. Fusion d'urgence d'une PR par `--admin` avec la protection de `main` : à essayer une fois, à froid.

## 17. Recette (cocher avant la mise en ligne)

- [ ] VPS 2000 G12.5 Nuremberg, Ubuntu 24.04, clé SSH ; pare-feu SCP 22/80/443 ; instantané initial
- [ ] `bootstrap-ubuntu.sh --dokploy` passé ; `ssh wisal@…` OK, root refusé
- [ ] DNS Cloudflare (7 enregistrements A en « DNS only » + CAA) propagés
- [ ] Dokploy : compte admin, **2FA**, `deploy.wisal.ma` en HTTPS, **port 3000 désactivé**, option A ou B de 5.4 choisie
- [ ] GitHub App limitée aux 3 dépôts
- [ ] Compose `wisal`, applications `wisal-front` et `wisal-admin` (App Names exacts), Update Config « start-first / rollback »
- [ ] Variables saisies (secrets uniques, `openssl rand -hex 32`) ; `env.exemple` jamais copié tel quel
- [ ] Journal de l'API : ligne `authz-sync` ; super admin créé avec 2FA ; pas d'« Accès refusé »
- [ ] `wisal.yml` installé ; 6 certificats délivrés
- [ ] Textes légaux publiés par `seed-legal` (v1 validée par le client le 21/12/2026, FR + AR), relecture par un avocat demandée
- [ ] `wisal-doctor` : **WISAL PRÊT** sur le serveur et depuis l'ordinateur (§ 20)
- [ ] Vérifications J0 1 à 22 passées (SSL Labs A/A+, Resend, carte Google, CMI test, sauvegarde externe, restauration)
- [ ] Restriction IP ajoutée à la clé Google « serveur »
- [ ] Mot de passe des sauvegardes (`BACKUP_RESTIC_PASSWORD`) en 2 copies hors ligne ; `wisal-sauvegarde --verifier` réussi ; sauvegarde du panneau Dokploy configurée (si S3)
- [ ] Supervision : service `supervision` *healthy*, 10 sondes vertes (tableau de bord par tunnel SSH, § 14.2), `SUPERVISION_ALERT_EMAIL` renseignée et alerte de test reçue puis résolue (§ 16 n° 12)
- [ ] **Obligatoire** : sonde externe du site et de l'API (hors du serveur, § 14.3), alerte de test reçue
- [ ] **Obligatoire** : contrôle externe des sauvegardes (`BACKUP_PING_URL`, § 13.9), au vert
- [ ] Parcours A du § 11.4 suivi en recette, puis en production (partenaires saisis avant le site)
- [ ] Restauration complète répétée en recette (§ 13.4), durée notée
- [ ] Disques : `grep -E 'disque du serveur|stockage externe' /sauvegardes/journal.log` donne les mêmes valeurs que `df -h` sur le serveur et que le panneau CCP (§ 14.4)
- [ ] Déclaration CNDP (transfert vers l'Allemagne) ; numéros des récépissés CNDP ajoutés à la politique de confidentialité ; ICE et IF renseignés (Paramètres › Société et contact) ; relecture d'avocat (points prioritaires : `wisal-backend/docs/legal/NOTE-VALIDATION.md`)
- [ ] Paiement CMI passé en production (section 8.6) : paiement réel puis remboursement
- [ ] Durée de conservation du journal des e-mails validée par le conseil (Paramètres → `emails.retentionMonths`, 12 mois par défaut)

## 18. Environnement de recette test.wisal.ma

Une copie de Wisal **sur le même serveur**, pour tester une version (ou une branche) avec des données d'exemple avant de la publier. Fichiers : `dokploy/recette/` (`env.exemple`, `README.md`) et `dokploy/traefik/wisal-recette.yml`. Le Compose est **le même fichier** que la production (`dokploy/docker-compose.yml`) : seules les variables changent, donc la recette teste exactement ce qui partira en production.

| | Production | Recette |
|---|---|---|
| Services Dokploy | Compose `wisal`, Applications `wisal-front`, `wisal-admin` | Compose `wisal-recette`, Applications `wisal-front-test`, `wisal-admin-test` |
| Adresses | wisal.ma, admin., api., media., tiles. | test.wisal.ma, admin-test., api-test., media-test., stats-test. |
| Base, Redis, fichiers | volumes du projet `wisal` | volumes **séparés** (autre projet Compose) |
| Alias réseau / images | `wisal-api`, `wisal-statique`, `…:dokploy` | `wisal-api-test`, `wisal-statique-test`, `…:dokploy-test` (`WISAL_SUFFIXE=-test`) |
| E-mails | vrais destinataires | **tous** vers `EMAIL_REDIRECT_TO`, objet « [Recette → adresse d'origine] » |
| Données | réelles | **d'exemple** (`DEMO_DATA_ALLOWED=true`), supprimables en un clic |
| Paiement CMI | test puis production | **test uniquement** |
| Indexation | indexé | `X-Robots-Tag: noindex` sur tous les noms |
| Accès | public | **Cloudflare Access** sur test., admin-test. et stats-test. ; api-test. et media-test. publics (appelés par le navigateur) |
| Connexion Google | active | désactivée (`GOOGLE_CLIENT_ID` vide) |
| Sauvegardes | `/srv/wisal/externe/wisal-restic`, 7/4/6 | `/srv/wisal/externe/recette/wisal-restic`, 3/2/1 |
| Supervision (§ 14) | sondes de wisal.ma, api., admin., media. ; alertes à `SUPERVISION_ALERT_EMAIL` | sondes des adresses `-test` ; **aucune alerte** (`SUPERVISION_ALERT_EMAIL` vide) |

**Pourquoi des noms à un seul niveau** (`api-test.wisal.ma` et non `api.test.wisal.ma`) : le certificat gratuit de Cloudflare couvre `*.wisal.ma`, pas `*.test.wisal.ma`. **Pourquoi l'API de recette reste publique** : le navigateur l'appelle depuis test.wisal.ma ; une page protégée par Access ne peut pas appeler une API protégée par Access sans session ouverte sur chaque nom. Elle ne contient que des données d'exemple, et un inconnu ne peut pas activer de compte : les codes de confirmation partent tous vers `EMAIL_REDIRECT_TO`.

**Mise en place** (Marouane, 45 min), **avant la production** : serveur prêt (étapes 1 à 6 du guide) et GitHub relié (étape 7, point 1). Place dans l'ensemble : § 11.4, parcours A.
1. Secrets : `bash scripts/generer-secrets.sh --recette` (valeurs **différentes** de la production).
2. Cloudflare → DNS : A `test`, `admin-test`, `api-test`, `media-test`, `stats-test` → IP_DU_SERVEUR, **DNS only** au départ.
3. Sur le serveur : `sudo install -d -o 1000 -g 1000 /srv/wisal/externe/recette && sudo touch /srv/wisal/externe/recette/.wisal-externe` (dépôt de sauvegarde séparé sur le Storage Space).
4. Versions de recette : sur votre ordinateur, `bash scripts/versions.sh proposer --recette` (ou `… --recette backend=<branche ou commit à tester>`), `bash scripts/versions.sh pr --recette`, fusion et `git pull`, puis `bash scripts/versions.sh publier --recette` (branche `recette` des 3 dépôts ; un commit hors `main` est permis en recette).
5. Dokploy → **Projects** → **Create Project** `Wisal` s'il n'existe pas encore (la recette passe avant la production, qui utilisera le même projet), puis dedans *Create Service* → **Compose `wisal-recette`** : dépôt `wisal-deploy`, branche `main`, Compose Path `./dokploy/docker-compose.yml`, type Docker Compose, **Autodeploy désactivé**, *Domains* vide (détail : § 7.1). *Environment* : contenu de `dokploy/recette/env.exemple` puis, en dessous, le bloc 1 du fichier de secrets de recette. Remplacer ensuite les valeurs factices :
   - `WISAL_GITHUB_TOKEN` : le jeton de lecture créé à l'étape 7, point 1 (§ 6), le même que la production. Sans lui, la construction de l'API échoue ;
   - `EMAIL_REDIRECT_TO` : votre adresse ;
   - `RESEND_API_KEY` : Resend → *API Keys* → *Create* (permission **Sending access**, domaine `mail.wisal.ma`), la même que la production : quota partagé de 100 e-mails/jour en offre gratuite ;
   - `CMI_CLIENT_ID`, `CMI_STORE_KEY` : identifiants **de test** du CMI, ou vides s'ils ne sont pas arrivés (paiement par carte désactivé).
6. **Applications `wisal-front-test`** et **`wisal-admin-test`** (App Names exacts), comme § 7.2–7.3 mais branche **`recette`**, avec les Build-time Arguments `NEXT_PUBLIC_API_URL=https://api-test.wisal.ma`, `NEXT_PUBLIC_SITE_URL=https://test.wisal.ma`, `NEXT_PUBLIC_MEDIA_URL=https://media-test.wisal.ma` ; pour le site, *Environment* : `API_INTERNAL_URL=http://wisal-api-test:4000` + bloc 2 du fichier de secrets de recette.
7. *Traefik File System* → `dynamic/wisal-recette.yml` ← contenu de `dokploy/traefik/wisal-recette.yml`.
8. Deploy, un à la fois : `wisal-recette`, puis `wisal-admin-test`. Terminal du conteneur `api` de la recette (ci-dessous), connexion à l'admin, partenaires d'essai, puis Deploy de `wisal-front-test`.
   ```sh
   ids=$(node dist/scripts/authz-sync.js) && eval "$ids"   # identifiants OpenFGA, sinon les données d'exemple sont refusées
   node dist/scripts/seed-legal.js
   node dist/scripts/seed-demo-client.js       # données d'exemple (3 à 5 par catégorie, badge « Exemple »)
   cat /tmp/comptes-demo.txt && rm /tmp/comptes-demo.txt   # comptes de démonstration : les noter dans le gestionnaire de mots de passe
   node dist/scripts/create-super-admin.js --email prenom@wisal.ma --first Prénom --last Nom --phone 06XXXXXXXX
   ```
9. Une fois les 5 certificats obtenus (1 à 2 min) : DNS → `test`, `admin-test` et `stats-test` (tableau de la mesure d'audience, § 22) en **Proxied** ; Zero Trust → Access → application *Self-hosted* « Recette Wisal » avec les **trois** domaines `test.wisal.ma`, `admin-test.wisal.ma` et `stats-test.wisal.ma`, politique Allow (vos adresses e-mail) ; plus une application **Bypass** « Renouvellement recette » sur les chemins `.well-known/acme-challenge/` de ces trois domaines (comme à l'étape 6). Sans `stats-test`, `wisal-doctor --recette` ne peut pas répondre WISAL PRÊT.
10. Vérification : sur le serveur `bash ~/wisal-doctor.sh --recette`, depuis l'ordinateur `bash scripts/wisal-doctor.sh --depuis-mon-poste https://test.wisal.ma` → **WISAL PRÊT**.

**Utilisation** : tester une branche = `bash scripts/versions.sh proposer --recette front=<branche>` (convertie en commit), `pr --recette`, fusion, `git pull`, `publier --recette`, puis Deploy des services `-test` concernés. Une base de recette déjà remplie se met à jour par le parcours B du § 11.4 (`preparer-api.sh --recette`). Ne jamais changer la branche dans Dokploy (elle reste `recette`). Vider les données d'exemple : Admin de recette → bouton « Supprimer les données d'exemple » (ou `node dist/scripts/seed-demo-client.js --supprimer`). **Mémoire** : la recette ajoute environ 5 Go (ClamAV compris) ; l'arrêter (Dokploy → *Stop* sur les 3 services) en dehors des séances de test. Ne jamais copier la base de production dans la recette (loi 09-08 : données personnelles).

## 19. Runner GitHub Actions sur le serveur

Quand les minutes GitHub Actions sont épuisées (limite de 2 000 min/mois), la CI peut tourner **sur le serveur Wisal** grâce à un runner auto-hébergé, gratuit. Par défaut **rien ne change** : les workflows des 3 dépôts restent sur les machines de GitHub tant que la variable de dépôt `RUNNER` ne vaut pas `self-hosted`.

**Installation** (Marouane, 10 min par dépôt) :
1. Copier le script : `scp scripts/installer-runner-github.sh wisal@IP_DU_SERVEUR:~/`, puis `ssh wisal@IP_DU_SERVEUR`.
2. GitHub → `bicher20/wisal-backend` → *Settings* → *Actions* → *Runners* → **New self-hosted runner** → Linux → copier la valeur qui suit `--token` dans la commande `./config.sh` affichée (valable 1 heure, à usage unique).
3. `sudo bash ~/installer-runner-github.sh --depot wisal-backend` → coller le jeton quand il est demandé (il ne s'affiche pas).
4. GitHub → même dépôt → *Settings* → *Secrets and variables* → *Actions* → onglet **Variables** → *New repository variable* : `RUNNER` = `self-hosted`.
5. Recommencer 2 à 4 pour `wisal-front`, `wisal-admin` puis `wisal-deploy` (un runner par dépôt : les dépôts sont sous un compte personnel, qui n'a pas de runners partagés).
Retour aux machines de GitHub : supprimer la variable `RUNNER` (immédiat). Désinstaller : `sudo bash installer-runner-github.sh --depot … --desinstaller`. Suivi : `sudo journalctl -u github-runner-wisal-backend -f`.

**Ce que fait le script** : utilisateur dédié `github-runner` **sans sudo et hors du groupe docker** ; **Docker « rootless »** propre à cet utilisateur (profil AppArmor requis par Ubuntu 24.04) ; outils des tests préinstallés (ffmpeg, qpdf, poppler, jq, shellcheck, PyYAML) puisque le runner n'a pas sudo ; runner officiel **v2.338.0** vérifié par **empreinte SHA-256** (il se met ensuite à jour seul, depuis GitHub) ; service systemd `github-runner-<dépôt>` durci (`NoNewPrivileges`, `ProtectSystem=full`, `PrivateTmp`) et **plafonné** (6 Go de mémoire, 4 cœurs sur 8, priorité basse) — même plafond pour les conteneurs de test ; **nettoyage** de l'espace de travail, des conteneurs et volumes de test **avant et après chaque tâche**.

**Choix de sécurité** :
- **Groupe docker refusé** : il vaut un accès root à la machine ; le runner exécute le code des dépôts, il aurait donc la main sur les conteneurs et les données de production. Le Docker rootless du runner ne voit pas ceux de Dokploy.
- **Dépôts privés seulement** : le script refuse un dépôt public (vérifié auprès de GitHub). Les **PR venant d'un fork** ne tournent jamais sur le serveur (condition dans `runs-on` des workflows) et GitHub ne lance pas de workflow de fork sur un dépôt privé sans réglage explicite (*Settings* → *Actions* → « Fork pull request workflows » : laisser désactivé).
- **Charge** : la CI de l'API (tests sur PostgreSQL et Redis, ~10 min) passe sous le plafond ; éviter de lancer une CI pendant un pic de trafic ou un Deploy. En cas de doute : supprimer la variable `RUNNER`.

**Dans les workflows** (`.github/workflows/ci.yml` des 3 dépôts applicatifs et de `wisal-deploy`, `email-test.yml` de `wisal-backend`) :
```yaml
runs-on: ${{ vars.RUNNER == 'self-hosted' && (github.event_name != 'pull_request' || github.event.pull_request.head.repo.full_name == github.repository) && fromJSON('["self-hosted","wisal"]') || 'ubuntu-latest' }}
```
L'étape `sudo apt-get install ffmpeg qpdf poppler-utils` ne s'exécute que sur les machines de GitHub (`if: runner.environment == 'github-hosted'`). Contrôles : `bash tests/tester-runner.sh` (simulation, unité systemd, nettoyage réel, workflows) → `RUNNER_TEST_OK`.

## 20. wisal-doctor : vérification automatique

`scripts/wisal-doctor.sh` vérifie l'installation et dit, pour chaque problème, quoi corriger. Aucune valeur secrète n'est affichée (présence, longueur, cohérence seulement) : sa sortie peut être collée à Claude.

| Commande | Où | Vérifie |
|---|---|---|
| `bash scripts/wisal-doctor.sh --depuis-mon-poste https://wisal.ma` | votre ordinateur (Terminal, Git Bash) | ce qui se voit d'Internet |
| `bash ~/wisal-doctor.sh` | serveur (utilisateur `wisal`) | tout |
| `… --recette` / `--depuis-mon-poste https://test.wisal.ma` | | l'environnement de recette |
| `… --email-test adresse` | serveur | + envoi réel de 2 e-mails de test |
| `… --seulement dns,mail` | | seulement ces groupes |
| `… --ip IP_DU_SERVEUR` | ordinateur | IP de référence (sinon déduite du DNS de api.) |
| `… --sans-restic-check` | serveur | saute `restic check` (quelques minutes) |

| Groupe | Contrôles |
|---|---|
| `dns` | A des 7 noms vers l'IP du serveur ; nuage gris attendu sauf `deploy` (orange, Access) ; AAAA signalé ; CAA `letsencrypt.org` |
| `mail` | DKIM, SPF, MX de retour, DMARC de `mail.wisal.ma` ; webhook Resend joignable et protégé (requête non signée refusée) ; sur le serveur, **événement signé avec le vrai secret accepté** (204) ; `--email-test` |
| `tls` | certificat valide, nom, expiration (< 21 j : ⚠, < 7 j : ✘), émetteur attendu |
| `entetes` | HSTS ≥ 1 an, nosniff, Referrer-Policy, protection des cadres, CSP, site indexable, admin et recette non indexés, HTTP → HTTPS, www → nu, `/api/revalidate` en 403 |
| `ports` | depuis le poste : 3000, 3200, 4000, 5432, 6379, 8080–8082, 3310, 2322, 9000 fermés (témoin : 443 ouvert) ; sur le serveur : aucune écoute publique, port 3000 du panneau désactivé |
| `acces` | Cloudflare Access actif, **non contournable** par l'IP, chemin ACME non bloqué |
| `api` | `/health` (base, Redis), `/health/ready` (outbox, worker actif, droits non appliqués), carte de secours (facultative) |
| `services` | santé de postgres, redis, openfga, clamav, api, worker, statique, sauvegarde (+ photon si activé) ; PING Redis, `pg_isready`, sonde OpenFGA, ClamAV ; applications site et admin en ligne ; **version en service** comparée à `versions.env` (fichier `/app/VERSION` des images ; ℹ tant qu'elles ne le contiennent pas) |
| `env` | variables obligatoires présentes, ni d'exemple ni trop courtes, toutes différentes ; jetons identiques Compose ↔ site ; mot de passe restic ; secrets d'Umami autres que ceux de l'exemple ; adresses d'alerte et contrôle externe (obligatoires en production) ; `EMAIL_REDIRECT_TO`/`DEMO_DATA_ALLOWED` interdits en production, obligatoires en recette |
| `cmi` | configuré ou non, mode test/production cohérent avec la passerelle ; jamais en production dans la recette |
| `google` | appel réel Places (New) avec la clé serveur **depuis l'IP du serveur** (la clé ne sort pas du conteneur) ; IP non autorisée ou API non activée expliquées |
| `sauvegarde` | Storage Space monté et marqué, dernière réussite < 26 h, `restic check` |
| `systeme` | disque (⚠ 80 %, ✘ 90 %), mises à jour de sécurité automatiques et en attente, redémarrage requis, ufw, fail2ban |

Codes de sortie : 0 = **WISAL PRÊT**, 1 = points à corriger, 2 = mauvaise utilisation. Sans `dig`, le DNS est lu par DNS sur HTTPS (Cloudflare) ; sans `nc`, les ports sont testés par bash. Tests : `bash tests/tester-doctor.sh` (fonctions réelles sur serveur HTTP et certificats locaux, installation simulée tout verte puis chaque panne seule, aucune fuite de secret) → `DOCTOR_TEST_OK`.

**Claude et wisal-doctor** : Claude peut lancer lui-même le mode `--depuis-mon-poste` si son accès réseau autorise `wisal.ma` et ses sous-domaines (réglage des domaines autorisés de Claude) ; sinon Marouane colle la sortie.

## 21. Générer les secrets (macOS, Linux, Windows)

`scripts/generer-secrets.sh` (macOS, Linux, Git Bash sous Windows) écrit `wisal-secrets-AAAA-MM-JJ.env` (droits 600) : 10 secrets de 64 caractères hexadécimaux (256 bits) — `POSTGRES_PASSWORD`, `REDIS_PASSWORD`, `OPENFGA_PRESHARED_KEY`, `JWT_SECRET`, `TOKEN_PEPPER`, `API_INTERNAL_TOKEN`, `REVALIDATE_TOKEN`, `UMAMI_DB_PASSWORD`, `UMAMI_APP_SECRET`, `UMAMI_ADMIN_PASSWORD` — et `BACKUP_RESTIC_PASSWORD` (48 lettres et chiffres), en deux blocs prêts à coller (Compose, puis site). Aucun accès réseau ; jamais d'écrasement ; `--recette` pour la recette ; `--dossier CHEMIN` pour choisir le dossier. Les clés tierces (Resend, Google, CMI) ne se génèrent pas : le fichier dit où les obtenir. Tests : `bash tests/tester-secrets.sh` → `SECRETS_TEST_OK`.

**Windows sans Git Bash** — PowerShell (Windows PowerShell 5.1 ou PowerShell 7), coller ce bloc entier :
```powershell
$ErrorActionPreference = 'Stop'
$rng = [Security.Cryptography.RandomNumberGenerator]::Create()
function Hex32 { $b = New-Object byte[] 32; $rng.GetBytes($b); -join ($b | ForEach-Object { $_.ToString('x2') }) }
function MotDePasse { $c = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789'; $s = ''; $b = New-Object byte[] 1
  while ($s.Length -lt 48) { $rng.GetBytes($b); if ($b[0] -lt 248) { $s += $c[$b[0] % 62] } }; $s }
$f = Join-Path $HOME ("Documents\wisal-secrets-{0}.env" -f (Get-Date -Format 'yyyy-MM-dd'))
if (Test-Path $f) { throw "Le fichier $f existe déjà : il n'est jamais écrasé." }
$api = Hex32; $rev = Hex32
@"
# Wisal — secrets internes PRODUCTION. 2 copies HORS LIGNE. Ne jamais envoyer par e-mail ni chat.
# BLOC 1 — Dokploy → Compose « wisal » → Environment
POSTGRES_PASSWORD=$(Hex32)
REDIS_PASSWORD=$(Hex32)
OPENFGA_PRESHARED_KEY=$(Hex32)
JWT_SECRET=$(Hex32)
TOKEN_PEPPER=$(Hex32)
API_INTERNAL_TOKEN=$api
REVALIDATE_TOKEN=$rev
UMAMI_DB_PASSWORD=$(Hex32)
UMAMI_APP_SECRET=$(Hex32)
UMAMI_ADMIN_PASSWORD=$(Hex32)
BACKUP_RESTIC_PASSWORD=$(MotDePasse)
# BLOC 2 — Dokploy → Application « wisal-front » → Environment
API_INTERNAL_TOKEN=$api
REVALIDATE_TOKEN=$rev
"@ | Set-Content -Path $f -Encoding UTF8
icacls $f /inheritance:r /grant:r "$($env:USERNAME):F" | Out-Null
Write-Host "Secrets générés dans $f (accessible à vous seul). Faites 2 copies hors ligne."
```
Mêmes secrets que le script bash (contrôlé par `tests/tester-secrets.sh` ; générateur cryptographique du système, mot de passe sans biais par rejet des octets ≥ 248), droits limités à votre compte par `icacls`. Pour la recette, remplacer `wisal-secrets` par `wisal-recette-secrets`, « wisal » par « wisal-recette » et « wisal-front » par « wisal-front-test ».

## 22. Mesure d'audience (Umami) et Google Search Console

Décision et plan de marquage : `wisal-backend/docs/rubriques/statistiques.md`. Umami 3 (licence MIT), **sans cookie**,
dans le Compose (services `umami-init`, `umami`, `umami-admin`), base dédiée `umami` dans le PostgreSQL de Wisal
(rôle `umami` sans aucun droit sur `wisal` ni `openfga`), sauvegardée chaque nuit avec les autres bases
(`SAUVEGARDE_BASES`). Environ 300 Mo de mémoire (limite 512 Mo).

- **Collecte** : le site envoie à l'API (`https://api.wisal.ma/api/stats/collect`), qui filtre puis transmet à Umami
  par le réseau interne. Le `/api/send` d'Umami est **refusé depuis Internet** (routeur `wisal-stats-collecte` → 403).
- **Tableau natif** : `https://stats.wisal.ma` (équipe), derrière **Cloudflare Access** comme le panneau Dokploy.
- **Écran Statistiques** de l'admin : chiffres lus par l'API avec le compte `admin` d'Umami (`UMAMI_ADMIN_PASSWORD`).

### 22.1 Mise en service (une fois)

1. DNS : `stats` (A, IP du serveur) en « DNS only », puis **Proxied** après l'obtention du certificat (étape 6).
2. Cloudflare Zero Trust → Access → Applications → Add → Self-hosted : domaine `stats.wisal.ma`, politique *Allow*
   limitée aux adresses de l'équipe ; seconde application *Bypass* « Everyone » pour le chemin
   `.well-known/acme-challenge/` (renouvellement du certificat). Recette : `stats-test.wisal.ma`, déjà compris dans le § 18 (points 2 et 9).
3. Secrets : `UMAMI_DB_PASSWORD`, `UMAMI_APP_SECRET`, `UMAMI_ADMIN_PASSWORD` (bloc 1 de `scripts/generer-secrets.sh`).
4. Image épinglée : rien à faire, `env.exemple` et le Compose portent la vraie empreinte de la version 3.5.1.
5. Fichier Traefik `wisal.yml` recopié (routeurs `wisal-stats` et `wisal-stats-collecte`).
6. Vérifier : `bash scripts/wisal-doctor.sh --seulement stats,services,env` (✔ « Umami répond », « Collecte directe
   d'Umami fermée », « Mesure d'audience configurée »). Connexion à `https://stats.wisal.ma` : utilisateur `admin`,
   mot de passe `UMAMI_ADMIN_PASSWORD` (activer la double authentification d'Umami : Profil → 2FA).

Ne pas changer le mot de passe `admin` dans Umami (l'API ne pourrait plus lire les chiffres) : pour des accès
nominatifs, créer des utilisateurs « Lecture seule » dans Umami (Réglages → Utilisateurs). Pour la lecture par
clé plutôt que par mot de passe : Umami → Réglages → Clés d'API → `UMAMI_API_KEY`.

### 22.2 Mise à jour d'Umami

Après lecture des notes de version : sur le serveur, `bash ~/epingler-umami.sh 3.5.2` (la version voulue), coller la ligne
`UMAMI_IMAGE` affichée dans Dokploy, Deploy, puis reporter l'empreinte dans `env.exemple` et le Compose par une PR (Umami applique ses migrations au
démarrage ; instantané netcup avant, comme pour toute mise à jour).

### 22.3 Google Search Console (onglet Référencement)

1. search.google.com/search-console → Ajouter une propriété **Domaine** `wisal.ma` ; enregistrement TXT dans Cloudflare.
2. Sitemaps → `https://wisal.ma/sitemap.xml`.
3. console.cloud.google.com (projet Wisal) → activer **Google Search Console API** → Comptes de service → Créer
   (`wisal-statistiques`, aucun rôle) → Clés → Ajouter une clé → JSON.
4. Search Console → Paramètres → Utilisateurs et autorisations → Ajouter l'adresse `client_email` du JSON, **Restreint**.
5. Dokploy → Compose `wisal` → Environment : `GOOGLE_SEARCH_CONSOLE_CREDENTIALS=<contenu du JSON sur une ligne>` → Deploy.
   Supprimer le fichier téléchargé. L'admin (Statistiques → Référencement) affiche les données sous 2 à 3 jours.

### 22.4 Restaurer la base de la mesure d'audience

Elle est restaurée avec les autres au § 13.4. Seule (sans toucher aux comptes ni aux annonces), avec les raccourcis du
§ 13.4 étape 2 :

```bash
docker stop $(c umami)
docker exec -it "$(c sauvegarde)" wisal-restauration bases --bases umami --photographie IDENTIFIANT
docker start -a $(c umami-init); docker start $(c umami)
```

`umami-init` crée le rôle `umami` s'il manque (serveur neuf) : le lancer **avant** la restauration dans ce cas. Les tables
doivent appartenir au rôle `umami`, la commande le vérifie.

## Annexe A — Ancienne voie Docker Compose + Caddy (secours, non utilisée en production)

`secours-caddy/docker-compose.yml`, `secours-caddy/Caddyfile` et `secours-caddy/backup.sh` décrivent l'installation **sans Dokploy** (Caddy à la place de Traefik, `.env` à la racine du dépôt = variables de l'API (`wisal-backend/.env.example`) + `secours-caddy/env-deploiement.exemple`, `docker compose -f secours-caddy/docker-compose.yml --env-file .env up -d`, sauvegarde par cron, `authz-bootstrap` manuel). `WISAL_VERSION` y est obligatoire : recopier `WISAL_BACKEND_VERSION` de `versions.env`, jamais « latest ». Ils sont **conservés uniquement comme plan B** si Dokploy devenait inutilisable (ex. faille non corrigée) : ils portent les mêmes protections et ont été testés par l'audit de sécurité du 18/12. **Ne jamais faire tourner les deux voies sur le même serveur** (conflit sur les ports 80/443). Toute évolution de la production se fait dans `dokploy/`.

**PostGIS** : le compose Dokploy utilise directement PostGIS (image `wisal-postgres` = `postgis/postgis:16-3.5-alpine` + création de la base `openfga`) et la migration `0022_postgis` active l'extension. La procédure de passage d'une base existante `postgres:16-alpine` vers PostGIS (instantané, sauvegarde vérifiée, changement d'image sur le même volume, contrôles, retour arrière par `drizzle/rollback/0022-0024_postgis.down.sql`) reste dans `wisal-backend/docs/rubriques/postgis.md` et dans l'historique Git de ce fichier ; elle ne concerne pas une première installation.
