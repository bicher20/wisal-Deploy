# Wisal en local sur Windows (sans droits administrateur)

Fait tourner **toute la plateforme sur votre PC** : site, admin, API, base de données. Les adresses sont `http://localhost:…`.
Tout s'installe dans votre dossier personnel `C:\Users\<vous>\wisal-local`. Le kit ne demande pas les droits administrateur, ne crée aucun service Windows, ne modifie pas le PATH et n'écrit rien dans Program Files.

## Prérequis
- Windows 10 ou 11 en 64 bits, avec **8 Go de RAM** au minimum (16 Go conseillés) et **10 Go d'espace libre**.
- Une connexion internet pour la première installation.
- Un compte GitHub n'est demandé que si les dépôts `bicher20/wisal-*` ne sont pas publics.

### Choisir un autre dossier
Ajoutez `-Racine C:\wisal` à chaque commande. Le kit réserve alors ce dossier à votre compte Windows. Le chemin peut contenir des espaces, des accents, de l'arabe, des parenthèses et des apostrophes, sur un disque NTFS. Les autres signes (`, ; = & ^ % !`…) sont refusés, comme un dossier qui contient déjà autre chose. Avant une première installation, le kit affiche le dossier retenu : lisez-le, puis tapez `OUI`. C'est utile surtout si vous aviez tapé `&` ou `%`, car Windows coupe alors le chemin avant de lancer le kit. Si le nom de votre compte Windows pose problème, l'installation le dit avant tout téléchargement et conseille `C:\wisal`.

## Utilisation par double-clic
**Décompressez d'abord le ZIP** (clic droit → « Extraire tout… ») : les raccourcis ne marchent pas ouverts directement depuis le ZIP. Puis :

| Fichier | Quand | Durée |
|---|---|---|
| `Wisal-installer.cmd` | **une seule fois** | 20 à 40 min |
| `Wisal-admin.cmd` | une fois, pour créer votre compte super admin (le mot de passe est saisi dans la fenêtre) | 1 min |
| `Wisal-demarrer.cmd` | à chaque fois que vous voulez tester | 1 à 2 min |
| `Wisal-etat.cmd` | pour vérifier que tout répond (`WISAL_LOCAL_OK`) | quelques secondes |
| `Wisal-arreter.cmd` | quand vous avez fini | quelques secondes |
| `Wisal-mettre-a-jour.cmd` | pour récupérer la dernière version du code | 5 min |

## Utilisation en ligne de commande
Ouvrez PowerShell dans ce dossier et tapez `.\wisal` suivi d'une commande (dans l'invite `cmd`, `wisal` suffit). Les noms français et anglais font la même chose.

| Commande | Nom français | Effet |
|---|---|---|
| `.\wisal install` | `installer` | installe tout, puis démarre |
| `.\wisal start` | `demarrer` | démarre ce qui ne tourne pas ; relance le worker s'il s'est arrêté |
| `.\wisal stop` | `arreter` | arrête les programmes du kit, et eux seuls |
| `.\wisal status` | `etat` | vérifie chaque service, worker compris |
| `.\wisal doctor` | `diagnostic` | contrôle le PC, les outils, la configuration et les données, sans rien modifier |
| `.\wisal logs` | `journaux` | fin des journaux ; `-Nom api` pour un seul, `-Suivre` pour le voir défiler, **`-Codes` pour les codes de connexion** |
| `.\wisal migrate` | `migrer` | met le schéma de la base à jour, après une sauvegarde automatique (`start` le fait aussi) |
| `.\wisal seed` | `exemples` | charge les textes légaux, les articles et les comptes d'exemple ; relançable |
| `.\wisal backup` | `sauvegarder` | sauvegarde la base, les droits, les fichiers et les clés |
| `.\wisal restore` | `restaurer` | liste les sauvegardes ; avec `-Fichier <nom>`, en restaure une |
| `.\wisal reset-demo` | `reinitialiser` | remet les données d'exemple à neuf et garde les vôtres ; `-Complet` efface tout |
| `.\wisal test` | `tester` | contrôle le kit lancé, pages du site et de l'admin comprises |
| `.\wisal admin` | `admin` | crée votre compte super admin |
| `.\wisal mettre-a-jour` | `mettre-a-jour` | récupère la dernière version du code |
| `.\wisal rollback` | `revenir` | après une mise à jour ratée : remet le code qui marchait, et les données d'avant si la base a changé |

L'ancienne forme fonctionne toujours : `powershell -ExecutionPolicy Bypass -File .\wisal-local.ps1 demarrer`.

## Adresses
- Site : http://localhost:3000
- Admin : http://localhost:3200
- API : http://localhost:4000/health
- **Codes de connexion envoyés « par e-mail »** : en local, aucun e-mail ne part. Tapez `.\wisal logs -Codes` (ils sont écrits dans `wisal-local\journaux\worker.log`).
- **Comptes d'exemple** : identifiants dans `wisal-local\depots\wisal-backend\comptes-demo.txt`.

Tous les services n'écoutent que sur `127.0.0.1` : un autre appareil du réseau ne peut pas les ouvrir.

## Sauvegarder et revenir en arrière
- `.\wisal backup` crée un dossier daté dans `wisal-local\sauvegardes\`. L'API s'arrête le temps de la copie, puis repart.
- Une sauvegarde contient des données personnelles et des clés. Seul votre compte Windows peut la lire : ne l'envoyez pas par e-mail.
- `.\wisal restore -Fichier <nom>` contrôle la sauvegarde, demande de taper `RESTAURER`, sauvegarde l'état actuel, puis remplace les données. En cas d'échec ou de coupure, l'état d'avant est remis ; après une coupure, lancez `.\wisal start`.
- `.\wisal reset-demo` demande de taper `REINITIALISER` et fait aussi une sauvegarde avant. Les mots de passe des comptes d'exemple changent.
- Les 10 dernières sauvegardes « avant-migration » sont gardées. Celles faites avant une restauration ou une remise à zéro, et celles que vous demandez, ne sont jamais supprimées : `.\wisal doctor` donne leur taille et marque celles que vous pouvez supprimer à la main si la place manque.
- Base vide ou abîmée : `restore` et `reset-demo -Complet` fonctionnent quand même. Ce qui existe encore est d'abord copié dans un dossier « -brute », que le kit ne sait pas restaurer.
- `migrate`, `seed`, `restore` et `reset-demo` refusent de travailler si le fichier `.env` désigne une autre base que celle du kit.

## Ce qui est installé
Des archives « portables » de version fixée, dont l'empreinte SHA-256 est contrôlée avant l'installation : Node.js 22, Git (MinGit), PostgreSQL 16 (archive EDB) avec PostGIS, Redis (compilation Windows du projet tiers redis-windows) et OpenFGA, dans la même version que la production. Une archive qui ne correspond pas est supprimée et rien n'est installé. Les versions et leurs sources sont dans la table « Versions fixées » de `wisal-local.ps1`.

Les ports sont choisis pour ne pas gêner un autre PostgreSQL ou Redis déjà installé : 5433, 6380, 8081 et 8082.

## En cas de problème
- **Commencez par `.\wisal doctor`** : chaque ligne en erreur dit quoi faire.
- **Une mise à jour ne démarre pas :** tapez la commande affichée, `.\wisal revenir`. Refaites la mise à jour quand l'équipe l'aura corrigée.
- **Installation coupée** (fenêtre fermée, PC éteint) : relancez `.\wisal install`, il reprend seul. Si un dossier a pu servir, le kit n'y touche pas et dit ce qu'il y a trouvé. Un dossier `…incomplet-<date>` peut rester d'une ancienne version : vérifiez son contenu, comme le message l'indique, avant de vous en séparer.
- **« Le kit n'y reconnaît pas une installation » :** ce dossier n'a pas été créé par le kit, ou il a été déplacé. Le message dit quoi faire ; rien n'a été changé. Une installation faite avec une version précédente du kit est reconnue toute seule.
- **« Port déjà utilisé par un autre programme » :** le message donne son nom et son numéro. Fermez ce programme, puis relancez `.\wisal start`.
- **Journaux :** `wisal-local\journaux\`. Le journal de la session précédente est gardé avec la fin `.1`.
- **Refaire les données :** `.\wisal reset-demo -Complet`.
- **Tout recommencer de zéro :** `.\wisal stop`, puis supprimez le dossier `C:\Users\<vous>\wisal-local`. Les sauvegardes s'y trouvent aussi : copiez-les ailleurs avant si vous y tenez.
- **Non disponible en local :** antivirus des documents (ClamAV), vidéos (ffmpeg), paiement CMI, cartes Google et recherche d'adresse. Le reste de la plateforme fonctionne.

## Pour les développeurs
- Seconde installation sur le même PC : `.\wisal install -Racine D:\essai -DecalagePorts 100` (le décalage est ensuite retenu ; `-Racine` reste à donner à chaque commande).
- Tests de l'API : `.\wisal test -Backend`, en huit parties, dans une base à part ; `-Filtre tests/sante.test.ts` pour un seul fichier.
- Tests du kit : `.\wisal test -Kit` pour les contrôles rapides ; test complet décrit en tête de `tests/tester-kit-local.ps1`, à lancer avant de changer une version d'outil.
