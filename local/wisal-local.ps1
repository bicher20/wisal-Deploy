<#
  Wisal en local sur un PC Windows, SANS droits administrateur.

  Tout est installé dans votre dossier personnel (%USERPROFILE%\wisal-local) à partir d'archives « portables »
  de version fixée, dont l'empreinte SHA-256 est contrôlée : Node.js, Git (MinGit), PostgreSQL + PostGIS, Redis,
  OpenFGA. Rien n'est écrit dans Program Files ni dans le registre système, aucun service Windows n'est créé.

  Utilisation, dans le dossier de ce fichier (« wisal » lance wisal.cmd ; dans PowerShell, tapez « .\wisal ») :
    wisal install       (installer)      une seule fois, 20 à 40 min
    wisal start         (demarrer)       lance la base, l'API, le worker, le site et l'admin
    wisal admin                          crée votre compte super admin
    wisal status        (etat)           vérifie que tout répond ; affiche WISAL_LOCAL_OK
    wisal stop          (arreter)        arrête tout
    wisal doctor        (diagnostic)     contrôle le poste, sans rien modifier
    wisal logs          (journaux)       fin des journaux ; -Nom api, -Suivre, -Codes (codes reçus « par e-mail »)
    wisal migrate       (migrer)         met le schéma à jour, après une sauvegarde automatique
    wisal seed          (exemples)       charge les textes légaux, les articles et les comptes d'exemple
    wisal backup        (sauvegarder)    copie la base, les droits, les fichiers et les clés
    wisal restore       (restaurer)      -Fichier <sauvegarde> ; sans -Fichier : liste des sauvegardes
    wisal reset-demo    (reinitialiser)  remet les données d'exemple à neuf ; -Complet efface tout
    wisal test          (tester)         contrôle le kit lancé ; -Backend : tests de l'API ; -Kit : tests du kit
    wisal mettre-a-jour (update)         récupère la dernière version du code
    wisal revenir       (rollback)       après une mise à jour ratée : remet le code d'avant, et les données si besoin

  Options communes : -Racine <dossier> et -DecalagePorts <n> (pour une seconde installation sur le même PC).

  Adresses : site http://localhost:3000 · admin http://localhost:3200 · API http://localhost:4000
  Codes de connexion par e-mail : en local, aucun e-mail n'est envoyé ; tapez « wisal logs -Codes ».

  Compatible Windows PowerShell 5.1 (celui livré avec Windows 10/11).
#>
param(
  [Parameter(Position = 0)]
  [ValidateSet('installer', 'demarrer', 'arreter', 'etat', 'admin', 'mettre-a-jour', 'revenir', 'aide',
    'diagnostic', 'journaux', 'migrer', 'exemples', 'sauvegarder', 'restaurer', 'reinitialiser', 'tester',
    'install', 'start', 'stop', 'status', 'update', 'rollback', 'help',
    'doctor', 'logs', 'migrate', 'seed', 'backup', 'restore', 'reset-demo', 'test')]
  [string]$Action = 'aide',
  [string]$Racine,
  [ValidateRange(0, 50000)][int]$DecalagePorts,
  [ValidateSet('postgres', 'redis', 'openfga', 'api', 'worker', 'site', 'admin')][string]$Nom,
  [string]$Fichier,
  [string]$Filtre,
  [switch]$Suivre, [switch]$Codes, [switch]$Complet, [switch]$Backend, [switch]$Kit, [switch]$Oui
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'   # Invoke-WebRequest est 10x plus lent avec la barre de progression
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

# Noms anglais -> noms français (les seuls utilisés plus bas)
$Synonymes = @{
  'install' = 'installer'; 'start' = 'demarrer'; 'stop' = 'arreter'; 'status' = 'etat'; 'update' = 'mettre-a-jour'; 'rollback' = 'revenir'; 'help' = 'aide'
  'doctor' = 'diagnostic'; 'logs' = 'journaux'; 'migrate' = 'migrer'; 'seed' = 'exemples'; 'backup' = 'sauvegarder'
  'restore' = 'restaurer'; 'reset-demo' = 'reinitialiser'; 'test' = 'tester'
}
$Commande = $Action
if ($Synonymes.ContainsKey($Action)) { $Commande = $Synonymes[$Action] }

# ------------------------------------------------------------------------------------------------ Versions fixées
# Une seule table : version, adresse et empreinte SHA-256. Pour changer de version, relever la nouvelle empreinte à la
# source indiquée et relancer tests\tester-kit-local.ps1. Relevé du 23/12/2026 :
#   Node.js     SHASUMS256.txt publié avec la version (nodejs.org)
#   Git         tableau « SHA-256 » de la page de version (git-for-windows)
#   GitHub CLI  gh_2.108.0_checksums.txt publié avec la version
#   PostgreSQL  fichier .sha256 publié à côté de l'archive (EnterpriseDB)
#   PostGIS     l'éditeur ne publie qu'un MD5 (contrôlé, identique) : SHA-256 calculé sur le fichier officiel
#   Redis       empreinte affichée par GitHub pour l'archive (projet tiers redis-windows)
#   OpenFGA     checksums.txt publié avec la version ; même version que la production (dokploy/docker-compose.yml)
$Archives = @{
  'Node.js' = @{ Version = '22.24.0'; Fichier = 'node-v22.24.0-win-x64.zip'
    Url = 'https://nodejs.org/dist/v22.24.0/node-v22.24.0-win-x64.zip'
    Sha256 = '4263b6f719b291ceec663d4416100e745429f3981e76eb97d362409e635e3366' }
  'Git' = @{ Version = '2.56.1.windows.2'; Fichier = 'MinGit-2.56.1.2-64-bit.zip'
    Url = 'https://github.com/git-for-windows/git/releases/download/v2.56.1.windows.2/MinGit-2.56.1.2-64-bit.zip'
    Sha256 = 'e9a9cad9be796c049d2bf709aadb728d85615011675b8e0c67548bda66f30d28' }
  'GitHub CLI' = @{ Version = '2.108.0'; Fichier = 'gh_2.108.0_windows_amd64.zip'
    Url = 'https://github.com/cli/cli/releases/download/v2.108.0/gh_2.108.0_windows_amd64.zip'
    Sha256 = 'fbf16c540c4c167fd0b55da15e52cd62ee47a36bdb54e3092583699eff301ef7' }
  'PostgreSQL' = @{ Version = '16.16'; Fichier = 'postgresql-16.16-4-windows-x64-binaries.zip'
    Url = 'https://get.enterprisedb.com/postgresql/postgresql-16.16-4-windows-x64-binaries.zip'
    Sha256 = '0e826c1a89861d42ebd2cbbb39a98a6ee500e5a4777851b28649351813a9dd96' }
  'PostGIS' = @{ Version = '3.7.0'; Fichier = 'postgis-bundle-pg16-3.7.0x64.zip'
    Url = 'https://download.osgeo.org/postgis/windows/pg16/postgis-bundle-pg16-3.7.0x64.zip'
    Sha256 = 'd7e6f505f44e8ae1668a87b79104713fe39fe8ef3dbb4cee5ece9b32874a654a' }
  'Redis' = @{ Version = '8.12.2'; Fichier = 'Redis-8.12.2-Windows-x64-msys2.zip'
    Url = 'https://github.com/redis-windows/redis-windows/releases/download/8.12.2/Redis-8.12.2-Windows-x64-msys2.zip'
    Sha256 = '885bbe7c561448d65b7330a74b173a215a9003ef6299eaf765d6e0f9f775c16a' }
  'OpenFGA' = @{ Version = '1.18.1'; Fichier = 'openfga_1.18.1_windows_amd64.tar.gz'
    Url = 'https://github.com/openfga/openfga/releases/download/v1.18.1/openfga_1.18.1_windows_amd64.tar.gz'
    Sha256 = '0158afbdee45a64384f1646dc63c9e75ff5661994dfa57efdf1147139d1284b7' }
}

# ------------------------------------------------------------------------------------------------ Racine et ports
function Chemin-Complet([string]$c) {
  $c = $c.Trim('"', ' ')
  if ($c -match '^[A-Za-z]:$') { $c += '\' }      # « C: » seul désignerait le dossier courant
  return [IO.Path]::GetFullPath($c).TrimEnd('\')
}

$RacineParDefaut = Chemin-Complet (Join-Path $env:USERPROFILE 'wisal-local')
if ($Racine) { $Racine = Chemin-Complet $Racine } else { $Racine = $RacineParDefaut }
# -Oui (sans confirmation) n'est accepté que dans un dossier créé par tests\tester-kit-local.ps1
$EstEssai = Test-Path -LiteralPath (Join-Path $Racine 'essai-du-kit.txt')

$FichierKit = Join-Path $Racine 'kit.json'
# Marque écrite par le kit : valable seulement si elle dit « wisal-local » et désigne ce dossier-ci. Le kit.json d'un autre
# projet, ou une installation copiée ailleurs, ne compte pas.
function Lire-Marque {
  try { $m = [IO.File]::ReadAllText($FichierKit) | ConvertFrom-Json } catch { return $null }
  if ("$($m.kit)" -ne 'wisal-local' -or $m.format -ne 1 -or "$($m.racine)" -ne $Racine -or "$($m.decalagePorts)" -notmatch '^\d{1,5}$') { return $null }
  return $m
}
$Decalage = $DecalagePorts
$Marque = Lire-Marque
if ($Marque) {
  $Decalage = [int]$Marque.decalagePorts
  if ($PSBoundParameters.ContainsKey('DecalagePorts') -and $DecalagePorts -ne $Decalage) {
    Write-Host "ERREUR : cette installation utilise le décalage de ports $Decalage ($FichierKit)." -ForegroundColor Red; exit 1
  }
}

$Outils    = Join-Path $Racine 'outils'
$Depots    = Join-Path $Racine 'depots'
$Donnees   = Join-Path $Racine 'donnees'
$Journaux  = Join-Path $Racine 'journaux'
$Telech    = Join-Path $Racine 'telechargements'
$Sauvegardes = Join-Path $Racine 'sauvegardes'
$DepotBack = Join-Path $Depots 'wisal-backend'
$EnvBack   = Join-Path $DepotBack '.env'
$Stockage  = Join-Path $DepotBack 'storage'
$ComptesDemo = Join-Path $DepotBack 'comptes-demo.txt'
$PgDonnees = Join-Path $Donnees 'postgres'
$Temoin    = Join-Path $Donnees 'exemples-charges.txt'
$TemoinDroits = Join-Path $Donnees 'modele-droits.txt'
$EcouteLocale = Join-Path $Donnees 'ecoute-locale.cjs'
$DossierAvant = Join-Path $Donnees 'avant'                  # état d'avant la dernière restauration
$DossierPrepa = Join-Path $Donnees 'restauration'           # restauration en préparation
$FichierBascule = Join-Path $Racine 'bascule.json'          # présent seulement pendant une bascule
$FichierCode = Join-Path $Donnees 'code-valide.json'        # code du dernier démarrage réussi (« wisal revenir »)
$FichierEchec = Join-Path $Donnees 'migration-en-echec.json'  # sauvegarde déjà faite pour la migration qui échoue
$AncienneListe = Join-Path $Racine 'processus.txt'          # écrit par les versions précédentes du kit

$Proprietaire = 'bicher20'
$DepotsWisal  = @('wisal-backend', 'wisal-front', 'wisal-admin')
$PortPg = 5433 + $Decalage; $PortRedis = 6380 + $Decalage; $PortFga = 8081 + $Decalage; $PortFgaGrpc = 8082 + $Decalage
$PortApi = 4000 + $Decalage; $PortSite = 3000 + $Decalage; $PortAdmin = 3200 + $Decalage
$BaseDev = 'wisal_dev'; $BaseFga = 'openfga'
$UriFga = "postgres://postgres@127.0.0.1:$PortPg/${BaseFga}?sslmode=disable"

# Ordre de démarrage ; l'arrêt se fait dans l'ordre inverse
$Services = @('postgres', 'redis', 'openfga', 'api', 'worker', 'site', 'admin')
$Titres = @{ postgres = 'PostgreSQL'; redis = 'Redis'; openfga = 'OpenFGA'; api = 'API'; worker = 'Worker'; site = 'Site'; admin = 'Admin' }
$Ports = @{ postgres = $PortPg; redis = $PortRedis; openfga = $PortFga; api = $PortApi; worker = 0; site = $PortSite; admin = $PortAdmin }

# ------------------------------------------------------------------------------------------------ Affichage et aides
function Titre([string]$t) { Write-Host ''; Write-Host "==> $t" -ForegroundColor Cyan }
function Ok([string]$t) { Write-Host "    OK  $t" -ForegroundColor Green }
function Info([string]$t) { Write-Host "    $t" }
function Attention([string]$t) { Write-Host "    !!  $t" -ForegroundColor Yellow }
function Mauvais([string]$t) { Write-Host "    --  $t" -ForegroundColor Red }
function Echec([string]$t) { throw $t }

# Windows PowerShell 5.1 : avec $ErrorActionPreference='Stop', une commande externe qui écrit sur stderr
# (git, npm…) devient une erreur bloquante dès que stderr est redirigé. On exécute donc ces commandes en
# mode « Continue » et on juge leur succès sur le code de retour ($LASTEXITCODE).
function Natif([scriptblock]$bloc) {
  $avantNatif = $ErrorActionPreference
  $ErrorActionPreference = 'Continue'
  try { & $bloc } finally { $ErrorActionPreference = $avantNatif }
}

function Verifier-Code([string]$quoi) {
  if ($LASTEXITCODE -ne 0) { Echec "$quoi a échoué (code $LASTEXITCODE). Voir le message ci-dessus." }
}

# Lance une commande, garde sa sortie et ne l'affiche qu'en cas d'échec
function Muet([string]$quoi, [scriptblock]$bloc) {
  $sortieMuet = @(Natif $bloc | ForEach-Object { "$_" })
  if ($LASTEXITCODE -ne 0) { $sortieMuet | Select-Object -Last 25 | ForEach-Object { Info $_ }; Echec "$quoi a échoué (code $LASTEXITCODE)." }
  return $sortieMuet
}

function Nouveau-Dossier([string]$d) { if (-not (Test-Path -LiteralPath $d)) { [void][IO.Directory]::CreateDirectory($d) } }

# Suppression par l'API de Windows, sans « cmd » : le chemin est pris tel quel, quels que soient ses caractères (« rd »
# coupait « C:\data,wisal » à la virgule et effaçait C:\data). « \\?\ » accepte les chemins longs. Une jonction ou un lien
# est retiré lui-même, sa cible n'est jamais ouverte. Fonction reprise telle quelle par tests\tester-kit-local.ps1.
function Supprimer-Arbre([string]$d) {
  $base = '\\?\' + $d
  if (-not [IO.Directory]::Exists($base)) { return }
  $lien = [IO.FileAttributes]::ReparsePoint; $seul = [IO.FileAttributes]::ReadOnly
  $racineArbre = New-Object IO.DirectoryInfo $base
  if ($racineArbre.Attributes -band $lien) { [IO.Directory]::Delete($base, $false); return }
  $aVoir = New-Object 'Collections.Generic.Stack[IO.DirectoryInfo]'; $aVoir.Push($racineArbre)
  $dossiers = New-Object 'Collections.Generic.List[IO.DirectoryInfo]'
  while ($aVoir.Count) {
    $courant = $aVoir.Pop(); $dossiers.Add($courant)
    foreach ($x in $courant.GetFileSystemInfos()) {
      if ($x.Attributes -band $seul) { $x.Attributes = [IO.FileAttributes]::Normal }
      if ($x -isnot [IO.DirectoryInfo]) { [IO.File]::Delete($x.FullName) }
      elseif ($x.Attributes -band $lien) { [IO.Directory]::Delete($x.FullName, $false) }
      else { $aVoir.Push($x) }
    }
  }
  for ($i = $dossiers.Count - 1; $i -ge 0; $i--) { [IO.Directory]::Delete($dossiers[$i].FullName, $false) }
  # Un antivirus peut tenir le dossier un instant : Windows ne l'efface vraiment qu'après
  for ($i = 0; [IO.Directory]::Exists($base); $i++) { if ($i -ge 50) { throw "Windows n'a pas fini d'effacer $d" }; Start-Sleep -Milliseconds 100 }
}

function Supprimer-Dossier([string]$d) {
  # Seulement ce qui est à l'intérieur de cette installation, et jamais à travers une jonction
  $d = [IO.Path]::GetFullPath($d).TrimEnd('\')
  if (-not $d.StartsWith("$Racine\", [StringComparison]::OrdinalIgnoreCase)) { Echec "suppression refusée, $d n'est pas dans $Racine." }
  for ($parent = [IO.Path]::GetDirectoryName($d); $parent.Length -gt $Racine.Length; $parent = [IO.Path]::GetDirectoryName($parent)) {
    if ([IO.Directory]::Exists($parent) -and ([IO.File]::GetAttributes($parent) -band [IO.FileAttributes]::ReparsePoint)) { Echec "suppression refusée, $parent est un lien vers un autre dossier." }
  }
  try { Supprimer-Arbre $d } catch { Echec "impossible de supprimer $d : $($_.Exception.GetBaseException().Message)" }
}

function Ecrire-Texte([string]$f, [string[]]$lignes) {
  # UTF-8 sans BOM (dotenv lirait le BOM comme une partie du premier nom de variable)
  # À côté puis remplacé d'un coup : une coupure laisse l'ancien fichier ou le nouveau, jamais une moitié (.env, kit.json)
  $tmp = "$f.nouveau"
  try {
    [IO.File]::WriteAllLines($tmp, $lignes, (New-Object Text.UTF8Encoding($false)))
    if ([IO.File]::Exists($f)) { [IO.File]::Replace($tmp, $f, [NullString]::Value) } else { [IO.File]::Move($tmp, $f) }
  } catch {
    $raison = $_.Exception.GetBaseException().Message
    try { [IO.File]::Delete($tmp) } catch { }      # il peut contenir des clés
    Echec "écriture impossible, ancien contenu gardé : $f`n$raison"
  }
}
function Lire-Json([string]$f) { return ([IO.File]::ReadAllText($f) | ConvertFrom-Json) }
function Empreinte([string]$f) { return (Get-FileHash -LiteralPath $f -Algorithm SHA256).Hash.ToLowerInvariant() }

# Copie d'un dossier (robocopy : chemins longs et reprises ; codes 0 à 7 = réussite). Ne suit pas les jonctions.
function Copier-Dossier([string]$de, [string]$vers) {
  Nouveau-Dossier $vers
  if (-not (Test-Path -LiteralPath $de)) { return }
  $sortieCopie = @(Natif { & robocopy.exe "$de" "$vers" /E /XJ /R:2 /W:1 /NFL /NDL /NJH /NJS /NP })
  if ($LASTEXITCODE -ge 8) { $sortieCopie | ForEach-Object { Info "$_" }; Echec "copie de $de vers $vers" }
}

function Lire-Fichier-Ouvert([string]$f) {
  # Les journaux sont tenus ouverts par les services : lecture partagée obligatoire
  $flux = New-Object IO.FileStream($f, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]'ReadWrite, Delete')
  try { $lecteur = New-Object IO.StreamReader($flux, [Text.Encoding]::UTF8); $texte = $lecteur.ReadToEnd() } finally { $flux.Dispose() }
  return ($texte -replace '\x1b\[[0-9;]*m', '')
}

# PostgreSQL et ses outils échouent si un chemin contient un accent ou de l'arabe (constaté le 23/12/2026 : un profil
# Windows « Rédouane » ou « محمد » suffit). On leur donne le nom court du même dossier (KITESS~1), sans ces lettres.
function Nom-Court([string]$dossier) { return (New-Object -ComObject Scripting.FileSystemObject).GetFolder($dossier).ShortPath }
function Chemin-Postgres([string]$c) {
  if ($c -notmatch '[^\x20-\x7E]') { return $c }
  $base = $Racine
  if ($c -ne $Racine -and -not $c.StartsWith("$Racine\", [StringComparison]::OrdinalIgnoreCase)) { $base = [IO.Path]::GetDirectoryName($c) }
  # Dossier pas encore créé : on juge le plus proche parent qui existe
  while (-not [IO.Directory]::Exists($base)) { $base = [IO.Path]::GetDirectoryName($base) }
  $court = Nom-Court $base
  if ($court -match '[^\x20-\x7E]') { Echec "PostgreSQL n'accepte pas les lettres accentuées ou arabes du chemin $base, et ce disque ne fournit pas de nom court. Installez dans un autre dossier : wisal install -Racine C:\wisal" }
  return $court.TrimEnd('\') + $c.Substring($base.TrimEnd('\').Length)
}

# Contrôles faits avant tout téléchargement, et par « wisal doctor »
function Defauts-Racine {
  $defauts = @()
  # Mêmes précautions que les installateurs connus : ces caractères sont mal transmis par cmd, npm ou la variable PATH
  $refuses = @([regex]::Matches($Racine.Substring(2), "[^\p{L}\p{M}\p{N} \\._()'~-]") | ForEach-Object { $_.Value } | Select-Object -Unique)
  if ($Racine -notmatch '^[A-Za-z]:\\.') { $defauts += "$Racine n'est pas un dossier d'un disque de ce PC" }
  elseif ($refuses.Count) { $defauts += "le chemin $Racine contient $($refuses -join ' ') : ces caractères ne sont pas acceptés" }
  else {
    $disque = New-Object IO.DriveInfo ($Racine.Substring(0, 3))
    if (-not $disque.IsReady) { $defauts += "le disque $($disque.Name) n'est pas disponible" }
    elseif ($disque.DriveFormat -notin @('NTFS', 'ReFS')) { $defauts += "le disque $($disque.Name) est en $($disque.DriveFormat) : il ne sait pas protéger vos clés, il faut un disque NTFS" }
    try { Chemin-Postgres $Racine | Out-Null } catch { $defauts += $_.Exception.Message }
  }
  return $defauts
}

# Installation faite avant cette marque : trois traces écrites par l'ancien kit, vérifiées dans leur contenu. La commande
# suivante y ajoute la marque, sans rien changer d'autre.
function Ancienne-Installation {
  try {
    if ([IO.File]::ReadAllText((Join-Path $PgDonnees 'PG_VERSION')).Trim() -ne '16') { return $false }
    if (([IO.File]::ReadAllText((Join-Path $DepotBack 'package.json')) | ConvertFrom-Json).name -ne 'wisal-backend') { return $false }
    $env0 = [IO.File]::ReadAllText($EnvBack)
    return $env0 -match '(?m)^# G.*wisal-local\.ps1' -and $env0 -match "(?m)^DATABASE_URL=postgresql://postgres@127\.0\.0\.1:$PortPg/$BaseDev\s*$"
  } catch { return $false }
}

# Un dossier existant qui n'est pas une installation n'est jamais touché, quelle que soit la commande : « -Racine C:\R&D »
# arrive ici sous la forme C:\R, qui peut être le dossier de quelqu'un d'autre
function Verifier-Occupation {
  if ($Racine -match '^[A-Za-z]:\\?$') { Echec "$Racine est un disque entier. Choisissez un dossier." }
  if (-not (Test-Path -LiteralPath $Racine) -or -not @(Get-ChildItem -LiteralPath $Racine -Force | Select-Object -First 1).Count) { return }
  if ($Marque -or (Ancienne-Installation)) { return }
  $aide = "Choisissez un dossier neuf. Un chemin qui contient « & » ou « % » est coupé par Windows avant d'arriver ici : évitez ces signes."
  if (Test-Path -LiteralPath $FichierKit) { $aide = "Son kit.json n'est pas celui d'une installation faite ici. Si vous avez déplacé ou copié Wisal, écrivez le bon dossier à la ligne « racine » de $FichierKit." }
  elseif (Test-Path -LiteralPath (Join-Path $Outils 'node\node.exe')) { $aide = 'Si c''est une installation inachevée d''une ancienne version du kit, renommez ce dossier, puis relancez « wisal install ».' }
  Echec "$Racine existe déjà et le kit n'y reconnaît pas une installation de Wisal : rien n'y a été changé.`n$aide"
}

function Verifier-Racine([switch]$DemanderDossier) {
  $defauts = @(Defauts-Racine)
  if ($defauts.Count) { Echec "$($defauts -join "`n")`nRien n'a été installé. Dossier conseillé : wisal install -Racine C:\wisal" }
  Verifier-Occupation
  # Windows peut avoir coupé le chemin tapé : la personne lit le dossier vraiment retenu avant que rien ne soit écrit
  if ($DemanderDossier -and -not $Marque -and -not (Test-Path -LiteralPath (Join-Path $PgDonnees 'PG_VERSION'))) { Confirmer 'OUI' "Wisal va être installé dans ce dossier : $Racine" }
  if (-not (Test-Path -LiteralPath $Racine)) {
    if ($Racine -notmatch '[^\x20-\x7E]') { return }
    # Le nom court n'existe qu'une fois le dossier créé : on le crée, vide, et on le retire s'il ne convient pas
    Nouveau-Dossier $Racine
    try { Chemin-Postgres $Racine | Out-Null; Ajouter-Chemins } catch { [IO.Directory]::Delete($Racine, $false); Echec "$($_.Exception.Message)`nRien n'a été installé." }
  }
}

# Hors de votre dossier personnel, un dossier neuf hérite des droits du disque : les autres comptes du PC pourraient lire
# les clés et les codes, et remplacer les programmes. Comptes admis : vous, le système et les administrateurs.
function Est-Ouvert([string]$chemin) {
  $prive = "$Racine\".StartsWith("$($env:USERPROFILE.TrimEnd('\'))\", [StringComparison]::OrdinalIgnoreCase)
  $admis = @([Security.Principal.WindowsIdentity]::GetCurrent().User.Value, 'S-1-5-18', 'S-1-5-32-544', 'S-1-3-0', 'S-1-3-4')
  if ([IO.Directory]::Exists($chemin)) { $droits = [IO.Directory]::GetAccessControl($chemin) } else { $droits = [IO.File]::GetAccessControl($chemin) }
  # Dans votre dossier personnel, les droits hérités sont ceux de Windows : seuls ceux ajoutés à la main comptent
  $regles = $droits.GetAccessRules($true, -not $prive, [Security.Principal.SecurityIdentifier])
  return @($regles | Where-Object { "$($_.AccessControlType)" -eq 'Allow' -and $admis -notcontains $_.IdentityReference.Value }).Count -gt 0
}
# Dossier de l'installation, et ce qui contient des clés, des codes, des données ou des programmes
function Chemins-Sensibles {
  $l = @($Racine, $Outils, $Depots, $DepotBack, $EnvBack, $ComptesDemo, $Donnees, $PgDonnees, $Journaux, $Sauvegardes, (Join-Path $Depots 'wisal-front\.env.local'), (Join-Path $Depots 'wisal-admin\.env.local'))
  foreach ($d in @($Journaux, $Sauvegardes)) { if (Test-Path -LiteralPath $d) { $l += Get-ChildItem -LiteralPath $d -Force | ForEach-Object { $_.FullName } } }
  return @($l | Where-Object { Test-Path -LiteralPath $_ })
}
function Chemins-Ouverts { return @(Chemins-Sensibles | Where-Object { Est-Ouvert $_ }) }
function Resumer-Chemins([string[]]$l) {
  $courts = @($l | Select-Object -First 3 | ForEach-Object { if ($_ -eq $Racine) { $_ } else { $_.Substring($Racine.Length + 1) } }) -join ', '
  if ($l.Count -gt 3) { $courts += " et $($l.Count - 3) autre(s)" }
  return $courts
}
function Fermer-Racine {
  $ouverts = @(Chemins-Ouverts)
  if ($ouverts.Count -eq 0) { return }
  $admis = @([Security.Principal.WindowsIdentity]::GetCurrent().User.Value, 'S-1-5-32-544')
  if ($admis -notcontains [IO.Directory]::GetAccessControl($Racine).GetOwner([Security.Principal.SecurityIdentifier]).Value) { Echec "$Racine appartient à un autre compte de ce PC : choisissez un autre dossier." }
  if ($ouverts -contains $Racine) { Limiter-A-Moi $Racine }
  foreach ($c in $ouverts) {
    if ($c -eq $Racine) { continue }
    # Retire les droits propres à cet élément : il reprend ceux du dossier de l'installation
    if ([IO.Directory]::Exists($c)) { $n = New-Object Security.AccessControl.DirectorySecurity; $n.SetAccessRuleProtection($false, $false); [IO.Directory]::SetAccessControl($c, $n) }
    else { $n = New-Object Security.AccessControl.FileSecurity; $n.SetAccessRuleProtection($false, $false); [IO.File]::SetAccessControl($c, $n) }
  }
  # Relu avant d'être annoncé
  $reste = @(Chemins-Ouverts)
  if ($reste.Count) { Echec "d'autres comptes de ce PC gardent un accès à : $(Resumer-Chemins $reste). Retirez-le (clic droit, Propriétés, Sécurité), puis recommencez." }
  Info "$Racine : accès limité à votre compte Windows"
}

function Ajouter-Chemins {
  foreach ($c in @('openfga', 'redis', 'pgsql\bin', 'gh\bin', 'git\cmd', 'node')) {
    $c = Join-Path $Outils $c
    # psql et pg_dump écrivent une erreur si leur propre dossier est en arabe ; un nom court absent est signalé ailleurs
    if ($c -like '*\pgsql\bin') { try { $c = Chemin-Postgres $c } catch { } }
    if (($env:Path -split ';') -notcontains $c) { $env:Path = "$c;$env:Path" }
  }
}

# dotenv ne remplace pas une variable déjà définie : une variable DATABASE_URL ou OPENAI_API_KEY de la session Windows
# l'emporterait sur le .env contrôlé. On ne garde donc que les variables de Windows ; l'API lit le reste dans son .env.
$VariablesWindows = '^(ALLUSERSPROFILE|APPDATA|CommonProgram(Files|W6432).*|COMPUTERNAME|ComSpec|HOMEDRIVE|HOMEPATH|LOCALAPPDATA|LOGONSERVER|NUMBER_OF_PROCESSORS|OS|Path|PATHEXT|PROCESSOR_\w+|ProgramData|Program(Files|W6432).*|PSModulePath|PUBLIC|SESSIONNAME|SystemDrive|SystemRoot|TEMP|TMP|USERDOMAIN\w*|USERNAME|USERPROFILE|windir)$'
# Réglages du réseau de l'entreprise : utiles pour télécharger (git, npm), jamais transmis aux services ni aux scripts de l'API
$VariablesReseau = '^(HTTPS?_PROXY|NO_PROXY|ALL_PROXY|NODE_EXTRA_CA_CERTS|GIT_SSL_\w+|GH_TOKEN|GITHUB_TOKEN|npm_config_\w+)$'
function Nettoyer-Environnement {
  foreach ($n in @([Environment]::GetEnvironmentVariables('Process').Keys)) {
    if ($n -notmatch $VariablesWindows -and $n -notmatch $VariablesReseau) { [Environment]::SetEnvironmentVariable($n, $null, 'Process') }
  }
  $env:PSModulePath = "$PSHOME\Modules"   # lancé depuis PowerShell 7, ce chemin désignerait des modules incompatibles
  $env:PGCLIENTENCODING = 'UTF8'
  $env:LC_MESSAGES = 'C'          # messages de PostgreSQL en anglais : les accents seraient illisibles à l'écran
  $env:NEXT_TELEMETRY_DISABLED = '1'
}
function Sans-Reseau([scriptblock]$bloc) {
  $gardees = @{}
  foreach ($n in @([Environment]::GetEnvironmentVariables('Process').Keys)) {
    if ($n -match $VariablesReseau) { $gardees[$n] = [Environment]::GetEnvironmentVariable($n); [Environment]::SetEnvironmentVariable($n, $null, 'Process') }
  }
  try { & $bloc } finally { foreach ($n in $gardees.Keys) { [Environment]::SetEnvironmentVariable($n, $gardees[$n], 'Process') } }
}

function Prendre-Verrou {
  Verifier-Occupation
  Nouveau-Dossier $Racine
  Fermer-Racine            # avant d'y écrire quoi que ce soit
  if (-not $Marque) {      # avant tout le reste : une première commande coupée doit rester reconnue
    Ecrire-Texte $FichierKit @((@{ kit = 'wisal-local'; format = 1; racine = $Racine; decalagePorts = $Decalage } | ConvertTo-Json))
  }
  try { $script:Verrou = New-Object IO.FileStream((Join-Path $Racine 'kit.verrou'), [IO.FileMode]::OpenOrCreate, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None) }
  catch [IO.IOException] { Echec 'une autre commande du kit est en cours. Attendez qu''elle se termine, puis recommencez.' }
  foreach ($d in @($Journaux, $Donnees)) { Nouveau-Dossier $d }
}

function Confirmer([string]$mot, [string]$question) {
  if ($Oui) {
    # Réservé aux essais automatiques : une vraie installation demande toujours une confirmation à la personne
    if (-not $EstEssai) { Echec '-Oui est refusé ici, il est réservé aux essais du kit : lancez la commande sans -Oui et confirmez.' }
    return
  }
  Write-Host ''
  Write-Host "    $question" -ForegroundColor Yellow
  $saisie = ''
  try { $saisie = Read-Host "    Tapez $mot pour continuer (autre chose : annuler)" } catch { }
  if ("$saisie".Trim() -cne $mot) { Echec 'annulé, rien n''a été modifié.' }
}

# ------------------------------------------------------------------------------------------------ Processus et ports
# Un port ouvert ne prouve rien : on regarde QUI le tient. L'identité vient du chemin, jamais d'un numéro mémorisé.
function Photographier {
  $script:Procs = @{}
  Get-CimInstance Win32_Process -Property ProcessId, ParentProcessId, Name, CommandLine, ExecutablePath, CreationDate |
    ForEach-Object { $script:Procs[[int]$_.ProcessId] = $_ }
  # netstat : moins d'une seconde, contre 6 s pour Get-NetTCPConnection sur le poste d'essai. Un port en écoute se
  # reconnaît à son adresse distante nulle, la même dans toutes les langues de Windows.
  $script:Ecoutes = @(Natif { & "$env:SystemRoot\System32\netstat.exe" -ano } | ForEach-Object {
      if ("$_" -match '^\s*TCP\s+(\S+):(\d+)\s+(?:0\.0\.0\.0|\[::\]):0\s+.*?(\d+)\s*$') {
        [pscustomobject]@{ LocalAddress = $Matches[1].Trim('[', ']'); LocalPort = [int]$Matches[2]; OwningProcess = [int]$Matches[3] }
      } })
}

function Ligne-De($p) { return ("$($p.CommandLine)" -replace '/', '\') }
function Contient([string]$texte, [string]$cherche) { return $texte.IndexOf($cherche, [StringComparison]::OrdinalIgnoreCase) -ge 0 }

function Parent-De($p) {
  # Le numéro du parent peut avoir été réattribué : un vrai parent est toujours né avant son enfant
  $parent = $script:Procs[[int]$p.ParentProcessId]
  if ($parent -and [int]$parent.ProcessId -ne [int]$p.ProcessId -and $parent.CreationDate -le $p.CreationDate) { return $parent }
  return $null
}

# Le « cmd » que Lancer a créé : sa ligne de commande contient le chemin du journal, propre à cette installation
function Est-Lanceur($p, [string]$service) { return $p.Name -eq 'cmd.exe' -and (Contient (Ligne-De $p) "> `"$Journaux\$service.log`"") }

function Lanceur-De($p, [string]$service) {
  $courant = $p
  for ($i = 0; $courant -and $i -lt 12; $i++) {
    if (Est-Lanceur $courant $service) { return $courant }
    $courant = Parent-De $courant
  }
  return $null
}

function Dossiers-Outils {
  # Chaque dossier d'outil et, si c'est une jonction, sa cible (Windows affiche l'un ou l'autre selon les cas)
  if (-not $script:DossiersOutils) {
    $script:DossiersOutils = @("$Outils\")
    if (Test-Path -LiteralPath $Outils) {
      foreach ($d in Get-ChildItem -LiteralPath $Outils -Directory -Force) { if ($d.LinkType -eq 'Junction') { $script:DossiersOutils += "$(@($d.Target)[0])\" } }
    }
  }
  return $script:DossiersOutils
}

$Entrees = @{
  api = @("$DepotBack\", 'src\server.ts'); worker = @("$DepotBack\", 'src\worker.ts')
  site = @("$Depots\wisal-front\", '\next\dist\'); admin = @("$Depots\wisal-admin\", '\next\dist\')
}

function Numero-Postgres {
  $f = Join-Path $PgDonnees 'postmaster.pid'
  if (-not (Test-Path -LiteralPath $f)) { return 0 }
  $numero = 0
  try { [void][int]::TryParse(((Lire-Fichier-Ouvert $f) -split "`n")[0].Trim(), [ref]$numero) } catch { }
  return $numero
}

function Est-Du-Kit($p, [string]$service) {
  if (-not $p) { return $false }
  # PostgreSQL : le numéro inscrit par le serveur dans NOTRE dossier de données. Un tunnel ou une autre base échoue ici.
  if ($service -eq 'postgres') { return [int]$p.ProcessId -eq (Numero-Postgres) -and $p.Name -eq 'postgres.exe' }
  if (Lanceur-De $p $service) { return $true }
  $ligne = Ligne-De $p
  if ($Entrees.ContainsKey($service)) { return $p.Name -eq 'node.exe' -and (Contient $ligne $Entrees[$service][0]) -and (Contient $ligne $Entrees[$service][1]) }
  if ($p.Name -ne @{ redis = 'redis-server.exe'; openfga = 'openfga.exe' }[$service]) { return $false }
  foreach ($d in Dossiers-Outils) { if ("$($p.ExecutablePath)".StartsWith($d, [StringComparison]::OrdinalIgnoreCase)) { return $true } }
  return $false
}

function Nom-Programme($p) {
  if (-not $p) { return 'programme inconnu' }
  $chemin = "$($p.ExecutablePath)"
  if (-not $chemin) { $chemin = 'chemin non lisible' }
  return "$($p.Name), n° $($p.ProcessId) ($chemin)"
}

# Etat : 'absent', 'kit' (le nôtre tourne) ou 'etranger' (un autre programme tient le port)
function Etat-Service([string]$service) {
  if ($service -eq 'worker') {
    # Le worker n'ouvre aucun port : on cherche le processus Node qui exécute worker.ts
    foreach ($p in $script:Procs.Values) {
      if ($p.Name -eq 'node.exe' -and (Contient (Ligne-De $p) 'src\worker.ts') -and (Est-Du-Kit $p 'worker')) { return @{ Etat = 'kit'; Proc = $p } }
    }
    return @{ Etat = 'absent' }
  }
  $ecoute = @($script:Ecoutes | Where-Object { $_.LocalPort -eq $Ports[$service] })
  if ($ecoute.Count -eq 0) { return @{ Etat = 'absent' } }
  foreach ($e in $ecoute) {
    $p = $script:Procs[[int]$e.OwningProcess]
    if (-not (Est-Du-Kit $p $service)) { return @{ Etat = 'etranger'; Proc = $p; Programme = (Nom-Programme $p) } }
  }
  return @{ Etat = 'kit'; Proc = $script:Procs[[int]$ecoute[0].OwningProcess]; Adresses = @($ecoute | ForEach-Object { $_.LocalAddress } | Select-Object -Unique) }
}

function Services-Actifs { Photographier; return @($Services | Where-Object { (Etat-Service $_).Etat -eq 'kit' }) }

function Refuser-Ports-Pris {
  Photographier
  $pris = @()
  foreach ($s in $Services) { $e = Etat-Service $s; if ($e.Etat -eq 'etranger') { $pris += "port $($Ports[$s]) ($($Titres[$s])) : $($e.Programme)" } }
  $grpc = @($script:Ecoutes | Where-Object { $_.LocalPort -eq $PortFgaGrpc }) | Select-Object -First 1
  if ($grpc) { $p = $script:Procs[[int]$grpc.OwningProcess]; if (-not (Est-Du-Kit $p 'openfga')) { $pris += "port $PortFgaGrpc (OpenFGA) : $(Nom-Programme $p)" } }
  if ($pris.Count) { Echec "port déjà utilisé par un autre programme :`n  $($pris -join "`n  ")`nFermez ce programme, puis recommencez. Rien n'a été lancé." }
}

function Tuer-Arbre($p) {
  # Dernière vérification juste avant l'arrêt : même numéro ET même date de naissance
  $actuel = Get-Process -Id ([int]$p.ProcessId) -ErrorAction SilentlyContinue
  if (-not $actuel) { return }
  try { if ([math]::Abs(($actuel.StartTime - $p.CreationDate).TotalSeconds) -gt 2) { return } } catch { return }
  Natif { & taskkill.exe /PID ([int]$p.ProcessId) /T /F 2>&1 | Out-Null }
}

# Processus à arrêter pour un service : son « cmd », ou le programme lui-même si le « cmd » a disparu (orphelin)
function Cibles-De([string]$service) {
  $cibles = @()
  foreach ($p in $script:Procs.Values) {
    if ($p.Name -eq 'cmd.exe') { if (Est-Lanceur $p $service) { $cibles += $p } }
    elseif ($p.Name -eq 'node.exe' -and $Entrees.ContainsKey($service)) { if ((Est-Du-Kit $p $service) -and -not (Lanceur-De $p $service)) { $cibles += $p } }
  }
  $etat = Etat-Service $service
  if ($etat.Etat -eq 'kit' -and -not (Lanceur-De $etat.Proc $service)) { $cibles += $etat.Proc }
  return $cibles
}

function Arreter-Services([string[]]$liste) {
  $ordre = @($Services | Where-Object { $liste -contains $_ -and $_ -ne 'postgres' }); [array]::Reverse($ordre)
  Photographier
  $enCours = @()
  foreach ($s in $ordre) {
    $cibles = @(Cibles-De $s)
    if ($cibles.Count) { $enCours += $s; foreach ($c in $cibles) { Tuer-Arbre $c } }
  }
  for ($i = 0; $enCours.Count -and $i -lt 20; $i++) {
    Photographier
    $reste = @()
    foreach ($s in $enCours) { if (@(Cibles-De $s).Count) { $reste += $s } else { Info "$($Titres[$s]) : à l'arrêt" } }
    $enCours = $reste
    if ($enCours.Count) { Start-Sleep -Milliseconds 700 }
  }
  if ($enCours.Count) { Echec "ces services ne se sont pas arrêtés : $($enCours -join ', ')." }
  if ($liste -contains 'postgres' -and (Etat-Service 'postgres').Etat -eq 'kit') {
    Muet 'Arrêt de PostgreSQL' { & pg_ctl.exe -D (Chemin-Postgres $PgDonnees) -m fast -w -t 60 stop 2>&1 } | Out-Null
    Info "PostgreSQL : à l'arrêt"
  }
}

function Tourner-Journal([string]$log) {
  # Le journal précédent est gardé en .1 : c'est souvent lui qui explique la panne
  if (Test-Path -LiteralPath $log) { try { Move-Item -LiteralPath $log -Destination "$log.1" -Force } catch { Attention "journal précédent non conservé : $log" } }
}

function Lancer([string]$service, [string]$dossier, [string]$commande) {
  $log = Join-Path $Journaux "$service.log"
  Tourner-Journal $log
  # Start-Process sans redirection : aucun descripteur transmis, donc pas de blocage de la commande appelante.
  # C'est cmd qui écrit le journal ; sa ligne de commande sert aussi à reconnaître nos processus (Est-Lanceur).
  # Tous les chemins sont entre guillemets : seul « % » y garde un sens pour cmd.
  if ("$commande$log".Contains('%')) { Echec "le chemin $Racine contient « % » : installez dans un autre dossier." }
  return Sans-Reseau { Start-Process -FilePath 'cmd.exe' -ArgumentList '/d', '/s', '/c', "`"$commande > `"$log`" 2>&1`"" -WorkingDirectory $dossier -WindowStyle Hidden -PassThru }
}

function Attendre-Service([string]$service, $lanceur, [int]$secondes, [string]$phrase = '') {
  $log = Join-Path $Journaux "$service.log"
  $montre = [Diagnostics.Stopwatch]::StartNew()     # pas l'heure du PC : elle peut changer pendant l'attente
  while ($montre.Elapsed.TotalSeconds -lt $secondes) {
    if ($lanceur.HasExited) { break }
    if ($phrase) { $pret = (Test-Path -LiteralPath $log) -and (Lire-Fichier-Ouvert $log).Contains($phrase) }
    else { $pret = @([Net.NetworkInformation.IPGlobalProperties]::GetIPGlobalProperties().GetActiveTcpListeners() | Where-Object { $_.Port -eq $Ports[$service] }).Count -gt 0 }
    if ($pret) {
      Photographier
      $e = Etat-Service $service
      if ($e.Etat -eq 'kit') { Ok "$($Titres[$service]) : en marche"; return }
      if ($e.Etat -eq 'etranger') { Echec "$($Titres[$service]) : le port $($Ports[$service]) a été pris par $($e.Programme)" }
    }
    Start-Sleep -Seconds 1
  }
  if (Test-Path -LiteralPath $log) { (Lire-Fichier-Ouvert $log) -split "`r?`n" | Where-Object { $_ } | Select-Object -Last 15 | ForEach-Object { Info $_ } }
  if ($lanceur.HasExited) { Echec "$($Titres[$service]) s'est arrêté au démarrage. Journal : $log" }
  Echec "$($Titres[$service]) ne répond pas après $secondes s. Journal : $log"
}

function Deja-Lance([string]$service) {
  Photographier
  $e = Etat-Service $service
  if ($e.Etat -eq 'etranger') { Echec "port $($Ports[$service]) ($($Titres[$service])) déjà utilisé par $($e.Programme). Fermez ce programme, puis recommencez." }
  if ($e.Etat -eq 'kit') { Ok "$($Titres[$service]) : tourne déjà"; return $true }
  return $false
}

function Demarrer-Service([string]$service) {
  if (Deja-Lance $service) { return }
  # L'API va pouvoir changer les données : la sauvegarde faite avant une migration ratée ne suffit plus
  if ($service -in @('api', 'worker') -and (Test-Path -LiteralPath $FichierEchec)) { Remove-Item -LiteralPath $FichierEchec -Force }
  $node = "`"$Outils\node\node.exe`""
  switch ($service) {
    'postgres' {
      $log = Join-Path $Journaux 'postgres.log'
      Tourner-Journal $log
      # Pas de « | Out-Null » ni de redirection : PostgreSQL hériterait du tuyau et le garderait ouvert tant qu'il tourne,
      # et PowerShell attendrait indéfiniment (blocage constaté le 22/12/2026). Start-Process sans redirection ne
      # transmet aucun descripteur ; on n'attend que pg_ctl (-w : il rend la main quand la base accepte les connexions).
      $pgctl = Start-Process -FilePath (Chemin-Postgres (Join-Path $Outils 'pgsql\bin\pg_ctl.exe')) -WindowStyle Hidden -PassThru -ArgumentList @(
        '-D', "`"$(Chemin-Postgres $PgDonnees)`"", '-l', "`"$(Chemin-Postgres $log)`"", '-o', "`"-p $PortPg -c listen_addresses=127.0.0.1`"", '-w', '-t', '120', 'start')
      $null = $pgctl.Handle   # sans cette lecture, PowerShell 5.1 peut perdre le code de sortie
      $pgctl.WaitForExit()
      if ($pgctl.ExitCode -ne 0) { Echec "démarrage de PostgreSQL (code $($pgctl.ExitCode)). Voir $log" }
      Ok 'PostgreSQL : en marche'
    }
    'redis' {
      $l = Lancer 'redis' $Donnees "`"$Outils\redis\redis-server.exe`" --port $PortRedis --bind 127.0.0.1 --save `"`" --appendonly no"
      Attendre-Service 'redis' $l 60
    }
    'openfga' {
      # Droits conservés dans PostgreSQL (base « openfga ») : ils survivent aux redémarrages
      Creer-Base $BaseFga
      Muet 'Préparation de la base OpenFGA' { & (Join-Path $Outils 'openfga\openfga.exe') migrate --datastore-engine postgres --datastore-uri $UriFga 2>&1 } | Out-Null
      $l = Lancer 'openfga' $Donnees "`"$Outils\openfga\openfga.exe`" run --http-addr 127.0.0.1:$PortFga --grpc-addr 127.0.0.1:$PortFgaGrpc --playground-enabled=false --metrics-enabled=false --datastore-engine postgres --datastore-uri $UriFga"
      Attendre-Service 'openfga' $l 90
    }
    'api' {
      Ecrire-Ecoute-Locale
      $l = Lancer 'api' $DepotBack "$node --require `"$EcouteLocale`" --import tsx `"$DepotBack\src\server.ts`""
      Attendre-Service 'api' $l 300
    }
    'worker' {
      $l = Lancer 'worker' $DepotBack "$node --import tsx `"$DepotBack\src\worker.ts`""
      Attendre-Service 'worker' $l 300 'Worker Wisal démarré'
    }
    'site' { $d = Join-Path $Depots 'wisal-front'; $l = Lancer 'site' $d "$node `"$d\node_modules\next\dist\bin\next`" dev -H 127.0.0.1 -p $PortSite"; Attendre-Service 'site' $l 300 }
    'admin' { $d = Join-Path $Depots 'wisal-admin'; $l = Lancer 'admin' $d "$node `"$d\node_modules\next\dist\bin\next`" dev -H 127.0.0.1 -p $PortAdmin"; Attendre-Service 'admin' $l 300 }
  }
}

function Demarrer-Services([string[]]$liste) {
  if (-not $liste) { return }
  Photographier
  $deja = @($liste | Where-Object { (Etat-Service $_).Etat -eq 'kit' })
  foreach ($s in $Services) { if ($deja -contains $s) { Ok "$($Titres[$s]) : tourne déjà" } elseif ($liste -contains $s) { Demarrer-Service $s } }
}

# Remet les services dans l'état d'avant la commande : ni plus, ni moins
function Retablir-Services([string[]]$avant) {
  $maintenant = Services-Actifs
  Arreter-Services @($maintenant | Where-Object { $avant -notcontains $_ })
  Demarrer-Services @($avant | Where-Object { $maintenant -notcontains $_ })
}

function Ecrire-Ecoute-Locale {
  # server.ts appelle listen(port) sans adresse, donc sur toutes les interfaces. Ce petit module, chargé avant l'API,
  # ajoute 127.0.0.1 quand aucune adresse n'est donnée. Il devient sans effet si l'API choisit elle-même une adresse.
  Ecrire-Texte $EcouteLocale @(
    '// Écrit par wisal-local.ps1 : un serveur sans adresse n''écoute que sur ce PC (127.0.0.1).',
    '''use strict'';',
    'const net = require(''node:net'');',
    'const listen = net.Server.prototype.listen;',
    'net.Server.prototype.listen = function (...args) {',
    '  const [a, b] = args;',
    '  if (typeof a === ''number'') {',
    '    if (b === undefined || b === null) args.splice(1, 1, ''127.0.0.1'');',
    '    else if (typeof b !== ''string'') args.splice(1, 0, ''127.0.0.1'');',
    '  } else if (a && typeof a === ''object'' && a.port !== undefined && !a.host && !a.path) {',
    '    args[0] = { ...a, host: ''127.0.0.1'' };',
    '  }',
    '  return listen.apply(this, args);',
    '};')
}

# ------------------------------------------------------------------------------------------------ Installation
function Telecharger([string]$outil) {
  $a = $Archives[$outil]
  $dest = Join-Path $Telech $a.Fichier
  if (Test-Path -LiteralPath $dest) { Info "déjà téléchargé : $($a.Fichier)"; $aControler = $dest }
  else {
    Info "téléchargement : $($a.Url)"
    $aControler = "$dest.partiel"
    try { Invoke-WebRequest -Uri $a.Url -OutFile $aControler -UseBasicParsing -Headers @{ 'User-Agent' = 'wisal-local' } }
    catch { Echec "téléchargement impossible : $($a.Url)`n$($_.Exception.Message)" }
  }
  # Contrôle avant toute extraction, y compris pour un fichier déjà présent
  $lue = Empreinte $aControler
  if ($lue -ne $a.Sha256) {
    Remove-Item -LiteralPath $aControler -Force
    Echec "$($a.Fichier) : empreinte SHA-256 inattendue. Le fichier a été supprimé, rien n'a été installé.`n  attendue : $($a.Sha256)`n  lue      : $lue`nRelancez l'installation ; si le message revient, ne forcez pas et prévenez l'équipe."
  }
  if ($aControler -ne $dest) { Move-Item -LiteralPath $aControler -Destination $dest -Force }
  return $dest
}

function Decompresser([string]$archive, [string]$dest) {
  # tar.exe (intégré à Windows 10 1803+) : lit le zip et le tar.gz, plus fiable que Expand-Archive sur les grosses archives
  Nouveau-Dossier $dest
  $tar = Join-Path $env:SystemRoot 'System32\tar.exe'
  if (Test-Path -LiteralPath $tar) {
    # Noms sans dossier : tar ne sait pas ouvrir un chemin en lettres arabes
    Push-Location -LiteralPath $dest
    try { Natif { & $tar -xf (Join-Path '..' ([IO.Path]::GetFileName($archive))) } } finally { Pop-Location }
    if ($LASTEXITCODE -eq 0) { return }
    Info "tar a échoué (code $LASTEXITCODE)"
    Supprimer-Dossier $dest; Nouveau-Dossier $dest
  }
  if ($archive -notmatch '\.zip$') { Echec "décompression impossible : $archive. Ce format demande tar.exe, livré avec Windows 10 (1803) et les versions suivantes." }
  try {
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    [IO.Compression.ZipFile]::ExtractToDirectory($archive, $dest)
  } catch {
    Echec "décompression impossible : $archive`n$($_.Exception.Message)`nSi un antivirus bloque le fichier, réessayez."
  }
}

function Extraire([string]$archive, [string]$vers) {
  # Extraction à part puis renommage : une coupure ne laisse jamais un outil à moitié installé
  $tmp = Join-Path $Telech ('x-' + [IO.Path]::GetFileNameWithoutExtension($archive))
  Supprimer-Dossier $tmp
  Decompresser $archive $tmp
  # Si l'archive contient un seul dossier racine, on prend son contenu
  $enfants = @(Get-ChildItem -LiteralPath $tmp -Force)
  $source = $tmp
  if ($enfants.Count -eq 1 -and $enfants[0].PSIsContainer) { $source = $enfants[0].FullName }
  Supprimer-Dossier $vers
  Move-Item -LiteralPath $source -Destination $vers
  Supprimer-Dossier $tmp
}

function Installer-Outil([string]$outil, [string]$dossier, [string]$preuve) {
  $cible = Join-Path $Outils $dossier
  if (-not (Test-Path -LiteralPath (Join-Path $cible $preuve))) {
    # Un dossier déjà là et sans la marque du kit n'est pas le sien : jamais effacé
    $temoinOutil = Join-Path $cible '.wisal-outil'
    if ((Test-Path -LiteralPath $cible) -and @(Get-ChildItem -LiteralPath $cible -Force | Select-Object -First 1).Count) {
      if (-not (Test-Path -LiteralPath $temoinOutil) -or -not [IO.File]::ReadAllText($temoinOutil).StartsWith('wisal-local ')) { Echec "$cible contient des fichiers que le kit n'a pas installés, et il y manque $preuve. Déplacez ce dossier, puis relancez « wisal install »." }
    }
    Extraire (Telecharger $outil) $cible
    Ecrire-Texte $temoinOutil @("wisal-local $($Archives[$outil].Fichier)")
    if (-not (Test-Path -LiteralPath (Join-Path $cible $preuve))) { Echec "$preuve introuvable dans l'archive $outil" }
  }
  Ok $outil
}

# La libcurl.dll du paquet PostGIS dépend de trois DLL qu'il ne fournit pas à côté d'elle : sans elles, « CREATE EXTENSION
# postgis » échoue (erreur 126). Elles sont reprises de MinGit, dont l'archive est contrôlée comme les autres.
$DllPostgis = @('libbrotlicommon.dll', 'libbrotlidec.dll', 'libnghttp2-14.dll')
function Dll-Postgis-Absentes { return @($DllPostgis | Where-Object { -not (Test-Path -LiteralPath (Join-Path $Outils "pgsql\bin\$_")) }) }

function Installer-Outils {
  Titre 'Outils portables (dans votre dossier personnel, sans droits administrateur)'
  Nouveau-Dossier $Outils; Nouveau-Dossier $Telech
  Installer-Outil 'Node.js' 'node' 'node.exe'
  Installer-Outil 'Git' 'git' 'cmd\git.exe'
  Installer-Outil 'PostgreSQL' 'pgsql' 'bin\pg_ctl.exe'

  # PostGIS (archive zip officielle du « PostGIS Windows Bundle », à copier dans le dossier de PostgreSQL)
  $temoinGis = Join-Path $Outils 'pgsql\share\extension\postgis.control'
  if (-not (Test-Path -LiteralPath $temoinGis)) {
    $tmp = Join-Path $Telech 'x-postgis-bundle'
    Extraire (Telecharger 'PostGIS') $tmp
    # Le fichier qui sert de témoin est copié en dernier : une coupure ne fait pas passer PostGIS pour installé
    $controle = Join-Path $tmp 'share\extension\postgis.control'
    if (-not (Test-Path -LiteralPath $controle)) { Echec 'postgis.control introuvable dans l''archive PostGIS' }
    Move-Item -LiteralPath $controle -Destination (Join-Path $tmp 'postgis.control')
    foreach ($sous in @('bin', 'lib', 'share')) { Copier-Dossier (Join-Path $tmp $sous) (Join-Path $Outils "pgsql\$sous") }
    Copy-Item -LiteralPath (Join-Path $tmp 'postgis.control') -Destination $temoinGis
    Supprimer-Dossier $tmp
    if (-not (Test-Path -LiteralPath $temoinGis)) { Echec "PostGIS n'a pas été copié correctement dans $Outils\pgsql" }
  }
  foreach ($dll in Dll-Postgis-Absentes) {
    $source = Join-Path $Outils "git\ucrt64\bin\$dll"
    if (-not (Test-Path -LiteralPath $source)) { Echec "$dll introuvable dans $Outils\git : PostGIS ne peut pas fonctionner" }
    Copy-Item -LiteralPath $source -Destination (Join-Path $Outils "pgsql\bin\$dll")
  }
  Ok 'PostGIS'

  Installer-Outil 'Redis' 'redis' 'redis-server.exe'       # BullMQ demande Redis 6.2 ou plus
  Installer-Outil 'OpenFGA' 'openfga' 'openfga.exe'
}

function Se-Connecter-GitHub {
  # Seulement si les dépôts ne sont pas lisibles sans compte (dépôts redevenus privés)
  Installer-Outil 'GitHub CLI' 'gh' 'bin\gh.exe'
  Natif { & gh auth status 2>&1 | Out-Null }
  if ($LASTEXITCODE -ne 0) {
    Info 'Connexion à GitHub : un code va s''afficher, votre navigateur s''ouvre, collez le code et validez.'
    Natif { & gh auth login --hostname github.com --git-protocol https --web }
    Verifier-Code 'La connexion à GitHub'
  }
  Natif { & gh auth setup-git | Out-Null }
}

function Garder-Fins-De-Ligne([string]$chemin, [string]$d) {
  # Git pour Windows réécrit sinon chaque fichier mis à jour en CRLF. Réglage enregistré dans le dépôt lui-même ; les
  # fichiers déjà réécrits par une ancienne version du kit sont repris tels qu'ils sont dans Git.
  $regle = "$(Natif { & git -C $chemin config --local core.autocrlf })".Trim()
  if ($regle -eq 'false') { return }
  $modifies = @(Natif { & git -C $chemin status --porcelain --untracked-files=no })
  Verifier-Code "git status ($d)"
  # Uniquement des fichiers absents : une reprise précédente a été coupée, on la termine
  if (@($modifies | Where-Object { $_ -notmatch '^ D ' }).Count) {
    Attention "$d contient des modifications locales : fins de ligne laissées en l'état."
    $modifies | Select-Object -First 5 | ForEach-Object { Info "$_" }
    return
  }
  $crlf = @(Natif { & git -C $chemin -c core.quotepath=false ls-files --eol } | Where-Object { $_ -match '^i/lf\s+w/crlf' } | ForEach-Object { ($_ -split "`t", 2)[1] })
  foreach ($f in $crlf) { [IO.File]::Delete((Join-Path $chemin $f)) }
  # -u : sans lui, Git compare la nouvelle taille à l'ancienne et croit le fichier modifié
  Natif { & git -C $chemin -c core.autocrlf=false checkout-index --all -u --quiet 2>&1 | Out-Null }
  Natif { & git -C $chemin config --local core.autocrlf false }; Verifier-Code "git config ($d)"
  $reste = @(Natif { & git -C $chemin status --porcelain --untracked-files=no })
  if ($reste.Count) { Echec "$d : la reprise des fins de ligne a laissé $($reste.Count) fichier(s) différent(s). Détail : git -C `"$chemin`" status" }
  if ($crlf.Count) { Ok "$d : $($crlf.Count) fichier(s) remis avec les fins de ligne du dépôt" }
}

function Renommer-Dossier([string]$de, [string]$vers) {
  # Un antivirus tient parfois un dossier tout neuf quelques secondes
  for ($i = 1; $true; $i++) {
    try { [IO.Directory]::Move($de, $vers); return } catch { if ($i -ge 10) { Echec "impossible de renommer $de en $vers : $($_.Exception.GetBaseException().Message)" } }
    Start-Sleep -Seconds 1
  }
}
# Reste d'une installation coupée par une version précédente du kit : mis de côté, jamais effacé. L'appelant a vérifié qu'il
# n'a pas pu servir.
function Mettre-De-Cote([string]$d, [string]$quoi, [string]$aVerifier) {
  $cote = "$d.incomplet-$(Get-Date -Format 'yyyyMMdd-HHmmss')"
  Renommer-Dossier $d $cote
  Attention "$quoi : une installation précédente avait été coupée. Son reste est gardé ici : $cote"
  Info "Le kit n'y a rien trouvé qui vienne de vous. Avant de vous en séparer, vérifiez vous-même : $aVerifier."
}

# « .git » existe dès la première seconde d'un clonage : il ne prouve rien. --git-dir évite de lire un dépôt parent.
function Git-Depot([string]$chemin) {
  $plats = @($args | ForEach-Object { $_ })      # une liste donnée en argument : un argument par élément
  & git -c core.quotepath=false "--git-dir=$chemin\.git" "--work-tree=$chemin" $plats 2>$null
}
function Depot-Lisible([string]$chemin) {
  Natif { Git-Depot $chemin rev-parse --quiet --verify 'HEAD^{commit}' | Out-Null }
  return $LASTEXITCODE -eq 0
}
# Cherchés sur le disque : si sa liste de fichiers manque, Git dirait absents des fichiers présents, et modifiés par la personne
function Fichiers-Absents([string]$chemin) {
  return @(Natif { Git-Depot $chemin ls-tree -r --name-only HEAD } | Where-Object { $_ -and -not [IO.File]::Exists((Join-Path $chemin $_.Replace('/', '\'))) })
}
function Depot-Complet([string]$chemin) {
  if (-not (Depot-Lisible $chemin)) { return $false }
  foreach ($f in 'package.json', 'package-lock.json') { if (-not (Test-Path -LiteralPath (Join-Path $chemin $f))) { return $false } }
  $attendus = @(Natif { Git-Depot $chemin ls-tree -r --name-only HEAD }).Count
  return $attendus -gt 0 -and (Fichiers-Absents $chemin).Count * 2 -lt $attendus
}

# Fichier à moitié écrit quand le clonage a été coupé : son contenu est le début exact de celui du dépôt, il n'apporte rien
function Est-Debut-De([string]$f, [string]$dossierGit, [string]$objet) {
  $i = New-Object Diagnostics.ProcessStartInfo (Join-Path $Outils 'git\cmd\git.exe'), "`"--git-dir=$dossierGit`" cat-file blob $objet"
  $i.UseShellExecute = $false; $i.CreateNoWindow = $true; $i.RedirectStandardOutput = $true
  $p = [Diagnostics.Process]::Start($i); $attendu = New-Object IO.MemoryStream
  $p.StandardOutput.BaseStream.CopyTo($attendu); $p.WaitForExit()
  if ($p.ExitCode -ne 0) { return $false }
  $lu = [IO.File]::ReadAllBytes($f)
  if ($lu.Length -ge $attendu.Length) { return $false }
  $debut = New-Object byte[] $lu.Length; [Array]::Copy($attendu.ToArray(), $debut, $lu.Length)
  return [Convert]::ToBase64String($debut) -ceq [Convert]::ToBase64String($lu)
}

# Tout ce qui montre qu'un dépôt a pu servir. Vide : c'est à coup sûr le reste d'un clonage coupé. Au moindre doute, une trace.
function Traces-Depot([string]$chemin) {
  $dossierGit = Join-Path $chemin '.git'
  $traces = @()
  foreach ($x in Get-ChildItem -LiteralPath $chemin -Force) {
    if (($x.Name -like '.env*' -and $x.Name -ne '.env.example') -or $x.Name -in 'storage', 'uploads', 'node_modules', '.next', 'comptes-demo.txt') { $traces += $x.Name }
  }
  $lies = Join-Path $dossierGit 'worktrees'
  if ((Test-Path -LiteralPath $lies) -and @(Get-ChildItem -LiteralPath $lies -Force | Select-Object -First 1).Count) { $traces += 'un autre dossier de travail lié à celui-ci (git worktree)' }
  if (-not (Depot-Lisible $chemin)) {
    # Clonage coupé au tout début : ni liste de fichiers, ni historique, ni branche, et rien à côté de .git
    $vecu = @('index', 'logs', 'packed-refs', 'ORIG_HEAD') | Where-Object { Test-Path -LiteralPath (Join-Path $dossierGit $_) }
    $branches = Join-Path $dossierGit 'refs\heads'
    if ($vecu -or ((Test-Path -LiteralPath $branches) -and @(Get-ChildItem -LiteralPath $branches -Recurse -File -Force).Count)) { $traces += 'un historique Git devenu illisible' }
    if (@(Get-ChildItem -LiteralPath $chemin -Force | Where-Object { $_.Name -ne '.git' }).Count) { $traces += 'des fichiers' }
    return @($traces | Select-Object -Unique)
  }
  # Commits, remises de côté (stash) et anciennes positions absents du dépôt d'origine
  $locaux = "$(Natif { Git-Depot $chemin rev-list --count --all --reflog HEAD --not --remotes })".Trim()
  if ($LASTEXITCODE -ne 0 -or $locaux -ne '0') { $traces += 'des commits faits sur ce PC' }
  # Un clonage ne crée qu'une branche, celle du dépôt d'origine
  $principale = "$(Natif { Git-Depot $chemin symbolic-ref --short refs/remotes/origin/HEAD })".Trim() -replace '^origin/'
  if (-not $principale) { $principale = 'main' }
  $autres = @(Natif { Git-Depot $chemin for-each-ref '--format=%(refname)' } | Where-Object { $_ -and $_ -notmatch '^refs/(remotes|tags)/' -and $_ -cne "refs/heads/$principale" })
  if ($autres.Count) { $traces += "des branches locales ($(($autres -replace '^refs/heads/' | Select-Object -First 3) -join ', '))" }
  if (Test-Path -LiteralPath (Join-Path $dossierGit 'index')) {
    # Fichiers dont Git a reçu l'ordre de ne plus signaler les changements (skip-worktree : S ; assume-unchanged : minuscule)
    if (@(Natif { Git-Depot $chemin ls-files -v } | Where-Object { $_ -cmatch '^[Sa-z] ' }).Count) { $traces += 'des fichiers modifiés que Git a reçu l''ordre d''ignorer' }
    $lignes = @(Natif { Git-Depot $chemin status --porcelain --untracked-files=all --ignored }); if ($LASTEXITCODE -ne 0) { $traces += 'un état Git illisible' }
    if (@($lignes | Where-Object { $_ -match '^\?\? ' }).Count) { $traces += 'des fichiers ajoutés' }
    if (@($lignes | Where-Object { $_ -match '^!! ' }).Count -and -not $traces.Count) { $traces += 'des fichiers créés par Wisal' }
    if (@($lignes | Where-Object { $_ -and $_ -notmatch '^(\?\?|!!| D) ' }).Count) { $traces += 'des fichiers modifiés' }
    return @($traces | Select-Object -Unique)
  }
  # Pas de liste de fichiers : Git ne l'écrit qu'à la fin du clonage. Chaque fichier présent doit être celui du dépôt, ou son début.
  $prevus = @{}
  foreach ($l in @(Natif { Git-Depot $chemin ls-tree -r HEAD })) { if ($l -match '^\d+ blob ([0-9a-f]+)\t(.+)$') { $prevus[$Matches[2]] = $Matches[1] } }
  Info "contrôle du dossier, fichier par fichier (une minute ou deux au plus)..."
  $lot = @(); $longueur = 0; $lots = @()
  foreach ($f in [IO.Directory]::GetFiles($chemin, '*', 'AllDirectories')) {
    if ($f.StartsWith("$dossierGit\", [StringComparison]::OrdinalIgnoreCase)) { continue }
    if (-not $prevus.ContainsKey($f.Substring($chemin.Length + 1).Replace('\', '/'))) { $traces += 'des fichiers ajoutés'; return @($traces | Select-Object -Unique) }
    # Plusieurs fichiers par appel de Git, sous la limite de longueur d'une commande Windows
    if ($longueur + $f.Length -gt 20000) { $lots += , $lot; $lot = @(); $longueur = 0 }
    $lot += $f; $longueur += $f.Length + 3
  }
  if ($lot.Count) { $lots += , $lot }
  foreach ($lot in $lots) {
    $lues = @(Natif { Git-Depot $chemin hash-object --no-filters -- $lot })
    if ($lues.Count -ne $lot.Count) { $traces += 'des fichiers illisibles'; break }
    for ($n = 0; $n -lt $lot.Count; $n++) {
      $voulu = $prevus[$lot[$n].Substring($chemin.Length + 1).Replace('\', '/')]
      if ("$($lues[$n])".Trim() -ne $voulu -and -not (Est-Debut-De $lot[$n] $dossierGit $voulu)) { $traces += 'des fichiers modifiés'; break }
    }
    if ($traces.Count) { break }
  }
  return @($traces | Select-Object -Unique)
}

function Refuser-Depot([string]$chemin, [string]$d, [string[]]$traces) {
  $m = "$d est incomplet, mais ce dossier a pu servir : rien n'y a été changé.`n  Dossier : $chemin`n  Trouvé  : $($traces -join ', ')"
  if (-not (Depot-Lisible $chemin)) { Echec "$m`n  Son historique Git est illisible. Copiez d'abord ce dossier ailleurs, puis prévenez l'équipe : des commits ou des fichiers peuvent n'exister que là." }
  $absents = @(Fichiers-Absents $chemin)
  $m += "`n  Manquent : $(($absents | Select-Object -First 10) -join ', ')"
  if ($absents.Count -gt 10) { Echec "$m et $($absents.Count - 10) autre(s). Copiez d'abord ce dossier ailleurs, puis prévenez l'équipe." }
  Echec "$m`nPour remettre ces seuls fichiers, sans toucher au reste, dans PowerShell :`n  & '$((Join-Path $Outils 'git\cmd\git.exe') -replace "'", "''")' -C '$($chemin -replace "'", "''")' restore --source=HEAD -- $(($absents | ForEach-Object { "'$($_ -replace "'", "''")'" }) -join ' ')"
}

function Cloner-Depots {
  Titre 'Code de Wisal'
  Nouveau-Dossier $Depots
  $env:GIT_TERMINAL_PROMPT = '0'
  Natif { & git -c credential.helper= ls-remote --exit-code "https://github.com/$Proprietaire/wisal-backend.git" HEAD 2>&1 | Out-Null }
  $sansCompte = @()
  if ($LASTEXITCODE -eq 0) { $sansCompte = @('-c', 'credential.helper=') } else { Se-Connecter-GitHub }
  foreach ($d in $DepotsWisal) {
    $chemin = Join-Path $Depots $d
    if (Test-Path -LiteralPath (Join-Path $chemin '.git')) {
      if (Depot-Lisible $chemin) {
        Info "$d : mise à jour"
        Garder-Fins-De-Ligne $chemin $d
      }
      if (-not (Depot-Complet $chemin)) {
        $traces = @(Traces-Depot $chemin)
        if ($traces.Count) { Refuser-Depot $chemin $d $traces }
        Mettre-De-Cote $chemin $d 'ni réglage (.env, .env.local), ni dossier « storage », ni fichier que vous auriez ajouté'
      }
    } elseif ((Test-Path -LiteralPath $chemin) -and @(Get-ChildItem -LiteralPath $chemin -Force | Select-Object -First 1).Count) { Echec "$chemin existe et n'est pas le code de Wisal. Déplacez ce dossier, puis recommencez." }

    if (Test-Path -LiteralPath (Join-Path $chemin '.git')) { Natif { & git $sansCompte -C $chemin pull --quiet --ff-only }; Verifier-Code "git pull ($d)" }
    else {
      # À côté, puis renommé : une coupure ne laisse qu'un dossier provisoire, effacé au lancement suivant
      $provisoire = Join-Path $Depots ".clonage-$d"
      Supprimer-Dossier $provisoire
      Info "$d : téléchargement du code (une minute ou deux)..."
      Natif { & git $sansCompte clone --quiet -c core.autocrlf=false "https://github.com/$Proprietaire/$d.git" $provisoire }; Verifier-Code "git clone ($d)"
      if (-not (Depot-Complet $provisoire)) { Echec "le clonage de $d est incomplet. Relancez la commande." }
      if (Test-Path -LiteralPath $chemin) { [IO.Directory]::Delete($chemin, $false) }      # vide, contrôlé plus haut
      Renommer-Dossier $provisoire $chemin
    }
    if (-not (Depot-Complet $chemin)) { Echec "$d est incomplet après la mise à jour. Détail : git -C `"$chemin`" status" }
    Ok "$d ($(Natif { & git -C $chemin rev-parse --short HEAD }))"
  }
}

function Ecrire-Configuration {
  Titre 'Configuration locale (fichiers .env)'
  if (-not (Test-Path -LiteralPath $EnvBack)) {
    # Secrets générés par le générateur cryptographique de Windows (48 octets -> 96 caractères hexadécimaux)
    $alea = { $o = New-Object byte[] 48; [Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($o); -join ($o | ForEach-Object { $_.ToString('x2') }) }
    Ecrire-Texte $EnvBack @(
      '# Généré par wisal-local.ps1 : environnement de développement sur ce PC uniquement',
      'NODE_ENV=development',
      "PORT=$PortApi",
      "WEB_URL=http://localhost:$PortSite",
      "ADMIN_URL=http://localhost:$PortAdmin",
      "DATABASE_URL=postgresql://postgres@127.0.0.1:$PortPg/$BaseDev",
      "REDIS_URL=redis://127.0.0.1:$PortRedis",
      "JWT_SECRET=$(& $alea)",
      "TOKEN_PEPPER=$(& $alea)",
      "OPENFGA_API_URL=http://127.0.0.1:$PortFga",
      "MEDIA_PUBLIC_URL=http://localhost:$PortApi/media",
      'GEOCODER_PROVIDER=none')
    Ok 'wisal-backend\.env créé (secrets aléatoires propres à ce PC)'
  } else { Ok 'wisal-backend\.env existe déjà (conservé)' }

  foreach ($d in @('wisal-front', 'wisal-admin')) {
    $f = Join-Path (Join-Path $Depots $d) '.env.local'
    if (-not (Test-Path -LiteralPath $f)) {
      Ecrire-Texte $f @(
        "NEXT_PUBLIC_API_URL=http://localhost:$PortApi",
        "NEXT_PUBLIC_SITE_URL=http://localhost:$PortSite",
        "NEXT_PUBLIC_MEDIA_URL=http://localhost:$PortApi/media")
      Ok "$d\.env.local créé"
    } else { Ok "$d\.env.local existe déjà (conservé)" }
  }
}

# Témoin des dépendances : empreinte du package-lock.json qui a servi à les installer
function Dependances-A-Jour([string]$d) {
  $temoinNpm = Join-Path $Depots "$d\node_modules\.wisal-verrou"
  return (Test-Path -LiteralPath $temoinNpm) -and [IO.File]::ReadAllText($temoinNpm).Trim() -eq (Empreinte (Join-Path $Depots "$d\package-lock.json"))
}

function Installer-Dependances {
  Titre 'Dépendances npm (quelques minutes par dépôt)'
  foreach ($d in $DepotsWisal) {
    if (Dependances-A-Jour $d) { Ok "$d (déjà à jour)"; continue }
    # npm vide node_modules avant de le remplir : si c'est un lien, on retire le lien, sinon npm viderait un autre dossier
    $modules = Join-Path $Depots "$d\node_modules"
    if ((Test-Path -LiteralPath $modules) -and ([IO.File]::GetAttributes($modules) -band [IO.FileAttributes]::ReparsePoint)) { Supprimer-Dossier $modules }
    Push-Location -LiteralPath (Join-Path $Depots $d)
    try { Natif { & node.exe (Join-Path $Outils 'node\node_modules\npm\bin\npm-cli.js') ci --no-audit --no-fund }; Verifier-Code "npm ci ($d)" } finally { Pop-Location }
    Ecrire-Texte (Join-Path $Depots "$d\node_modules\.wisal-verrou") @((Empreinte (Join-Path $Depots "$d\package-lock.json")))
    Ok $d
  }
}

# PG_VERSION est le premier fichier écrit par initdb : il ne prouve rien. Les bases 4 et 5 sont créées en dernier.
function Base-Complete([string]$d) {
  foreach ($f in 'PG_VERSION', 'postgresql.conf', 'pg_hba.conf', 'global\pg_control', 'base\1\PG_VERSION', 'base\4\PG_VERSION', 'base\5\PG_VERSION') { if (-not (Test-Path -LiteralPath (Join-Path $d $f))) { return $false } }
  return $true
}
# Une base créée après initdb porte un numéro à partir de 16384 : celles de Wisal en font partie
function Traces-Base {
  $traces = @()
  $bases = Join-Path $PgDonnees 'base'
  if ((Test-Path -LiteralPath $bases) -and @(Get-ChildItem -LiteralPath $bases -Directory -Force | Where-Object { $_.Name -notmatch '^\d{1,9}$' -or [int]$_.Name -ge 16384 }).Count) { $traces += 'au moins une base de données créée par Wisal' }
  # Tables créées dans les bases d'origine (« postgres »), et données rangées ailleurs (tablespace)
  foreach ($n in '1', '4', '5') {
    $b = Join-Path $bases $n
    if ((Test-Path -LiteralPath $b) -and @(Get-ChildItem -LiteralPath $b -File -Force | Where-Object { $_.Name -match '^(\d{5,10})([._]|$)' -and [long]$Matches[1] -ge 16384 }).Count) { $traces += 'des tables ajoutées dans une base d''origine'; break }
  }
  $ailleurs = Join-Path $PgDonnees 'pg_tblspc'
  if ((Test-Path -LiteralPath $ailleurs) -and @(Get-ChildItem -LiteralPath $ailleurs -Force | Select-Object -First 1).Count) { $traces += 'des données rangées dans un autre dossier (tablespace)' }
  if (@(@($Temoin, $TemoinDroits, $FichierCode) | Where-Object { Test-Path -LiteralPath $_ }).Count) { $traces += 'la trace d''un démarrage réussi' }
  if ((Test-Path -LiteralPath $EnvBack) -and (Lire-Env $EnvBack)['OPENFGA_STORE_ID']) { $traces += 'des droits déjà enregistrés (.env)' }
  return $traces
}
function Initialiser-Base {
  Titre 'Base de données locale'
  if ((Test-Path -LiteralPath $PgDonnees) -and -not (Base-Complete $PgDonnees)) {
    # Une base qui a pu servir n'est jamais remplacée par une base vide
    $traces = @(Traces-Base)
    if ($traces.Count) { Echec "la base de données est abîmée, des fichiers manquent, mais elle a pu servir : rien n'a été changé.`n  Dossier : $PgDonnees`n  Trouvé  : $($traces -join ', ')`nElle contient peut-être vos comptes et vos annonces. Copiez d'abord ce dossier ailleurs, puis prévenez l'équipe." }
    if (@(Get-ChildItem -LiteralPath $PgDonnees -Force | Select-Object -First 1).Count) { Mettre-De-Cote $PgDonnees 'base de données' 'son dossier « base » ne doit contenir aucun dossier numéroté 16384 ou plus' } else { [IO.Directory]::Delete($PgDonnees, $false) }
  }
  if (-not (Test-Path -LiteralPath $PgDonnees)) {
    $provisoire = "$PgDonnees.creation"
    Supprimer-Dossier $provisoire
    Muet 'initdb' { & "$(Chemin-Postgres "$Outils\pgsql\bin\initdb.exe")" -D (Chemin-Postgres $provisoire) -U postgres -A trust -E UTF8 --locale=C --locale-provider=icu --icu-locale=und 2>&1 } | Out-Null
    if (-not (Base-Complete $provisoire)) { Echec 'la création de la base est incomplète. Relancez « wisal install ».' }
    Renommer-Dossier $provisoire $PgDonnees
  }
  Ok 'base PostgreSQL prête (accès limité à ce PC)'
}

# ------------------------------------------------------------------------------------------------ Base de données
function Psql([string]$base, [string]$sql) {
  # Pas de guillemet double dans $sql : PowerShell 5.1 ne sait pas le transmettre à un programme
  $r = @(Natif { & psql.exe -X -w -h 127.0.0.1 -p $PortPg -U postgres -d $base -v ON_ERROR_STOP=1 -tAc $sql 2>&1 } | ForEach-Object { "$_" })
  if ($LASTEXITCODE -ne 0) { Echec "requête refusée par la base $base : $($r -join ' ')" }
  return $r
}
function Valeur([string]$base, [string]$sql) { return "$(@(Psql $base $sql)[0])".Trim() }
function Base-Existe([string]$b) { return (Valeur 'postgres' "SELECT count(*) FROM pg_database WHERE datname = '$b'") -eq '1' }
function Creer-Base([string]$b) { if (-not (Base-Existe $b)) { Psql 'postgres' "CREATE DATABASE $b TEMPLATE template0" | Out-Null } }
function Fermer-Connexions([string]$b) { Psql 'postgres' "SELECT count(pg_terminate_backend(pid)) FROM pg_stat_activity WHERE datname = '$b' AND pid <> pg_backend_pid()" | Out-Null }
function Supprimer-Base([string]$b) { Psql 'postgres' "DROP DATABASE IF EXISTS $b WITH (FORCE)" | Out-Null }
function Renommer-Base([string]$de, [string]$vers) { Fermer-Connexions $de; Psql 'postgres' "ALTER DATABASE $de RENAME TO $vers" | Out-Null }

$LigneEnv = '^\s*(?:export\s+)?([\w.-]+)(?:\s*=|:\s)\s*(.*?)\s*$'     # dotenv accepte aussi « CLE: valeur »
function Lire-Env([string]$f) {
  $h = @{}
  foreach ($l in [IO.File]::ReadAllLines($f)) {
    if ($l -notmatch $LigneEnv) { continue }
    $cle = $Matches[1]; $valeur = $Matches[2]
    # Valeur sur plusieurs lignes : dotenv et ce script ne liraient pas la même chose
    if ($valeur -match '^(["''`])' -and $valeur.IndexOf($Matches[1], 1) -lt 0) { Echec "$f : la valeur de $cle n'est pas fermée par un guillemet." }
    $h[$cle] = $valeur.Trim('"', '''', '`')
  }
  return $h
}

function Changer-Env([hashtable]$valeurs) {
  $garde = @([IO.File]::ReadAllLines($EnvBack) | Where-Object { -not ($_ -match $LigneEnv -and $valeurs.ContainsKey($Matches[1])) })
  # Première ligne abîmée par les versions précédentes du kit (accents relus dans le mauvais codage à chaque démarrage)
  $garde = @($garde | ForEach-Object { if ($_ -match '^# G.*wisal-local\.ps1') { '# Généré par wisal-local.ps1 : environnement de développement sur ce PC uniquement' } else { $_ } })
  foreach ($c in ($valeurs.Keys | Sort-Object)) { $garde += "$c=$($valeurs[$c])" }
  Ecrire-Texte $EnvBack $garde
}

# Garde-fou des commandes qui écrivent dans la base. AUCUNE option ne le contourne.
# 1re partie, avant de lancer quoi que ce soit : le .env ne désigne que ce PC et les ports du kit.
function Verifier-Configuration {
  if (-not (Test-Path -LiteralPath $EnvBack)) { Echec 'lancez d''abord « wisal install » (ou Wisal-installer.cmd).' }
  $e = Lire-Env $EnvBack
  $ecarts = @()
  if ($e['NODE_ENV'] -ne 'development') { $ecarts += 'NODE_ENV doit valoir development' }
  # Adresse entière comparée : « ?host=… » ou un autre port suffiraient à viser une autre base
  if ("$($e['DATABASE_URL'])" -notmatch "^postgres(ql)?://postgres(:[^@/?#]*)?@127\.0\.0\.1:$PortPg/$BaseDev$") { $ecarts += "DATABASE_URL ne désigne pas la base du kit (127.0.0.1:$PortPg/$BaseDev)" }
  if ("$($e['REDIS_URL'])" -notmatch "^redis://127\.0\.0\.1:$PortRedis(/0?)?$") { $ecarts += "REDIS_URL ne désigne pas le Redis du kit (127.0.0.1:$PortRedis)" }
  if ("$($e['OPENFGA_API_URL'])" -notmatch "^http://127\.0\.0\.1:$PortFga/?$") { $ecarts += "OPENFGA_API_URL ne désigne pas l'OpenFGA du kit (127.0.0.1:$PortFga)" }
  if ($e['STORAGE_LOCAL_ROOT'] -and $e['STORAGE_LOCAL_ROOT'] -notmatch '^(\./)?storage/?$') { $ecarts += 'STORAGE_LOCAL_ROOT doit rester ./storage (sinon les fichiers ne seraient pas sauvegardés)' }
  if ($ecarts.Count) { Echec "commande refusée, la configuration ne désigne pas l'installation locale :`n  - $($ecarts -join "`n  - ")`nFichier à corriger : $EnvBack" }
}

# Le site et l'admin doivent appeler l'API de ce PC, pas celle de la recette ou de la production
function Ecarts-Site {
  foreach ($d in @('wisal-front', 'wisal-admin')) {
    foreach ($f in @('.env.local', '.env.development.local')) {
      $chemin = Join-Path $Depots "$d\$f"
      if (-not (Test-Path -LiteralPath $chemin)) { continue }
      $e = Lire-Env $chemin
      foreach ($v in @('NEXT_PUBLIC_API_URL', 'API_INTERNAL_URL')) { if ($e[$v] -and $e[$v] -notmatch "^http://(localhost|127\.0\.0\.1):$PortApi(/|$)") { "$d\$f : $v ne désigne pas l'API de ce PC (http://localhost:$PortApi)" } }
    }
  }
}

# 2e partie, PostgreSQL lancé : le serveur qui répond est bien celui de NOTRE dossier de données (pas un tunnel).
function Verifier-Base-Locale {
  Verifier-Configuration
  Photographier
  if ((Etat-Service 'postgres').Etat -ne 'kit') { Echec "le serveur du port $PortPg n'est pas celui de $PgDonnees : commande refusée." }
  $dossier = (Valeur 'postgres' 'SHOW data_directory') -replace '/', '\'
  if ($dossier.TrimEnd('\') -ne (Chemin-Postgres $PgDonnees)) { Echec "la base répond depuis « $dossier » au lieu de « $PgDonnees » : commande refusée." }
}

function Migrations-Du-Code { return @((Lire-Json (Join-Path $DepotBack 'drizzle\meta\_journal.json')).entries) }
function Migrations-De-La-Base([string]$b) {
  if (-not (Base-Existe $b)) { return @() }
  if ((Valeur $b "SELECT count(*) FROM pg_tables WHERE schemaname = 'drizzle' AND tablename = '__drizzle_migrations'") -eq '0') { return @() }
  return @(Psql $b 'SELECT created_at FROM drizzle.__drizzle_migrations ORDER BY created_at' | Where-Object { $_ } | ForEach-Object { [long]$_ })
}
function Migrations-En-Attente {
  # Même règle que drizzle : tout ce qui est plus récent que la dernière migration appliquée
  $faites = @(Migrations-De-La-Base $BaseDev)
  $derniere = [long]0
  if ($faites.Count) { $derniere = $faites[-1] }
  return @(Migrations-Du-Code | Where-Object { [long]$_.when -gt $derniere })
}

# Lance un script de package.json (« tsx scripts/x.ts ») directement avec Node : npm passerait par cmd, qui interprète
# certains caractères des chemins et des réponses saisies
function Entree-Script([string]$nomScript) {
  $ligne = "$((Lire-Json (Join-Path $DepotBack 'package.json')).scripts.$nomScript)"
  if ($ligne -notmatch '^tsx (\S+)$') { Echec "script « $nomScript » inattendu dans wisal-backend\package.json : $ligne" }
  return $Matches[1]
}
function Script-Back([string]$nomScript, [string[]]$arguments = @()) {
  $entree = Entree-Script $nomScript
  if (@($arguments | Where-Object { $_.Contains('"') }).Count) { Echec 'les guillemets doubles ne sont pas acceptés.' }
  Push-Location -LiteralPath $DepotBack
  try { Sans-Reseau { & node.exe --import tsx $entree $arguments } } finally { Pop-Location }
}
function Npm-Back([string]$quoi, [string]$nomScript, [string[]]$arguments = @()) { Natif { Script-Back $nomScript $arguments }; Verifier-Code $quoi }

# ------------------------------------------------------------------------------------------------ Retour au code d'avant
function Code-Actuel {
  $h = [ordered]@{}
  foreach ($d in $DepotsWisal) { $h[$d] = "$(Natif { & git -C (Join-Path $Depots $d) rev-parse HEAD })".Trim(); Verifier-Code "git rev-parse ($d)" }
  return $h
}
function Noter-Code { Ecrire-Texte $FichierCode @((@{ date = (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'); code = (Code-Actuel) } | ConvertTo-Json)) }
function Code-Precedent {
  # Le dernier code qui a démarré, s'il diffère du code présent ; sinon rien
  if (-not (Test-Path -LiteralPath $FichierCode)) { return $null }
  $v = Lire-Json $FichierCode; $a = Code-Actuel
  if (@($DepotsWisal | Where-Object { $v.code.$_ -and $v.code.$_ -ne $a[$_] }).Count) { return $v }
  return $null
}
function Conseil-Retour {
  if (Code-Precedent) { return "Pour remettre en marche la version précédente :`n  wisal revenir" }
  return 'Aucune version précédente n''est connue : prévenez l''équipe avec le message ci-dessus.'
}
function Placer-Code($code) {
  foreach ($d in $DepotsWisal) {
    $chemin = Join-Path $Depots $d
    # Des commits faits sur ce PC et jamais envoyés restent accessibles par une branche
    Natif { & git -C $chemin merge-base --is-ancestor HEAD origin/main 2>&1 | Out-Null }
    if ($LASTEXITCODE -ne 0) { Natif { & git -C $chemin branch "avant-retour-$(Get-Date -Format 'yyyyMMdd-HHmmss')" }; Verifier-Code "git branch ($d)" }
    Natif { & git -C $chemin reset --quiet --hard $code.$d }; Verifier-Code "git reset ($d)"
    Ok "$d ($($code.$d.Substring(0, 7)))"
  }
}

function Revenir {
  $v = Code-Precedent
  if (-not $v) { Echec 'le code est déjà celui du dernier démarrage réussi : il n''y a rien à annuler.' }
  foreach ($d in $DepotsWisal) {
    $chemin = Join-Path $Depots $d
    if (@(Natif { & git -C $chemin status --porcelain --untracked-files=no }).Count) { Echec "$chemin contient des modifications faites sur ce PC : enregistrez-les ou annulez-les, puis recommencez." }
    Natif { & git -C $chemin cat-file -e "$($v.code.$d)^{commit}" 2>&1 | Out-Null }; Verifier-Code "recherche du code précédent ($d)"
  }
  Refuser-Ports-Pris
  $avant = Services-Actifs
  try { $sauvegarde = Choisir-Retour $v }
  catch { $erreur = $_; Remettre-Services $avant; throw $erreur }      # rien n'a encore été changé
  $actuel = Code-Actuel
  try {
    Arreter-Services @('admin', 'site', 'worker', 'api')
    Titre 'Code précédent'
    Placer-Code $v.code
    Installer-Dependances
    if ($sauvegarde) { Restaurer $sauvegarde.FullName -Confirmee }
  } catch {
    $erreur = $_
    Attention 'retour abandonné, le code est remis comme avant cette commande.'
    Placer-Code $actuel
    if (@($DepotsWisal | Where-Object { -not (Dependances-A-Jour $_) }).Count) { Attention 'des dépendances sont restées incomplètes. Les services sont arrêtés : lancez « wisal install », puis « wisal start ».' }
    else { Remettre-Services $avant }
    throw $erreur
  }
  Demarrer-Tout
  Afficher-Adresses
  Info 'Refaites « wisal mettre-a-jour » quand l''équipe aura corrigé la version.'
  Write-Host ''; Write-Host 'WISAL_RETOUR_OK' -ForegroundColor Green
}

# Remet les services d'avant la commande, ou dit exactement ce qui est arrêté
function Remettre-Services([string[]]$avant) {
  try { Retablir-Services $avant; if ($avant) { Info 'les services sont dans leur état d''avant.' } }
  catch {
    $manque = @($avant | Where-Object { (Services-Actifs) -notcontains $_ } | ForEach-Object { $Titres[$_] })
    Attention "$($_.Exception.Message)`n    Arrêté(s) : $($manque -join ', '). Pour relancer : wisal start"
  }
}

# La sauvegarde à reprendre avec l'ancien code, ou rien si la base n'a pas changé. Les services continuent de tourner.
function Choisir-Retour($v) {
  Demarrer-Service 'postgres'
  Verifier-Base-Locale
  # Si la base a déjà été migrée, l'ancien code demande aussi les anciennes données
  $journal = "$(Natif { & git -C $DepotBack show "$($v.code.'wisal-backend'):drizzle/meta/_journal.json" })"; Verifier-Code 'lecture des migrations précédentes'
  $connues = @(($journal | ConvertFrom-Json).entries | ForEach-Object { [long]$_.when })
  $sauvegarde = $null
  if (@(Migrations-De-La-Base $BaseDev | Where-Object { $connues -notcontains $_ }).Count) {
    $sauvegarde = Sauvegardes-Presentes | Where-Object { $_.Name -like '*-avant-migration' } | Where-Object {
      try { @((Lire-Json (Join-Path $_.FullName 'manifeste.json')).migrations | Where-Object { $connues -notcontains [long]$_ }).Count -eq 0 } catch { $false } } | Select-Object -First 1
    if (-not $sauvegarde) { Echec 'la base a été migrée et aucune sauvegarde ne correspond au code précédent : rien n''a été modifié. Prévenez l''équipe.' }
    Confirmer 'REVENIR' "Le code du $($v.date) sera remis, avec les données de la sauvegarde $($sauvegarde.Name). L'état actuel est sauvegardé avant."
  }
  return $sauvegarde
}

function Migrer([switch]$SansSauvegarde) {
  Titre 'Schéma de la base'
  Verifier-Base-Locale
  Creer-Base $BaseDev
  $attente = @(Migrations-En-Attente)
  if ($attente.Count -eq 0) { Ok 'schéma déjà à jour'; return }
  Info "$($attente.Count) migration(s) à appliquer, jusqu'à $($attente[-1].tag)"
  $faites = @(Migrations-De-La-Base $BaseDev)
  $sauvegarde = $null
  if (-not $SansSauvegarde -and $faites.Count) {
    Arreter-Services @('worker', 'api')
    # Même migration ratée qu'au démarrage précédent, API jamais relancée depuis : la sauvegarde déjà faite reste la bonne
    if (Test-Path -LiteralPath $FichierEchec) { $x = Lire-Json $FichierEchec; if ([long]$x.derniere -eq $faites[-1] -and (Test-Path -LiteralPath (Join-Path $Sauvegardes "$($x.sauvegarde)\manifeste.json"))) { $sauvegarde = $x.sauvegarde } }
    if ($sauvegarde) { Info "sauvegarde déjà faite avant cette migration : $sauvegarde" }
    else { $sauvegarde = Split-Path (Sauvegarder 'avant-migration' -Automatique) -Leaf }
  }
  try { Npm-Back 'La migration' 'db:migrate:dev' }
  catch {
    $message = $_.Exception.Message
    if (-not $sauvegarde) { throw }
    # drizzle annule toute la migration en cas d'erreur : on le vérifie avant de l'écrire
    if (@(Migrations-De-La-Base $BaseDev).Count -eq $faites.Count) {
      Ecrire-Texte $FichierEchec @((@{ sauvegarde = $sauvegarde; derniere = $faites[-1] } | ConvertTo-Json))
      $message += "`nVos données sont intactes : la migration a été annulée en entier. L'API n'a pas été relancée."
    }
    Echec "$message`nSauvegarde faite avant : $sauvegarde`n$(Conseil-Retour)"
  }
  if (Test-Path -LiteralPath $FichierEchec) { Remove-Item -LiteralPath $FichierEchec -Force }
  Ok 'schéma à jour'
  if ($sauvegarde) { Purger-Sauvegardes }
}

function Magasin-De-Droits-Present([string]$id) {
  if ((Valeur $BaseFga "SELECT count(*) FROM pg_tables WHERE schemaname = 'public' AND tablename = 'store'") -eq '0') { return $false }
  return (Valeur $BaseFga "SELECT count(*) FROM store WHERE id = '$($id -replace '\W')'") -ne '0'
}

function Configurer-Droits {
  # Premier lancement : crée le magasin de droits ; ensuite : met le modèle à jour dans le même magasin, s'il a changé
  $e = Lire-Env $EnvBack
  if ($e['OPENFGA_STORE_ID'] -and -not (Magasin-De-Droits-Present $e['OPENFGA_STORE_ID'])) {
    # Base des droits perdue. Avec des comptes en base, un magasin neuf leur ferait perdre leurs droits sans le dire.
    if ((Valeur $BaseDev 'SELECT count(*) FROM users') -ne '0') { Echec 'la base des droits (openfga) est vide alors que des comptes existent. Restaurez une sauvegarde : « wisal restore ».' }
    $e['OPENFGA_STORE_ID'] = ''
  }
  $modele = Empreinte (Join-Path $DepotBack 'authz\model.json')
  $attendu = "$($e['OPENFGA_STORE_ID']) $($e['OPENFGA_MODEL_ID']) $modele"
  if ($e['OPENFGA_STORE_ID'] -and (Test-Path -LiteralPath $TemoinDroits) -and [IO.File]::ReadAllText($TemoinDroits).Trim() -eq $attendu) { Ok 'droits OpenFGA à jour'; return }
  $arguments = @()
  if ($e['OPENFGA_STORE_ID']) { $arguments = @('--store', $e['OPENFGA_STORE_ID']) }
  $sortie = (Muet 'Initialisation des droits OpenFGA' { Script-Back 'authz:bootstrap' $arguments 2>&1 }) -join "`n"
  $sid = [regex]::Match($sortie, 'OPENFGA_STORE_ID=([A-Z0-9]+)').Groups[1].Value
  $mid = [regex]::Match($sortie, 'OPENFGA_MODEL_ID=([A-Z0-9]+)').Groups[1].Value
  if (-not $sid -or -not $mid) { Echec "initialisation des droits OpenFGA : réponse inattendue`n$sortie" }
  Changer-Env @{ OPENFGA_STORE_ID = $sid; OPENFGA_MODEL_ID = $mid }
  Ecrire-Texte $TemoinDroits @("$sid $mid $modele")
  Ok 'droits OpenFGA prêts'
}

function Attendre-Outbox([int]$secondes = 300) {
  # Les droits passent par une file en base, vidée par le worker
  $montre = [Diagnostics.Stopwatch]::StartNew()     # pas l'heure du PC : elle peut changer pendant l'attente
  while ($montre.Elapsed.TotalSeconds -lt $secondes) {
    if ((Valeur $BaseDev "SELECT count(*) FROM outbox WHERE status = 'pending'") -eq '0') { Ok 'droits appliqués par le worker'; return }
    Start-Sleep -Seconds 2
  }
  Echec "des droits attendent encore après $secondes s. Voir : wisal logs -Nom worker"
}

function Remplir-Exemples {
  Titre 'Données d''exemple'
  foreach ($s in @('seed:legal', 'seed:media', 'seed:demo')) { Info $s; Npm-Back $s $s }
  Attendre-Outbox
  Ecrire-Texte $Temoin @((Get-Date -Format o))
  Ok "textes légaux, articles et comptes d'exemple chargés (identifiants : $ComptesDemo)"
}

# Socle commun des commandes qui travaillent sur la base
function Preparer-Socle {
  Verifier-Configuration
  Refuser-Ports-Pris
  Titre 'Services (PostgreSQL, Redis, OpenFGA)'
  Demarrer-Service 'postgres'
  Verifier-Base-Locale
  Demarrer-Services @('redis', 'openfga')
}

# ------------------------------------------------------------------------------------------------ Sauvegarde
function Limiter-A-Moi([string]$d) {
  # Clés, données personnelles, codes : lisible par vous seul. Toute la liste des droits est remplacée, y compris ceux donnés
  # directement à un autre compte ; ce que le dossier contient ou contiendra en hérite.
  $moi = [Security.Principal.WindowsIdentity]::GetCurrent().User
  $droits = New-Object Security.AccessControl.DirectorySecurity
  $droits.SetAccessRuleProtection($true, $false)
  $droits.AddAccessRule((New-Object Security.AccessControl.FileSystemAccessRule($moi, 'FullControl', 'ContainerInherit, ObjectInherit', 'None', 'Allow')))
  try { [IO.Directory]::SetAccessControl($d, $droits) } catch { Echec "protection de $d : $($_.Exception.GetBaseException().Message)" }
}

function Compter([string]$b, [string]$bFga) {
  $r = [ordered]@{}
  foreach ($c in @(@('comptes', 'users'), @('demandes', 'leads'), @('annonces', 'listings'), @('documents', 'documents'), @('pages', 'cms_pages'))) { $r[$c[0]] = [long](Valeur $b "SELECT count(*) FROM $($c[1])") }
  $r['droitsEnAttente'] = [long](Valeur $b "SELECT count(*) FROM outbox WHERE status = 'pending'")
  $r['droits'] = [long](Valeur $bFga 'SELECT count(*) FROM tuple')
  return $r
}
function Phrase-Comptes($n) { return "$($n.comptes) compte(s), $($n.annonces) annonce(s), $($n.demandes) demande(s), $($n.documents) document(s), $($n.droits) droit(s), $($n.fichiers) fichier(s)" }

function Lister-Fichiers([string]$d) {
  if (-not (Test-Path -LiteralPath $d)) { return @() }
  return @([IO.Directory]::GetFiles($d, '*', [IO.SearchOption]::AllDirectories) | Sort-Object | ForEach-Object { $_.Substring($d.Length + 1) })
}

function Verifier-Place([long]$octets, [string]$quoi) {
  $libre = (New-Object IO.DriveInfo ([IO.Path]::GetPathRoot($Racine))).AvailableFreeSpace
  if ($libre -lt $octets + 500MB) { Echec "espace disque insuffisant pour $quoi ($([math]::Round($libre / 1GB, 1)) Go libres)." }
}

# 'normale' ; 'vide' (aucune table) ; 'abimee' (des tables, mais pas toutes celles que le kit sait compter et sauvegarder)
function Etat-Donnees {
  if (-not (Base-Existe $BaseDev)) { return 'vide' }
  $tables = @(Psql $BaseDev "SELECT tablename FROM pg_tables WHERE schemaname = 'public' AND tablename <> 'spatial_ref_sys'" | Where-Object { $_ })
  if ($tables.Count -eq 0) { return 'vide' }
  if (@('users', 'leads', 'listings', 'documents', 'cms_pages', 'outbox' | Where-Object { $tables -notcontains $_ }).Count -or @(Migrations-De-La-Base $BaseDev).Count -eq 0) { return 'abimee' }
  if (-not (Base-Existe $BaseFga) -or (Valeur $BaseFga "SELECT count(*) FROM pg_tables WHERE schemaname = 'public' AND tablename = 'tuple'") -eq '0') { return 'abimee' }
  return 'normale'
}

# Sauvegarde obligatoire avant de remplacer les données. Une base vide ou abîmée ne doit pas empêcher de la réparer : ce
# qui existe encore est alors copié tel quel, dans un dossier « -brute » que le kit ne sait pas restaurer et ne supprime jamais.
function Sauvegarder-Avant([string]$motif) {
  $etat = Etat-Donnees
  if ($etat -eq 'normale') { return (Sauvegarder $motif -Automatique) }
  Titre "Copie de l'existant ($motif)"
  Arreter-Services @('worker', 'api')
  $fichiers = @(Lister-Fichiers $Stockage)
  if ($etat -eq 'vide' -and $fichiers.Count -eq 0) { Info 'la base est vide et il n''y a aucun fichier : rien à copier.'; return $null }
  $octets = [long]0; foreach ($f in $fichiers) { $octets += (Get-Item -LiteralPath (Join-Path $Stockage $f)).Length }
  $bases = @($BaseDev, $BaseFga | Where-Object { Base-Existe $_ })
  foreach ($b in $bases) { $octets += [long](Valeur 'postgres' "SELECT pg_database_size('$b')") }
  Verifier-Place $octets 'cette copie'
  $d = Join-Path $Sauvegardes ("{0}-{1}-brute" -f (Get-Date -Format 'yyyy-MM-dd_HH-mm-ss'), $motif)
  Nouveau-Dossier $d; Limiter-A-Moi $d
  foreach ($b in $bases) { try { Extraire-Base $b "$d\$b.dump" } catch { Attention "base $b illisible, non copiée : $($_.Exception.Message)" } }
  Copier-Dossier $Stockage "$d\storage"
  Copy-Item -LiteralPath $EnvBack -Destination "$d\env.txt"
  Info "la base est $(if ($etat -eq 'vide') { 'vide' } else { 'incomplète' }) : ce qui existe est copié tel quel dans $d"
  return $null
}
function Extraire-Base([string]$b, [string]$vers) {
  Muet "Sauvegarde de la base $b" { & pg_dump.exe -w -h 127.0.0.1 -p $PortPg -U postgres -Fc -f (Chemin-Postgres $vers) $b 2>&1 } | Out-Null
}

# Écrit une sauvegarde complète et rend son dossier. Les services arrêtés le temps de la copie sont toujours relancés
# par l'appelant (Retablir-Services).
function Sauvegarder([string]$motif, [switch]$Automatique) {
  Titre "Sauvegarde ($motif)"
  Verifier-Base-Locale
  switch (Etat-Donnees) {
    'vide' { Echec 'la base est vide : rien à sauvegarder.' }
    'abimee' { Echec 'la base est incomplète, elle ne donnerait pas une sauvegarde utilisable. Restaurez une sauvegarde précédente : « wisal restore ».' }
  }
  Arreter-Services @('worker', 'api')     # la base, les droits et les fichiers doivent dater du même instant

  $octets = [long](Valeur 'postgres' "SELECT pg_database_size('$BaseDev') + pg_database_size('$BaseFga')")
  foreach ($f in Lister-Fichiers $Stockage) { $octets += (Get-Item -LiteralPath (Join-Path $Stockage $f)).Length }
  Verifier-Place $octets 'la sauvegarde'

  $final = Join-Path $Sauvegardes ("{0}-{1}" -f (Get-Date -Format 'yyyy-MM-dd_HH-mm-ss'), $motif)
  $d = "$final.partiel"
  Nouveau-Dossier $d
  Limiter-A-Moi $d
  foreach ($b in @($BaseDev, $BaseFga)) { Extraire-Base $b "$d\$b.dump" }
  Copier-Dossier $Stockage "$d\storage"
  $e = Lire-Env $EnvBack
  Ecrire-Texte "$d\cles.env" @(@('TOKEN_PEPPER', 'JWT_SECRET', 'OPENFGA_STORE_ID', 'OPENFGA_MODEL_ID') | ForEach-Object { "$_=$($e[$_])" })
  # Mots de passe des comptes d'exemple : ils changent à chaque remise à neuf, ils doivent suivre la base
  if (Test-Path -LiteralPath $ComptesDemo) { Copy-Item -LiteralPath $ComptesDemo -Destination "$d\comptes-demo.txt" }

  $fichiers = Lister-Fichiers "$d\storage"
  Ecrire-Texte "$d\fichiers.txt" @($fichiers | ForEach-Object { "$(Empreinte "$d\storage\$_") $_" })
  $nombres = Compter $BaseDev $BaseFga
  $nombres['fichiers'] = $fichiers.Count
  $codes = [ordered]@{}
  foreach ($depot in $DepotsWisal) { $codes[$depot] = "$(Natif { & git -C (Join-Path $Depots $depot) rev-parse HEAD 2>&1 })".Trim() }
  $pieces = @(Get-ChildItem -LiteralPath $d -File | ForEach-Object { [ordered]@{ nom = $_.Name; octets = $_.Length; sha256 = (Empreinte $_.FullName) } })
  $manifeste = [ordered]@{
    format = 1; date = (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'); motif = $motif; automatique = [bool]$Automatique; code = $codes
    migrations = @(Migrations-De-La-Base $BaseDev)
    versions = [ordered]@{ postgresql = (Valeur $BaseDev 'SHOW server_version'); postgis = (Valeur $BaseDev "SELECT extversion FROM pg_extension WHERE extname = 'postgis'"); openfga = (Version-Outil 'OpenFGA') }
    octets = $octets; nombres = $nombres; pieces = $pieces
  }
  Ecrire-Texte "$d\manifeste.json" @(($manifeste | ConvertTo-Json -Depth 6))
  Controler-Sauvegarde $d -EnCours | Out-Null
  [IO.Directory]::Move($d, $final)          # le nom définitif n'apparaît qu'une fois la copie contrôlée
  Ok "sauvegarde : $final"
  Info (Phrase-Comptes $nombres)
  Info 'Elle contient des données personnelles et des clés : ne la partagez pas et ne l''envoyez pas par e-mail.'
  return $final
}

function Sauvegardes-Presentes {
  if (-not (Test-Path -LiteralPath $Sauvegardes)) { return @() }
  return @(Get-ChildItem -LiteralPath $Sauvegardes -Directory | Where-Object { $_.Name -notlike '*.partiel' -and (Test-Path -LiteralPath (Join-Path $_.FullName 'manifeste.json')) } | Sort-Object Name -Descending)
}

function Taille-Lisible($octets) { if ($octets -ge 1GB) { return "$([math]::Round($octets / 1GB, 1)) Go" }; return "$([math]::Ceiling($octets / 1MB)) Mo" }

# Toutes les copies, « -brute » et inachevées comprises, de la plus récente à la plus ancienne. Une copie est dite supprimable
# si le kit ne la supprimera jamais lui-même, si elle n'a pas été demandée par la personne, et s'il existe une sauvegarde
# complète plus récente.
function Etat-Copies {
  if (-not (Test-Path -LiteralPath $Sauvegardes)) { return }
  $complete = $false
  foreach ($d in Get-ChildItem -LiteralPath $Sauvegardes -Directory | Sort-Object Name -Descending) {
    $octets = [long]0; foreach ($f in $d.GetFiles('*', 'AllDirectories')) { $octets += $f.Length }
    $note = ''
    if ($d.Name -like '*.partiel') { $note = '   (inachevée : peut être supprimée)' }
    elseif ($complete -and $d.Name -match '-(avant-restauration|avant-reinitialisation)(-brute)?$') { $note = '   (peut être supprimée)' }
    if ($d.Name -notlike '*.partiel' -and (Test-Path -LiteralPath (Join-Path $d.FullName 'manifeste.json'))) { $complete = $true }
    [pscustomobject]@{ Nom = $d.Name; Octets = $octets; Note = $note }
  }
}

# Appelée après une migration réussie seulement. Les 10 dernières sauvegardes « avant-migration » sont gardées. Celles faites
# avant une restauration ou une remise à zéro, comme celles demandées par la personne, ne sont jamais supprimées : ce sont
# parfois les seules copies de données effacées.
function Purger-Sauvegardes {
  $ordinaires = @(Sauvegardes-Presentes | Where-Object { try { $m = Lire-Json (Join-Path $_.FullName 'manifeste.json'); $m.automatique -and $m.motif -eq 'avant-migration' } catch { $false } })
  foreach ($vieille in @($ordinaires | Select-Object -Skip 10)) {
    Supprimer-Dossier $vieille.FullName
    Info "ancienne sauvegarde automatique supprimée : $($vieille.Name)"
  }
}

function Controler-Sauvegarde([string]$d, [switch]$EnCours) {
  if ($d -like '*.partiel' -and -not $EnCours) { Echec "sauvegarde inachevée, refusée : $d" }
  $f = Join-Path $d 'manifeste.json'
  if (-not (Test-Path -LiteralPath $f)) { Echec "ce dossier n'est pas une sauvegarde du kit (manifeste.json absent) : $d" }
  try { $m = Lire-Json $f } catch { Echec "sauvegarde refusée, manifeste illisible : $f" }
  if ($m.format -ne 1) { Echec "format de sauvegarde inconnu ($($m.format)) : mettez le kit à jour." }
  $noms = @($m.pieces | ForEach-Object { $_.nom })
  foreach ($attendu in @("$BaseDev.dump", "$BaseFga.dump", 'cles.env', 'fichiers.txt')) { if ($noms -notcontains $attendu) { Echec "sauvegarde refusée, $attendu n'est pas au manifeste." } }
  foreach ($p in $m.pieces) {
    if ($p.nom -ne [IO.Path]::GetFileName($p.nom)) { Echec 'sauvegarde refusée, nom de fichier inattendu dans le manifeste.' }
    $piece = Join-Path $d $p.nom
    if (-not (Test-Path -LiteralPath $piece)) { Echec "sauvegarde refusée, fichier absent : $($p.nom)" }
    if ((Get-Item -LiteralPath $piece).Length -ne $p.octets -or (Empreinte $piece) -ne $p.sha256) { Echec "sauvegarde refusée, fichier modifié ou tronqué : $($p.nom)" }
  }
  $prevus = @([IO.File]::ReadAllLines((Join-Path $d 'fichiers.txt')) | Where-Object { $_ })
  $presents = @(Lister-Fichiers (Join-Path $d 'storage'))
  if ($prevus.Count -ne $presents.Count) { Echec "sauvegarde refusée, $($presents.Count) fichier(s) de contenu au lieu de $($prevus.Count)." }
  foreach ($l in $prevus) {
    $sha, $rel = $l -split ' ', 2
    $contenu = Join-Path $d "storage\$rel"
    if (-not (Test-Path -LiteralPath $contenu) -or (Empreinte $contenu) -ne $sha) { Echec "sauvegarde refusée, fichier de contenu absent ou modifié : $rel" }
  }
  foreach ($b in @($BaseDev, $BaseFga)) { Muet "Lecture de la sauvegarde $b.dump" { & pg_restore.exe --list (Chemin-Postgres "$d\$b.dump") 2>&1 } | Out-Null }
  return $m
}

function Trouver-Sauvegarde([string]$f) {
  if ([IO.Path]::IsPathRooted($f)) { $d = Chemin-Complet $f } else { $d = Join-Path $Sauvegardes $f }
  if (-not (Test-Path -LiteralPath $d -PathType Container)) { Echec "sauvegarde introuvable : $d`nTapez « wisal restore » pour voir la liste." }
  return $d
}

function Lister-Sauvegardes {
  Titre 'Sauvegardes disponibles'
  $liste = @(Sauvegardes-Presentes)
  if ($liste.Count -eq 0) { Info 'aucune. Créez-en une avec « wisal backup ».'; return }
  foreach ($s in $liste) { try { Info "$($s.Name)   $(Phrase-Comptes (Lire-Json (Join-Path $s.FullName 'manifeste.json')).nombres)" } catch { Attention "$($s.Name)   manifeste illisible" } }
  Info ''
  Info "Restaurer : wisal restore -Fichier $($liste[0].Name)"
}

# ------------------------------------------------------------------------------------------------ Bascule réversible
# La nouvelle version est préparée À CÔTÉ (bases *_restauration, dossier donnees\restauration), puis tout est échangé par
# renommage. L'état d'avant reste sous *_avant. bascule.json n'existe que pendant l'échange et la vérification qui le
# suit : tant qu'il est là, la commande suivante (même après une coupure de courant) remet l'état d'avant.
$FichiersSuivis = @{ 'env' = $EnvBack; 'comptes-demo.txt' = $ComptesDemo; 'exemples-charges.txt' = $Temoin; 'modele-droits.txt' = $TemoinDroits }

function Basculer([hashtable]$cles, [string]$motif, [string]$nouveauxComptes = '') {
  Arreter-Services @('site', 'worker', 'api', 'openfga')
  foreach ($b in @($BaseDev, $BaseFga)) { Creer-Base $b; Supprimer-Base "${b}_avant" }     # une base perdue est recréée vide
  if (Test-Path -LiteralPath $FichierEchec) { Remove-Item -LiteralPath $FichierEchec -Force }
  Supprimer-Dossier $DossierAvant
  Nouveau-Dossier $DossierAvant
  Nouveau-Dossier $Stockage
  Limiter-A-Moi $DossierAvant
  foreach ($n in $FichiersSuivis.Keys) { if (Test-Path -LiteralPath $FichiersSuivis[$n]) { Copy-Item -LiteralPath $FichiersSuivis[$n] -Destination (Join-Path $DossierAvant $n) } }

  Ecrire-Texte $FichierBascule @((@{ motif = $motif; date = (Get-Date -Format o) } | ConvertTo-Json))
  foreach ($b in @($BaseDev, $BaseFga)) { Renommer-Base $b "${b}_avant"; Renommer-Base "${b}_restauration" $b }
  [IO.Directory]::Move($Stockage, (Join-Path $DossierAvant 'storage'))
  [IO.Directory]::Move((Join-Path $DossierPrepa 'storage'), $Stockage)
  Changer-Env $cles
  if (Test-Path -LiteralPath $ComptesDemo) { Remove-Item -LiteralPath $ComptesDemo -Force }
  if ($nouveauxComptes -and (Test-Path -LiteralPath $nouveauxComptes)) { Copy-Item -LiteralPath $nouveauxComptes -Destination $ComptesDemo }
  if (Test-Path -LiteralPath $TemoinDroits) { Remove-Item -LiteralPath $TemoinDroits -Force }
  Ok 'données échangées (l''état d''avant est gardé jusqu''à la prochaine restauration)'
}

function Annuler-Bascule {
  # Rejouable : chaque élément n'est remis que si sa copie « avant » existe encore
  Titre 'Retour à l''état d''avant'
  Arreter-Services @('site', 'worker', 'api', 'openfga', 'redis')
  Demarrer-Service 'postgres'
  foreach ($b in @($BaseDev, $BaseFga)) { if (Base-Existe "${b}_avant") { Supprimer-Base $b; Renommer-Base "${b}_avant" $b } }
  $ancien = Join-Path $DossierAvant 'storage'
  if (Test-Path -LiteralPath $ancien) { Supprimer-Dossier $Stockage; [IO.Directory]::Move($ancien, $Stockage) }
  foreach ($n in $FichiersSuivis.Keys) {
    $copie = Join-Path $DossierAvant $n
    if (Test-Path -LiteralPath $copie) { Copy-Item -LiteralPath $copie -Destination $FichiersSuivis[$n] -Force }
    elseif (Test-Path -LiteralPath $FichiersSuivis[$n]) { Remove-Item -LiteralPath $FichiersSuivis[$n] -Force }
  }
  Remove-Item -LiteralPath $FichierBascule -Force
  Ok 'la base, les droits, les fichiers et les clés sont ceux d''avant'
}

function Reprendre-Bascule {
  if (-not (Test-Path -LiteralPath $FichierBascule)) { return }
  Attention 'une restauration ou une remise à zéro a été interrompue.'
  Refuser-Ports-Pris
  Annuler-Bascule
}

# Après l'échange : tout relancer et vérifier. En cas d'échec, l'état d'avant est remis.
function Finir-Bascule([string[]]$avant, [scriptblock]$controle) {
  try {
    Arreter-Services 'redis'                      # Redis ne garde rien : files et sessions repartent de zéro
    Demarrer-Services @('redis', 'openfga')
    Migrer -SansSauvegarde
    Configurer-Droits
    Demarrer-Services @('api', 'worker')
    & $controle
  } catch {
    Mauvais $_.Exception.Message
    Annuler-Bascule
    Retablir-Services $avant
    $message = 'l''opération a échoué : l''état d''avant a été remis, aucune donnée n''est perdue.'
    if (Code-Precedent) { $message += "`n$(Conseil-Retour)`nPuis recommencez." }
    Echec $message
  }
  Remove-Item -LiteralPath $FichierBascule -Force
}

function Attendre-Pret([int]$secondes = 240) {
  # /health/ready : base, Redis et retard de la file des droits
  $montre = [Diagnostics.Stopwatch]::StartNew(); $lu = ''
  while ($montre.Elapsed.TotalSeconds -lt $secondes) {
    $lu = Lire-Sante
    if ($lu -eq 'ok') { Ok 'API prête (base, Redis et droits)'; return }
    Start-Sleep -Seconds 3
  }
  Echec "l'API n'est pas prête après $secondes s ($lu)."
}

function Lire-Sante {
  try { $corps = (Invoke-WebRequest -Uri "http://127.0.0.1:$PortApi/health/ready" -UseBasicParsing -TimeoutSec 20).Content }
  catch {
    if (-not $_.Exception.Response) { return 'l''API ne répond pas' }
    $lecteur = New-Object IO.StreamReader($_.Exception.Response.GetResponseStream()); $corps = $lecteur.ReadToEnd()
  }
  try { $r = $corps | ConvertFrom-Json } catch { return 'réponse illisible' }
  $ko = @($r.checks.PSObject.Properties | Where-Object { $_.Value -ne 'ok' } | ForEach-Object { "$($_.Name) : $($_.Value)" })
  if ($ko.Count -eq 0 -and $r.checks) { return 'ok' }
  return ($ko -join ', ')
}

# Un poste chargé peut dépasser une fois le délai d'un service (OpenFGA : 3 s) : une erreur passagère ne doit pas annuler une
# bonne restauration. Seule l'absence de réponse est réessayée ; une réponse fausse est refusée tout de suite.
function Reessayer([scriptblock]$appel, [int]$secondes = 120) {
  $montre = [Diagnostics.Stopwatch]::StartNew()
  while ($true) {
    try { return (& $appel) } catch { if ($montre.Elapsed.TotalSeconds -ge $secondes) { throw } }
    Start-Sleep -Seconds 3
  }
}

function Controler-Contenu([string]$dossierReference) {
  Attendre-Pret
  # Un droit : le magasin désigné par le .env accepte un droit présent dans la base restaurée
  $e = Lire-Env $EnvBack
  $ligne = "$(@(Psql $BaseFga "SELECT object_type || '|' || object_id || '|' || relation || '|' || _user FROM tuple WHERE store = '$($e['OPENFGA_STORE_ID'])' LIMIT 1")[0])"
  if ($ligne) {
    $t = $ligne -split '\|'
    $corps = @{ authorization_model_id = $e['OPENFGA_MODEL_ID']; tuple_key = @{ user = $t[3]; relation = $t[2]; object = "$($t[0]):$($t[1])" } } | ConvertTo-Json
    $r = Reessayer { Invoke-RestMethod -Method Post -Uri "http://127.0.0.1:$PortFga/stores/$($e['OPENFGA_STORE_ID'])/check" -ContentType 'application/json' -Body $corps -TimeoutSec 30 }
    if (-not $r.allowed) { Echec 'OpenFGA refuse un droit pourtant présent dans la sauvegarde.' }
    Ok 'droits OpenFGA vérifiés'
  }
  # Un fichier : servi par l'API, identique à la sauvegarde
  $public = @(Lister-Fichiers (Join-Path $dossierReference 'storage\public')) | Select-Object -First 1
  if ($public) {
    $tmp = Join-Path $DossierPrepa 'fichier-controle'
    Nouveau-Dossier $DossierPrepa
    Reessayer { Invoke-WebRequest -Uri "http://127.0.0.1:$PortApi/media/$($public -replace '\\', '/')" -OutFile $tmp -UseBasicParsing -TimeoutSec 30 }
    if ((Empreinte $tmp) -ne (Empreinte (Join-Path $dossierReference "storage\public\$public"))) { Echec "le fichier $public n'est pas servi à l'identique." }
    Ok 'fichiers vérifiés'
  }
}

function Restaurer([string]$f, [switch]$Confirmee) {
  $d = Trouver-Sauvegarde $f
  Titre 'Contrôle de la sauvegarde'
  $m = Controler-Sauvegarde $d
  Ok 'empreintes conformes'
  $connues = @(Migrations-Du-Code | ForEach-Object { [long]$_.when })
  if (@($m.migrations | Where-Object { $connues -notcontains [long]$_ }).Count) { Echec 'cette sauvegarde vient d''une version plus récente du code. Lancez d''abord « wisal mettre-a-jour ».' }

  $majeure = [int]("$($m.versions.postgresql)" -split '\.')[0]
  if ($majeure -gt [int]($Archives['PostgreSQL'].Version -split '\.')[0]) { Echec "cette sauvegarde vient de PostgreSQL $majeure, plus récent que celui du kit." }

  Verifier-Configuration
  Refuser-Ports-Pris
  $avant = Services-Actifs
  try {
    Demarrer-Service 'postgres'
    Verifier-Base-Locale
    Info "Sauvegarde du $($m.date) ($($m.motif))"
    Info "  contient      : $(Phrase-Comptes $m.nombres)"
    $etat = Etat-Donnees
    if ($etat -eq 'normale') { $n = Compter $BaseDev $BaseFga; $n['fichiers'] = @(Lister-Fichiers $Stockage).Count; Info "  sera remplacé : $(Phrase-Comptes $n)" }
    else { Info "  sera remplacé : une base $(if ($etat -eq 'vide') { 'vide' } else { 'incomplète' }), $(@(Lister-Fichiers $Stockage).Count) fichier(s)" }
    if (-not $Confirmee) { Confirmer 'RESTAURER' 'Les données actuelles seront remplacées (elles sont sauvegardées avant).' }
    Sauvegarder-Avant 'avant-restauration' | Out-Null
    $besoin = [long]$m.octets
    if (-not $besoin) { $besoin = 5 * [long](@($m.pieces | ForEach-Object { $_.octets }) | Measure-Object -Sum).Sum }     # sauvegarde d'avant cette mention
    Verifier-Place $besoin 'la restauration'

    Titre 'Préparation de la restauration'
    Supprimer-Dossier $DossierPrepa
    foreach ($b in @($BaseDev, $BaseFga)) {
      Supprimer-Base "${b}_restauration"
      Creer-Base "${b}_restauration"
      Muet "Restauration de la base $b" { & pg_restore.exe -w -h 127.0.0.1 -p $PortPg -U postgres -d "${b}_restauration" --no-owner --exit-on-error (Chemin-Postgres "$d\$b.dump") 2>&1 } | Out-Null
    }
    Copier-Dossier "$d\storage" (Join-Path $DossierPrepa 'storage')
    $relu = Compter "${BaseDev}_restauration" "${BaseFga}_restauration"
    $relu['fichiers'] = @(Lister-Fichiers (Join-Path $DossierPrepa 'storage')).Count
    foreach ($c in $relu.Keys) { if ([long]$relu[$c] -ne [long]$m.nombres.$c) { Echec "restauration incomplète ($c : $($relu[$c]) au lieu de $($m.nombres.$c)). Rien n'a été remplacé." } }
    Ok 'données relues et comptées'
  } catch { $erreur = $_; try { Retablir-Services $avant } catch { Attention $_.Exception.Message }; throw $erreur }

  Titre 'Échange'
  $cles = Lire-Env "$d\cles.env"
  try { Basculer $cles 'restauration' "$d\comptes-demo.txt" }
  catch { $erreur = $_; if (Test-Path -LiteralPath $FichierBascule) { Annuler-Bascule }; Retablir-Services $avant; throw $erreur }
  Finir-Bascule $avant { Controler-Contenu $d }
  Supprimer-Dossier $DossierPrepa
  Retablir-Services $avant
  Write-Host ''
  Write-Host 'WISAL_RESTAURATION_OK' -ForegroundColor Green
}

# ------------------------------------------------------------------------------------------------ Remise à neuf
function Reinitialiser {
  Verifier-Configuration
  if ($Complet) { Confirmer 'REINITIALISER' 'TOUT sera effacé : comptes, annonces et fichiers, y compris votre compte super admin (une sauvegarde est faite avant).' }
  else { Confirmer 'REINITIALISER' 'Les données d''exemple seront effacées puis recréées. Vos propres comptes et contenus restent (une sauvegarde est faite avant).' }
  Refuser-Ports-Pris
  $avant = Services-Actifs
  $sauvegarde = $null
  try {
    Preparer-Socle
    if (-not $Complet -and (Etat-Donnees) -eq 'abimee') { Echec 'la base est incomplète : vos contenus ne peuvent pas être gardés à part. Restaurez une sauvegarde (« wisal restore »), ou effacez tout avec « wisal reset-demo -Complet ».' }
    $sauvegarde = Sauvegarder-Avant 'avant-reinitialisation'
    if ($Complet) {
      Supprimer-Dossier $DossierPrepa
      Nouveau-Dossier (Join-Path $DossierPrepa 'storage')
      foreach ($b in @($BaseDev, $BaseFga)) { Supprimer-Base "${b}_restauration"; Creer-Base "${b}_restauration" }
      Titre 'Échange'
      try { Basculer @{ OPENFGA_STORE_ID = ''; OPENFGA_MODEL_ID = '' } 'remise à zéro' }
      catch { $erreur = $_; if (Test-Path -LiteralPath $FichierBascule) { Annuler-Bascule }; throw $erreur }
      Finir-Bascule $avant { Remplir-Exemples; Attendre-Pret }
      Supprimer-Dossier $DossierPrepa
    } else {
      Migrer -SansSauvegarde
      Configurer-Droits
      Demarrer-Service 'worker'
      Titre 'Suppression des données d''exemple'
      Npm-Back 'La suppression des exemples' 'seed:demo' @('--supprimer')
      Remplir-Exemples
    }
  } catch {
    $erreur = $_
    try { Retablir-Services $avant } catch { Attention $_.Exception.Message }
    if ($sauvegarde -and -not $Complet) { Attention "pour revenir à l'état d'avant : wisal restore -Fichier $(Split-Path $sauvegarde -Leaf)" }
    throw $erreur
  }
  Retablir-Services $avant
  Info "Les mots de passe des comptes d'exemple ont changé : $ComptesDemo"
  if ($Complet) { Info 'Votre compte super admin a été effacé : recréez-le avec « wisal admin ».' }
  Write-Host ''
  Write-Host 'WISAL_REINITIALISATION_OK' -ForegroundColor Green
}

# ------------------------------------------------------------------------------------------------ État, journaux, contrôles
function Afficher-Adresses {
  Write-Host ''
  Write-Host 'Wisal tourne sur ce PC :' -ForegroundColor Green
  Write-Host "  Site   http://localhost:$PortSite   (la 1re ouverture de chaque page prend quelques secondes en mode développement)"
  Write-Host "  Admin  http://localhost:$PortAdmin"
  Write-Host "  API    http://localhost:$PortApi/health"
  Write-Host '  Codes de connexion reçus « par e-mail » : wisal logs -Codes'
  Write-Host '  Arrêter : wisal stop (ou Wisal-arreter.cmd)'
}

function Verifier-Etat {
  Titre 'État'
  $tout = $true
  Photographier
  foreach ($s in $Services) {
    $e = Etat-Service $s
    $ou = ''; if ($Ports[$s]) { $ou = " (port $($Ports[$s]))" }
    if ($e.Etat -eq 'kit') { Ok "$($Titres[$s])$ou" }
    elseif ($e.Etat -eq 'etranger') { Mauvais "$($Titres[$s])$ou : port tenu par un autre programme, $($e.Programme)"; $tout = $false }
    else { Mauvais "$($Titres[$s])$ou : à l'arrêt"; $tout = $false }
  }
  if ((Etat-Service 'api').Etat -eq 'kit') {
    $sante = Lire-Sante
    if ($sante -eq 'ok') { Ok 'API : base, Redis et droits' } else { Mauvais "API : $sante"; $tout = $false }
  }
  if (Test-Path -LiteralPath $FichierBascule) { Mauvais 'restauration interrompue : « wisal start » remettra l''état d''avant'; $tout = $false }
  Write-Host ''
  if ($tout) { Write-Host 'WISAL_LOCAL_OK' -ForegroundColor Green } else { Write-Host 'Tout ne tourne pas. Lancez « wisal start » ; si le problème reste, « wisal doctor ».' -ForegroundColor Yellow; $script:CodeSortie = 1 }
}

function Arreter-Tout {
  Titre 'Arrêt'
  Arreter-Services $Services
  # Liste des versions précédentes du kit : ses numéros peuvent désigner aujourd'hui d'autres programmes, on ne s'en sert pas
  if (Test-Path -LiteralPath $AncienneListe) { Remove-Item -LiteralPath $AncienneListe -Force }
  Photographier
  foreach ($s in $Services) { $e = Etat-Service $s; if ($e.Etat -eq 'etranger') { Attention "port $($Ports[$s]) encore occupé, mais par un autre programme : $($e.Programme)" } }
  Ok 'tout est arrêté'
}

function Afficher-Codes {
  # Le worker écrit chaque e-mail dans son journal au lieu de l'envoyer (sauf ceux des comptes d'exemple, écrits par l'API)
  $trouves = @()
  foreach ($s in @('api', 'worker')) {
    foreach ($suffixe in @('.log.1', '.log')) {
      $f = Join-Path $Journaux "$s$suffixe"
      if (-not (Test-Path -LiteralPath $f)) { continue }
      foreach ($bloc in ([regex]::Split((Lire-Fichier-Ouvert $f), '(?m)^(?=\[)') | Where-Object { $_.Contains('Email (mode développement') })) {
        $a = [regex]::Match($bloc, '(?m)^\s+to: "?([^"\r\n]+)').Groups[1].Value
        $objet = [regex]::Match($bloc, '(?m)^\s+subject: "?([^"\r\n]+)').Groups[1].Value
        $texte = [regex]::Match($bloc, '(?ms)^\s+text: (.*)').Groups[1].Value
        $code = [regex]::Match("$objet $texte", '(?<![\d#])\d{6}(?!\d)').Value
        if ($code) { $trouves += [pscustomobject]@{ Heure = [regex]::Match($bloc, '^\[([^\]]+)\]').Groups[1].Value; Code = $code; Adresse = $a; Objet = $objet } }
      }
    }
  }
  if ($trouves.Count -eq 0) { Info 'aucun code pour l''instant (le worker doit tourner : wisal status).'; return }
  $trouves | Select-Object -Last 10 | ForEach-Object { Write-Host ("    {0}   {1}   {2}   {3}" -f $_.Heure, $_.Code, $_.Adresse, $_.Objet) }
}

function Afficher-Journaux {
  if ($Codes) { Titre 'Derniers codes reçus « par e-mail »'; Afficher-Codes; return }
  if ($Suivre) {
    if (-not $Nom) { Echec '-Suivre demande un seul journal, par exemple : wisal logs -Nom api -Suivre' }
    $f = Join-Path $Journaux "$Nom.log"
    if (-not (Test-Path -LiteralPath $f)) { Echec "pas encore de journal : $f" }
    Info 'Ctrl+C pour arrêter l''affichage (le service continue de tourner).'
    Get-Content -LiteralPath $f -Encoding UTF8 -Tail 30 -Wait
    return
  }
  $liste = $Services; if ($Nom) { $liste = @($Nom) }
  foreach ($s in $liste) {
    $f = Join-Path $Journaux "$s.log"
    Titre "$($Titres[$s]) : $f"
    if (Test-Path -LiteralPath $f) { ((Lire-Fichier-Ouvert $f).TrimEnd() -split "`r?`n") | Select-Object -Last 30 | ForEach-Object { Write-Host $_ } } else { Info 'pas encore de journal' }
  }
}

function Version-Outil([string]$outil) {
  $exe = @{ 'Node.js' = 'node\node.exe'; 'Git' = 'git\cmd\git.exe'; 'PostgreSQL' = 'pgsql\bin\postgres.exe'; 'Redis' = 'redis\redis-server.exe'; 'OpenFGA' = 'openfga\openfga.exe' }[$outil]
  if ($outil -eq 'PostGIS') {
    $f = Join-Path $Outils 'pgsql\share\extension\postgis.control'
    if (Test-Path -LiteralPath $f) { return [regex]::Match([IO.File]::ReadAllText($f), 'default_version = ''([\d.]+)').Groups[1].Value }
    return ''
  }
  $exe = Join-Path $Outils $exe
  if (-not (Test-Path -LiteralPath $exe)) { return '' }
  $option = '--version'; if ($outil -eq 'OpenFGA') { $option = 'version' }
  try { $texte = (Natif { & $exe $option 2>&1 } | ForEach-Object { "$_" }) -join ' ' } catch { return '' }      # fichier abîmé
  return [regex]::Match($texte, '(?<=\D)\d+\.\d+(\.\d+)?(\.windows\.\d+)?').Value
}

function Diagnostiquer {
  # Lecture seule. Chaque ligne dit quoi faire.
  $erreurs = 0; $alertes = 0
  Titre "Poste ($Racine)"
  if ([Environment]::Is64BitOperatingSystem) { Ok 'Windows 64 bits' } else { Mauvais 'Windows 64 bits requis'; $erreurs++ }
  $libre = [math]::Round((New-Object IO.DriveInfo ([IO.Path]::GetPathRoot($Racine))).AvailableFreeSpace / 1GB, 1)
  if ($libre -ge 10) { Ok "$libre Go libres" } elseif ($libre -ge 2) { Attention "$libre Go libres : il en faut 10 pour une installation"; $alertes++ } else { Mauvais "$libre Go libres : libérez de la place"; $erreurs++ }
  $memoire = [math]::Round((Get-CimInstance Win32_OperatingSystem).TotalVisibleMemorySize / 1MB)
  if ($memoire -ge 8) { Ok "$memoire Go de mémoire" } else { Attention "$memoire Go de mémoire : 8 au minimum, sinon le site sera très lent"; $alertes++ }
  if ($Racine.Length -gt 80) { Attention 'chemin long : préférez un dossier plus proche de la racine du disque'; $alertes++ }
  $defauts = @(Defauts-Racine)
  foreach ($x in $defauts) { Mauvais $x; $erreurs++ }
  if ($defauts.Count) { Info 'dossier conseillé : wisal install -Racine C:\wisal' }
  if (Test-Path -LiteralPath $Racine) {
    $ouverts = @(Chemins-Ouverts)
    if ($ouverts.Count) { Mauvais "d'autres comptes de ce PC ont accès à : $(Resumer-Chemins $ouverts). « wisal start » retire cet accès"; $erreurs++ }
  }

  Titre 'Outils'
  foreach ($o in @('Node.js', 'Git', 'PostgreSQL', 'PostGIS', 'Redis', 'OpenFGA')) {
    $v = Version-Outil $o; $attendue = $Archives[$o].Version
    if (-not $v) { Mauvais "$o absent : wisal install"; $erreurs++ }
    elseif ($v -eq $attendue) { Ok "$o $v" }
    else { Attention "$o $v au lieu de $attendue : utilisable, installé par une autre version du kit"; $alertes++ }
  }
  $dll = @(Dll-Postgis-Absentes)
  if ((Version-Outil 'PostGIS') -and $dll.Count) { Mauvais "PostGIS incomplet ($($dll -join ', ')) : wisal install"; $erreurs++ }
  foreach ($o in $Archives.Keys) {
    $f = Join-Path $Telech $Archives[$o].Fichier
    if ((Test-Path -LiteralPath $f) -and (Empreinte $f) -ne $Archives[$o].Sha256) { Mauvais "archive altérée : $f. Supprimez ce fichier."; $erreurs++ }
  }

  Titre 'Code et configuration'
  foreach ($d in $DepotsWisal) {
    if (-not (Test-Path -LiteralPath (Join-Path $Depots "$d\package.json"))) { Mauvais "$d absent : wisal install"; $erreurs++; continue }
    if (-not (Test-Path -LiteralPath (Join-Path $Depots "$d\node_modules"))) { Mauvais "$d : dépendances absentes, wisal install"; $erreurs++ }
    elseif ((Test-Path -LiteralPath (Join-Path $Depots "$d\node_modules\.wisal-verrou")) -and -not (Dependances-A-Jour $d)) { Attention "$d : dépendances à mettre à jour, wisal mettre-a-jour"; $alertes++ }
    else { Ok $d }
  }
  $configuree = $false
  try { Verifier-Configuration; $configuree = $true; Ok '.env : ne désigne que cette installation' } catch { Mauvais $_.Exception.Message; $erreurs++ }
  foreach ($x in @(Ecarts-Site)) { Mauvais $x; $erreurs++ }
  if (Test-Path -LiteralPath $EnvBack) {
    try { $e = Lire-Env $EnvBack } catch { $e = @{} }      # déjà signalé ci-dessus
    foreach ($v in @('JWT_SECRET', 'TOKEN_PEPPER', 'WEB_URL', 'ADMIN_URL', 'OPENFGA_STORE_ID', 'OPENFGA_MODEL_ID')) { if (-not $e[$v]) { Attention ".env : $v absent ou vide"; $alertes++ } }
  }

  Titre 'Services'
  Photographier
  $actifs = 0
  foreach ($s in $Services) {
    $x = Etat-Service $s
    if ($x.Etat -eq 'etranger') { Mauvais "port $($Ports[$s]) ($($Titres[$s])) pris par $($x.Programme) : fermez ce programme"; $erreurs++ }
    elseif ($x.Etat -eq 'kit') {
      $actifs++
      $ouvertes = @($x.Adresses | Where-Object { $_ -and $_ -notin @('127.0.0.1', '::1') })
      if ($ouvertes.Count) { Attention "$($Titres[$s]) visible depuis le réseau ($($ouvertes -join ', ')) : wisal stop, puis wisal start"; $alertes++ } else { Ok "$($Titres[$s]) : en marche, visible de ce PC seulement" }
    } else { Info "$($Titres[$s]) : à l'arrêt" }
  }
  if ((Etat-Service 'api').Etat -eq 'kit' -and (Etat-Service 'worker').Etat -ne 'kit') { Mauvais 'le worker est arrêté : ni e-mails, ni codes, ni droits. Lancez « wisal start »'; $erreurs++ }

  Titre 'Données'
  if (Test-Path -LiteralPath $FichierBascule) { Mauvais 'restauration interrompue : « wisal start » remettra l''état d''avant'; $erreurs++ }
  if ($configuree -and (Etat-Service 'postgres').Etat -eq 'kit') {
    try {
      Verifier-Base-Locale
      $n = @(Migrations-En-Attente).Count
      if ($n) { Attention "$n migration(s) en attente : wisal migrate"; $alertes++ } else { Ok 'schéma à jour' }
    } catch { Mauvais $_.Exception.Message; $erreurs++ }
  } else { Info 'base arrêtée : schéma non contrôlé' }
  $copies = @(Etat-Copies)
  if ($copies.Count) {
    Ok "$($copies.Count) copie(s) dans $Sauvegardes : $(Taille-Lisible (($copies | Measure-Object -Property Octets -Sum).Sum)) en tout"
    foreach ($c in $copies) { Info ("  {0,9}  {1}{2}" -f (Taille-Lisible $c.Octets), $c.Nom, $c.Note) }
    if (@($copies | Where-Object { $_.Note }).Count) { Info 'Place à gagner : supprimez vous-même les copies marquées, si vous n''avez plus besoin de leurs données.' }
  }
  if (-not @(Sauvegardes-Presentes).Count) { Attention 'aucune sauvegarde : wisal backup'; $alertes++ }
  if (Test-Path -LiteralPath $AncienneListe) { Info 'processus.txt : ancien fichier, retiré au prochain « wisal stop »' }

  Write-Host ''
  if ($erreurs) { Write-Host "$erreurs erreur(s), $alertes point(s) d'attention" -ForegroundColor Red; $script:CodeSortie = 1 }
  else { Write-Host "WISAL_DIAGNOSTIC_OK ($alertes point(s) d'attention)" -ForegroundColor Green }
}

function Tester-Page([string]$quoi, [string]$url) {
  try {
    $r = Invoke-WebRequest -Uri $url -UseBasicParsing -TimeoutSec 300
    if ($r.StatusCode -eq 200 -and $r.Content.Contains('</html>')) { Ok "$quoi : $url"; return }
    Mauvais "$quoi : réponse inattendue ($($r.StatusCode))"
  } catch { Mauvais "$quoi : $($_.Exception.Message)" }
  $script:CodeSortie = 1
}

function Tester-Kit-Lance {
  Verifier-Etat
  if ($script:CodeSortie) { return }
  Titre 'Pages (la première ouverture peut prendre une minute)'
  Tester-Page 'Site, accueil' "http://localhost:$PortSite/"
  Tester-Page 'Admin, connexion' "http://localhost:$PortAdmin/"
  Titre 'Réseau'
  foreach ($s in $Services) {
    $ouvertes = @((Etat-Service $s).Adresses | Where-Object { $_ -and $_ -notin @('127.0.0.1', '::1') })
    if ($ouvertes.Count) { Mauvais "$($Titres[$s]) écoute aussi sur $($ouvertes -join ', ')"; $script:CodeSortie = 1 }
  }
  foreach ($x in @(Ecarts-Site)) { Mauvais $x; $script:CodeSortie = 1 }
  if (-not $script:CodeSortie) { Ok 'tous les services n''écoutent que sur ce PC'; Write-Host ''; Write-Host 'WISAL_TEST_OK' -ForegroundColor Green }
}

function Tester-Backend {
  Prendre-Verrou
  Reprendre-Bascule
  Verifier-Configuration
  Refuser-Ports-Pris
  $avant = Services-Actifs
  try {
    Demarrer-Services @('postgres', 'redis')
    Verifier-Base-Locale
    # Base et Redis à part : la base de développement n'est pas touchée
    if (-not (Base-Existe 'wisal_test')) { Psql 'postgres' "CREATE DATABASE wisal_test TEMPLATE template0 LOCALE_PROVIDER icu ICU_LOCALE 'und' LOCALE 'C'" | Out-Null }
    $env:TEST_DATABASE_URL = "postgresql://postgres@127.0.0.1:$PortPg/wisal_test"
    $env:REDIS_URL = "redis://127.0.0.1:$PortRedis/9"
    $env:OPENFGA_BIN = Join-Path $Outils 'openfga\openfga.exe'
    $tranches = 8; if ($Filtre) { $tranches = 1 }
    Push-Location -LiteralPath $DepotBack
    try {
      for ($i = 1; $i -le $tranches; $i++) {
        Titre "Tests de l'API, partie $i sur $tranches"
        $arguments = @('node_modules\vitest\vitest.mjs', 'run', '--testTimeout=180000', '--hookTimeout=180000')
        if ($Filtre) { $arguments += $Filtre } else { $arguments += "--shard=$i/$tranches" }
        Natif { Sans-Reseau { & node.exe $arguments } }
        if ($LASTEXITCODE -ne 0) { $script:CodeSortie = 1 }
      }
    } finally { Pop-Location }
  } finally { Nettoyer-Environnement; Retablir-Services $avant }
  if ($script:CodeSortie) { Mauvais 'des tests ont échoué' } else { Write-Host 'WISAL_TEST_BACKEND_OK' -ForegroundColor Green }
}

# Une réponse collée, ou envoyée par un programme, peut commencer par une marque d'encodage (BOM) ou être entourée d'espaces.
# Sur une console qui n'est pas en UTF-8, les trois octets de cette marque sont lus comme trois autres signes.
function Retirer-Marque([string]$t) {
  foreach ($m in @([string][char]0xFEFF, [Console]::InputEncoding.GetString([byte[]](0xEF, 0xBB, 0xBF)))) { if ($m -and $t.StartsWith($m, [StringComparison]::Ordinal)) { $t = $t.Substring($m.Length) } }
  return $t
}
function Nettoyer-Reponse([string]$t) { return (Retirer-Marque $t).Trim([char[]](0xFEFF, 0x200B, 0xA0, 0x20, 0x09, 0x0D, 0x0A)) }

# Mêmes règles que l'API (wisal-backend, auth.schema.ts). Rend la raison du refus, ou rien si la réponse convient.
function Refus-Email([string]$v) {
  if ($v.Length -gt 254 -or $v -notmatch "^([a-z0-9_'+\-]+\.)*[a-z0-9_'+\-]*[a-z0-9_+\-]@([a-z0-9][a-z0-9\-]*\.)+[a-z]{2,}$") { return 'adresse e-mail invalide, exemple : prenom.nom@exemple.ma' }
}
function Refus-Nom([string]$v) { if (-not $v) { return 'réponse vide' }; if ($v.Length -gt 80) { return '80 caractères au plus' }; if ($v -match '[\x00-\x1F]') { return 'signe non accepté' } }
function Refus-Telephone([string]$v) {
  if (($v -replace '[\s.\-()]' -replace '^00212', '+212' -replace '^0(?=[5-7]\d{8}$)', '+212') -notmatch '^\+212[5-7][0-9]{8}$') { return 'numéro marocain invalide, exemple : 0612345678 ou +212612345678' }
}
function Refus-MotDePasse([string]$v) {
  if ($v.Length -lt 10) { return 'le mot de passe doit contenir au moins 10 caractères' }
  if ($v.Length -gt 128) { return 'le mot de passe ne doit pas dépasser 128 caractères' }
  if ($v -cnotmatch '[A-Za-zÀ-ÿ]' -or $v -notmatch '[0-9]') { return 'le mot de passe doit contenir au moins une lettre et un chiffre' }
  if ($v -ne $v.Trim()) { return 'le mot de passe ne doit ni commencer ni finir par une espace' }
}

$MessageAbandon = 'trois réponses refusées : aucun compte n''a été créé. Relancez « wisal admin ».'
function Demander([string]$question, [string]$controle) {
  for ($essai = 1; $essai -le 3; $essai++) {
    $reponse = Nettoyer-Reponse (Lire-Reponse $question)
    $refus = & $controle $reponse
    if (-not $refus) { return $reponse }
    Attention "$refus."
  }
  Echec $MessageAbandon
}
# Réponses envoyées par un programme et non tapées : toutes lues au même endroit (Read-Host garderait pour lui les lignes
# suivantes), et jamais réécrites à l'écran
function Lire-Ligne([string]$question) {
  Write-Host "$question :"
  # Même lecteur du début à la fin : changer InputEncoding (Lancer-Creation) en crée un autre, qui a perdu les lignes déjà lues
  if (-not $script:Clavier) { $script:Clavier = [Console]::In }
  return (Retirer-Marque "$($script:Clavier.ReadLine())")
}
function Lire-Reponse([string]$question) { if ([Console]::IsInputRedirected) { return (Lire-Ligne $question) }; return "$(Read-Host $question)" }
function Lire-Secret([string]$question) {
  if ([Console]::IsInputRedirected) { return (Lire-Ligne $question) }
  $cache = Read-Host $question -AsSecureString
  $adresse = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($cache)
  try { return [Runtime.InteropServices.Marshal]::PtrToStringBSTR($adresse) } finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($adresse) }
}
function Demander-MotDePasse {
  for ($essai = 1; $essai -le 3; $essai++) {
    $mdp = Lire-Secret 'Mot de passe (10 caractères au moins, il ne s''affiche pas)'
    $refus = Refus-MotDePasse $mdp
    # Tapé sans être vu : une faute de frappe enfermerait la personne dehors
    if (-not $refus -and (Lire-Secret 'Le même mot de passe, une seconde fois') -cne $mdp) { $refus = 'les deux saisies sont différentes' }
    if (-not $refus) { return $mdp }
    Attention "$refus."
  }
  Echec $MessageAbandon
}

# Argument tel que Windows le rendra au programme : guillemets et barres obliques inverses compris
function Citer([string]$a) { return '"' + (($a -replace '(\\*)"', '$1$1\"') -replace '(\\+)$', '$1$1') + '"' }

# Lance le script de création. Le mot de passe passe par l'entrée du programme : ni argument, ni variable, ni écran.
function Lancer-Creation([hashtable]$r) {
  $options = @('--import', 'tsx', (Entree-Script 'admin:create'), '--email', $r.email, '--first', $r.prenom, '--last', $r.nom, '--phone', $r.telephone)
  $i = New-Object Diagnostics.ProcessStartInfo (Join-Path $Outils 'node\node.exe'), (($options | ForEach-Object { Citer $_ }) -join ' ')
  $i.WorkingDirectory = $DepotBack; $i.UseShellExecute = $false; $i.CreateNoWindow = $true
  $i.RedirectStandardInput = $true; $i.RedirectStandardOutput = $true; $i.RedirectStandardError = $true
  $i.StandardOutputEncoding = [Text.Encoding]::UTF8; $i.StandardErrorEncoding = [Text.Encoding]::UTF8
  # .NET écrit d'abord la marque d'encodage de la console (65001) dans l'entrée du programme : elle entrerait dans le mot de passe
  $codage = [Console]::InputEncoding
  try {
    [Console]::InputEncoding = New-Object Text.UTF8Encoding($false)
    $p = Sans-Reseau { [Diagnostics.Process]::Start($i) }
  } finally { [Console]::InputEncoding = $codage }
  $sortie = $p.StandardOutput.ReadToEndAsync(); $erreurs = $p.StandardError.ReadToEndAsync()
  try { $octets = [Text.Encoding]::UTF8.GetBytes("$($r.motDePasse)`n"); $p.StandardInput.BaseStream.Write($octets, 0, $octets.Length); $p.StandardInput.Close() } catch [IO.IOException] { }   # déjà arrêté : sa sortie dit pourquoi
  $p.WaitForExit()
  return @{ Code = $p.ExitCode; Texte = "$($sortie.Result)`n$($erreurs.Result)".Replace($r.motDePasse, '***').Replace($r.motDePasse.Replace('\', '\\').Replace('"', '\"'), '***') }
}

function Creer-Admin {
  $r = @{}
  $questions = [ordered]@{
    email = { (Demander 'E-mail du compte super admin' 'Refus-Email').ToLowerInvariant() }
    prenom = { Demander 'Prénom' 'Refus-Nom' }
    nom = { Demander 'Nom' 'Refus-Nom' }
    telephone = { Demander 'Téléphone marocain (ex. 0612345678)' 'Refus-Telephone' }
    motDePasse = { Demander-MotDePasse }
  }
  $aPoser = @($questions.Keys)
  for ($essai = 1; $essai -le 3; $essai++) {
    foreach ($q in $aPoser) { $r[$q] = & $questions[$q] }
    $x = Lancer-Creation $r
    if ($x.Code -eq 0) { Attendre-Outbox; Ok "compte créé : connectez-vous sur http://localhost:$PortAdmin"; return }
    # Règle de l'API plus stricte que celles ci-dessus : sa phrase est affichée, et la question concernée reposée
    $phrases = @([regex]::Matches($x.Texte, '"message":\s*"((?:[^"\\]|\\.)*)"') | ForEach-Object { $_.Groups[1].Value })
    if ($x.Texte -notmatch 'ZodError' -or -not $phrases.Count) {
      $utile = @($x.Texte -split "`r?`n" | Where-Object { $_ -match '^\s*(\w*Error|error)\b.*:' } | Select-Object -First 1)
      Echec "la création du compte a échoué (code $($x.Code)) : $("$utile".Trim())`nAucun compte n'a été créé. Voir « wisal doctor »."
    }
    $phrases | ForEach-Object { Attention "refusé par l'API : $_" }
    $aPoser = @(switch -Regex ($phrases -join ' ') { 'mail' { 'email' } 'phone' { 'telephone' } 'mot de passe' { 'motDePasse' } })
    if (-not $aPoser.Count) { $aPoser = @($questions.Keys) }
  }
  Echec $MessageAbandon
}

function Demarrer-Tout {
  Preparer-Socle
  Migrer
  Configurer-Droits
  Titre 'API, worker, site et admin'
  try { Demarrer-Services @('api', 'worker', 'site', 'admin') }
  catch { if (Code-Precedent) { Echec "$($_.Exception.Message)`n$(Conseil-Retour)" }; throw }
  Noter-Code
}

# ------------------------------------------------------------------------------------------------ Actions
$CodeSortie = 0
$Verrou = $null
$AncienCodage = $null
try { $AncienCodage = [Console]::OutputEncoding; [Console]::OutputEncoding = New-Object Text.UTF8Encoding($false) } catch { }

try {
  Nettoyer-Environnement
  Ajouter-Chemins
  if ($Oui -and -not $EstEssai) { Echec '-Oui est refusé ici, il est réservé aux essais du kit.' }

  switch ($Commande) {
    'installer' {
      if (-not [Environment]::Is64BitOperatingSystem) { Echec 'Windows 64 bits requis' }
      Verifier-Racine -DemanderDossier
      Prendre-Verrou
      Reprendre-Bascule
      Refuser-Ports-Pris
      Arreter-Services @('admin', 'site', 'worker', 'api')     # npm ne peut pas remplacer des fichiers ouverts
      Installer-Outils
      Cloner-Depots
      Ecrire-Configuration
      Verifier-Configuration
      Installer-Dependances
      Initialiser-Base
      Demarrer-Tout
      if (Test-Path -LiteralPath $Temoin) { Ok 'données d''exemple déjà chargées' } else { Remplir-Exemples }
      Afficher-Adresses
      Write-Host ''
      Write-Host 'Étape suivante : créez votre compte super admin avec « wisal admin » (ou Wisal-admin.cmd).' -ForegroundColor Cyan
    }
    'demarrer' {
      Verifier-Configuration
      Prendre-Verrou
      Reprendre-Bascule
      Demarrer-Tout
      Afficher-Adresses
    }
    'arreter' { Prendre-Verrou; Arreter-Tout }
    'etat' { Verifier-Etat }
    'admin' {
      Verifier-Configuration
      Prendre-Verrou
      Reprendre-Bascule
      Refuser-Ports-Pris
      $avant = Services-Actifs
      try { Preparer-Socle; Migrer; Configurer-Droits; Demarrer-Service 'worker'; Titre 'Compte super admin'; Creer-Admin } finally { Retablir-Services $avant }
    }
    'mettre-a-jour' {
      Verifier-Configuration
      Prendre-Verrou
      Reprendre-Bascule
      Arreter-Tout
      if (-not (Test-Path -LiteralPath $FichierCode)) { Noter-Code }     # pour « wisal revenir »
      Cloner-Depots
      Installer-Dependances
      Write-Host ''
      Write-Host 'Code à jour. Lancez « wisal start » : si le schéma change, une sauvegarde est faite avant.' -ForegroundColor Cyan
    }
    'revenir' { Verifier-Configuration; Prendre-Verrou; Reprendre-Bascule; Revenir }
    'diagnostic' { Diagnostiquer }
    'journaux' { Afficher-Journaux }
    'migrer' {
      Verifier-Configuration
      Prendre-Verrou
      Reprendre-Bascule
      Refuser-Ports-Pris
      $avant = Services-Actifs
      # En cas d'échec, l'API n'est volontairement pas relancée sur un schéma à moitié mis à jour
      Preparer-Socle; Migrer; Configurer-Droits
      Retablir-Services $avant
      Write-Host ''; Write-Host 'WISAL_MIGRATION_OK' -ForegroundColor Green
    }
    'exemples' {
      Verifier-Configuration
      Prendre-Verrou
      Reprendre-Bascule
      Refuser-Ports-Pris
      $avant = Services-Actifs
      try { Preparer-Socle; Migrer; Configurer-Droits; Demarrer-Service 'worker'; Remplir-Exemples } finally { Retablir-Services $avant }
      Write-Host ''; Write-Host 'WISAL_EXEMPLES_OK' -ForegroundColor Green
    }
    'sauvegarder' {
      Verifier-Configuration
      Prendre-Verrou
      Reprendre-Bascule
      Refuser-Ports-Pris
      $avant = Services-Actifs
      try { Demarrer-Service 'postgres'; Sauvegarder 'manuelle' | Out-Null } finally { Retablir-Services $avant }
      Write-Host ''; Write-Host 'WISAL_SAUVEGARDE_OK' -ForegroundColor Green
    }
    'restaurer' {
      if (-not $Fichier) { Lister-Sauvegardes; break }
      Verifier-Configuration
      Prendre-Verrou
      Reprendre-Bascule
      Restaurer $Fichier
    }
    'reinitialiser' { Verifier-Configuration; Prendre-Verrou; Reprendre-Bascule; Reinitialiser }
    'tester' {
      if ($Backend) { Tester-Backend }
      elseif ($Kit) {
        $essai = Join-Path (Split-Path $PSScriptRoot -Parent) 'tests\tester-kit-local.ps1'
        if (-not (Test-Path -LiteralPath $essai)) { Echec 'les tests du kit ne sont livrés qu''avec le dépôt wisal-Deploy (tests\tester-kit-local.ps1).' }
        Natif { & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $essai -Rapide }
        $CodeSortie = $LASTEXITCODE
      }
      else { Tester-Kit-Lance }
    }
    default { ([IO.File]::ReadAllText($PSCommandPath) -split '#>', 2)[0] -replace '(?s)^.*?<#\r?\n', '' | Write-Host }
  }
} catch {
  Write-Host ''
  Write-Host "ERREUR : $($_.Exception.Message)" -ForegroundColor Red
  # Une erreur imprévue (pas un message du kit) : la ligne aide à la corriger
  if ($_.CategoryInfo.Category -ne 'OperationStopped') { Write-Host "  (ligne $($_.InvocationInfo.ScriptLineNumber) de wisal-local.ps1)" -ForegroundColor DarkGray }
  $CodeSortie = 1
} finally {
  if ($Verrou) { $Verrou.Dispose() }
  if ($AncienCodage) { try { [Console]::OutputEncoding = $AncienCodage } catch { } }
}
exit $CodeSortie
