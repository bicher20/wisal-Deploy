# Sauvegardes incrémentales, maintenance de la base, corbeille réglable (#65, #66 — 20/12/2026)

Agent SAUVEGARDES. Procédures d'exploitation (mise en place J0, restauration, perte du serveur, rotation du mot de passe,
mise à jour de restic) : **`docs/09-deploiement.md` section 13**. Ce fichier consigne les décisions.

## Décisions
1. **restic** remplace l'archive age complète de chaque nuit (comparatif restic / Borg / Kopia : docs/09 § 13.0).
   Binaire officiel GitHub, version 0.18.1 **épinglée par empreinte SHA-256** (amd64 et arm64) dans
   `dokploy/sauvegarde/Dockerfile` ; la construction échoue si l'empreinte diffère.
2. **Un dépôt restic par destination** : netcup Storage Space (`/externe/wisal-restic`, décision du 18/12 conservée) et,
   si `BACKUP_S3_BUCKET` est renseigné, un S3 compatible (natif dans restic : rclone retiré de l'image). Plus aucune copie
   sur le disque du serveur (seul le cache restic et les vidages pendant la sauvegarde, effacés ensuite). Sans
   destination externe : dépôt de secours local, code 3, alerte, pas de témoin de réussite (même règle qu'avant).
3. **Chiffrement** : mot de passe du dépôt `BACKUP_RESTIC_PASSWORD` (≥ 24 caractères, valeur d'exemple refusée), généré
   par Marouane, **2 copies hors ligne**. Écart avec age, assumé et à confirmer : le serveur peut relire l'historique
   (≤ 6 mois) s'il est compromis ; aucun outil dédupliquant ne chiffre avec une clé publique seule (bupstash en bêta,
   Duplicacy payant). Tableau des menaces : docs/09 § 13.0.
4. **Contenu d'une photographie** : `pg_dump -Fc -Z0` des bases wisal, openfga et umami (mesure d’audience) (cohérent, non compressé pour que restic
   déduplique et compresse en zstd) + volume storage sans `*-sm.webp`, `*.tmp-*`, `quarantaine/`.
5. **Rotation GFS** 7 quotidiennes / 4 hebdomadaires / 6 mensuelles (`BACKUP_KEEP_*`), `forget --prune` chaque nuit,
   regroupement par hôte fixe « wisal » + étiquette « nocturne » (indépendant du nom du conteneur, qui change à chaque
   déploiement). Une photographie naît « incomplete » et ne devient « nocturne » qu'une fois entière : fichier illisible
   ou coupure, elle reste à part, et « latest » ne la choisit pas (26/12/2026).
6. **Vérifications** : chaque nuit, relecture complète des vidages depuis le dépôt (`restic dump | pg_restore -f /dev/null`) ;
   chaque dimanche (`BACKUP_CHECK_WEEKDAY`) `restic check --read-data-subset=5%` + restauration test de 20 fichiers tirés au
   hasard comparés octet par octet ; `wisal-sauvegarde --verifier` à la demande. Témoins `.derniere-reussite` (inchangé,
   lu par l'automatisation « Contrôle des sauvegardes » et le healthcheck) et `.derniere-verification`. Journal
   `/sauvegardes/journal.log`.
7. **Transition** : les anciennes archives age expirent selon l'ancienne règle (14 j serveur, 60 j Storage Space) ; garder
   la clé privée age jusque-là. La voie de secours Caddy (`secours-caddy/backup.sh`) n'est pas modifiée.
8. **Autovacuum** plus réactif (compose : `autovacuum_vacuum_scale_factor=0.05`, `analyze 0.02`, `insert 0.05`, naptime
   30 s) + **VACUUM (ANALYZE)** hebdomadaire par le worker (dimanche 5 h 15, heure du Maroc, après la sauvegarde).
9. **Journal d'audit** : rétention réglable `audit.retentionMonths` (défaut 60 mois = 5 ans, bornes 12–120), purge nocturne
   par lots de 5 000 à 3 h 40, tracée par une ligne `audit.purged`. **Ajout seul imposé par la base** (migration
   `0050_audit_append_only`, retour arrière `drizzle/rollback/0050_audit_append_only.down.sql`) : UPDATE et DELETE refusés,
   sauf DELETE dans une transaction qui pose `wisal.audit_purge = on` (purge de rétention uniquement). TRUNCATE (tests)
   non concerné. Protège contre une erreur de l'application, pas contre un administrateur PostgreSQL.
10. **Corbeille** (#66) : réglage `trash.retentionDays` (défaut 30, bornes 7–365), lu à chaque mise à la corbeille
    (date d'effacement, journal `purgeInDays`), exposé par `GET /api/admin/content/trash/retention` et dans la liste de la
    corbeille (`retentionDays`). Un changement ne s'applique qu'aux contenus supprimés ensuite (pas d'effacement
    surprise d'un élément déjà dans la corbeille). Admin : tous les textes « 30 jours » lisent la valeur ; réglage dans
    Paramètres → Stockage (carte « Corbeille et journal d'audit », avec la durée du journal d'audit).

## Décisions du 23/12/2026 (audit A08-1, A12-1 à A12-4, A12-9)
11. **Restauration par `wisal-restauration`** (`dokploy/sauvegarde/restaurer.sh`) : bases neuves restaurées à côté puis mises en
    place en une transaction, jamais `pg_restore --clean`. `umami` garde son rôle propriétaire. Anciennes bases conservées
    jusqu'à `purger`. Dépôt lu sans verrou (`--no-lock`), donc montable en lecture seule.
12. **Verrou du noyau** (`flock`) commun aux sauvegardes et aux restaurations : un arrêt brutal ne bloque plus la suite. Une
    sauvegarde refusée parce qu'une autre tourne envoie une alerte.
13. **Alertes** : code de réponse de Resend contrôlé et journalisé ; contrôle externe `BACKUP_PING_URL` appelé après chaque
    réussite, obligatoire en production avant l'ouverture (`wisal-doctor`). Clé et adresse passent à curl par l'entrée standard.
14. **Garde-fous de la restauration** (contre-expertise A17) : `wisal` et `openfga` ensemble, place libre contrôlée, connexions
    recontrôlées avant la bascule, écriture tardive signalée, `revenir` remet les bases d'avant. Pour les fichiers : verrou
    commun par le volume des sauvegardes, et instantané netcup obligatoire, car rien d'autre ne permet de revenir.

## Gain d'espace estimé
Avant : 14 archives complètes sur le serveur + 60 sur le Storage Space. Après : 0 sur le serveur, ≈ 1 copie des fichiers
+ fichiers supprimés gardés ≤ 6 mois + quelques % des bases par jour conservé, à l'extérieur. Avec 20 Go de fichiers et
1 Go de bases : ≈ 21–23 Go au lieu de 1,2 To (impossible sur 250 Go) ; ≈ 280 Go libérés sur le serveur. Mesuré en test :
+164 ko pour une 2e sauvegarde après l'ajout d'une photo de 150 ko.

## Tests
- `tests/tester-sauvegarde.sh` (RESTIC_BIN=…) : contrôles (incrémental, restauration exacte sur base
  vierge, photographie précédente, mauvais mot de passe, rotation 7/4/6 et réglable, vérification et corruption détectée,
  refus de configuration, santé, arrêt brutal, alertes, restauration après une migration) → `SAUVEGARDE_TEST_OK`.
- `tests/verifier-config.py` : épinglage restic, rotation, vérification, autovacuum, mot de passe absent de
  l'API et du worker.
- wisal-backend `tests/sauvegardes.test.ts` (vitest) : corbeille réglable (droits, bornes, date d'effacement, journal, pas
  d'effacement surprise), journal d'audit ajout seul + rétention (défaut, réglage, lots), VACUUM.
- wisal-admin : `src/__tests__/trash-days.test.tsx`, `src/__tests__/stockage-tab.test.tsx`.

## À confirmer par Marouane
- Écart de sécurité restic / age (décision 3) ; alternative : garder age + rotation GFS sans déduplication.
- Rétention de l'audit 5 ans (conseil juridique : loi 09-08, obligations comptables pour les paiements).
- Changement de durée de la corbeille non rétroactif.
- Non testé ici : construction de l'image Docker (pas de démon Docker dans l'environnement) et écriture réelle sur le
  NFS netcup.
