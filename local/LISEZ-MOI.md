# Wisal en local sur Windows (sans droits administrateur)

Fait tourner **toute la plateforme sur votre PC** : site, admin, API, base de données. Les adresses sont `http://localhost:…`.
Tout s'installe dans votre dossier personnel `C:\Users\<vous>\wisal-local`. Le script ne demande pas les droits administrateur, ne crée aucun service Windows et n'écrit rien dans Program Files.

## Prérequis
- Windows 10 ou 11 en 64 bits, avec **8 Go de RAM** au minimum (16 Go conseillés) et **10 Go d'espace libre**.
- Une connexion internet pour la première installation.
- Votre compte GitHub, qui doit avoir accès aux dépôts `bicher20/wisal-*`.

## Utilisation (double-clic)
**Décompressez d'abord le ZIP** (clic droit → « Extraire tout… ») : les raccourcis ne marchent pas ouverts directement depuis le ZIP. Puis :

| Fichier | Quand | Durée |
|---|---|---|
| `Wisal-installer.cmd` | **une seule fois** | 20 à 40 min |
| `Wisal-admin.cmd` | une fois, pour créer votre compte super admin (le mot de passe est saisi dans la fenêtre) | 1 min |
| `Wisal-demarrer.cmd` | à chaque fois que vous voulez tester | 1 à 2 min |
| `Wisal-etat.cmd` | pour vérifier que tout répond (`WISAL_LOCAL_OK`) | quelques secondes |
| `Wisal-arreter.cmd` | quand vous avez fini | quelques secondes |
| `Wisal-mettre-a-jour.cmd` | pour récupérer la dernière version du code | 5 min |

Sans double-clic, en PowerShell : `powershell -ExecutionPolicy Bypass -File .\wisal-local.ps1 installer`. La même commande fonctionne avec `demarrer`, `admin`, `etat`, `arreter` et `mettre-a-jour`.

Pendant l'installation, **GitHub demande une connexion** : un code s'affiche, le navigateur s'ouvre, vous collez le code et validez.

## Adresses
- Site : http://localhost:3000
- Admin : http://localhost:3200
- API : http://localhost:4000/health
- **Codes de connexion envoyés « par e-mail »** : en local, aucun e-mail ne part. Le code apparaît dans `wisal-local\journaux\api.log` ; cherchez « Email (mode développement ».
- **Comptes d'exemple** : identifiants dans `wisal-local\depots\wisal-backend\comptes-demo.txt`.

## Ce qui est installé
Seules les archives officielles « portables » sont utilisées : Node.js 22, Git (MinGit), GitHub CLI, PostgreSQL 16 (archive EDB) + PostGIS, Redis (compilation Windows du projet redis-windows) et OpenFGA.
- La base écoute uniquement sur `127.0.0.1` : elle est inaccessible depuis le réseau.
- Les ports sont choisis pour ne pas gêner un autre PostgreSQL ou Redis déjà installé : 5433, 6380 et 8081.

## En cas de problème
- **Fenêtre « Pare-feu Windows Defender » :** cliquez sur **Annuler**. Le test en local fonctionne quand même, car seul l'accès depuis d'autres appareils est bloqué.
- **« Port déjà utilisé » :** lancez `Wisal-arreter.cmd`, puis `Wisal-demarrer.cmd`.
- **Journaux :** `wisal-local\journaux\` contient `api.log`, `worker.log`, `site.log`, `admin.log`, `postgres.log`, `redis.log` et `openfga.log`.
- **Tout recommencer de zéro :** `Wisal-arreter.cmd`, puis supprimez le dossier `C:\Users\<vous>\wisal-local`.
- **Non disponible en local :** antivirus des documents (ClamAV), vidéos (ffmpeg), paiement CMI, cartes Google et recherche d'adresse. Le reste de la plateforme fonctionne.
