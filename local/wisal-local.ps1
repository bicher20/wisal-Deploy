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

  Options communes : -Racine <dossier> et -DecalagePorts <n> (pour une seconde installation sur le même PC).

  Adresses : site http://localhost:3000 · admin http://localhost:3200 · API http://localhost:4000
  Codes de connexion par e-mail : en local, aucun e-mail n'est envoyé ; tapez « wisal logs -Codes ».

  Compatible Windows PowerShell 5.1 (celui livré avec Windows 10/11).
#>
param(
  [Parameter(Position = 0)]
  [ValidateSet('installer', 'demarrer', 'arreter', 'etat', 'admin', 'mettre-a-jour', 'aide',
    'diagnostic', 'journaux', 'migrer', 'exemples', 'sauvegarder', 'restaurer', 'reinitialiser', 'tester',
    'install', 'start', 'stop', 'status', 'update', 'help',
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
  'install' = 'installer'; 'start' = 'demarrer'; 'stop' = 'arreter'; 'status' = 'etat'; 'update' = 'mettre-a-jour'; 'help' = 'aide'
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
function Chemin-Complet([string]$c) { return [IO.Path]::GetFullPath($c.Trim('"', ' ')).TrimEnd('\') }

$RacineParDefaut = Chemin-Complet (Join-Path $env:USERPROFILE 'wisal-local')
if ($Racine) { $Racine = Chemin-Complet $Racine } else { $Racine = $RacineParDefaut }
$EstRacineParDefaut = $Racine -eq $RacineParDefaut

$FichierKit = Join-Path $Racine 'kit.json'
$Decalage = $DecalagePorts
if (Test-Path -LiteralPath $FichierKit) {
  $Decalage = [int]([IO.File]::ReadAllText($FichierKit) | ConvertFrom-Json).decalagePorts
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

# Suppression qui ne suit jamais une jonction : « rd » retire le lien, pas le contenu de sa cible
function Supprimer-Dossier([string]$d) {
  if (-not (Test-Path -LiteralPath $d)) { return }
  if ((Get-Item -LiteralPath $d -Force).Attributes -band [IO.FileAttributes]::ReparsePoint) { [IO.Directory]::Delete($d, $false); return }
  Natif { & cmd.exe /d /c rd /s /q "$d" 2>&1 | Out-Null }
  if (Test-Path -LiteralPath $d) { Echec "impossible de supprimer $d (fichier ouvert par un autre programme ?)" }
}

function Ecrire-Texte([string]$f, [string[]]$lignes) {
  # UTF-8 sans BOM (dotenv lirait le BOM comme une partie du premier nom de variable)
  [IO.File]::WriteAllLines($f, $lignes, (New-Object Text.UTF8Encoding($false)))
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

# PostgreSQL échoue si son propre chemin contient un accent (« invalid byte sequence », constaté le 23/12/2026 : un
# profil Windows « Rédouane » suffit). On lui donne alors le nom court du même dossier (KITESS~1), sans accent.
function Chemin-Postgres([string]$c) {
  if ($c -notmatch '[^\x20-\x7E]') { return $c }
  if (-not (Test-Path -LiteralPath $Racine)) { return $c }
  $court = (New-Object -ComObject Scripting.FileSystemObject).GetFolder($Racine).ShortPath
  if ($court -match '[^\x20-\x7E]') { Echec "PostgreSQL n'accepte pas les accents du chemin $Racine. Choisissez un autre dossier, par exemple : wisal install -Racine C:\wisal" }
  return $court + $c.Substring($Racine.Length)
}

function Ajouter-Chemins {
  foreach ($c in @('openfga', 'redis', 'pgsql\bin', 'gh\bin', 'git\cmd', 'node')) {
    $c = Join-Path $Outils $c
    if (($env:Path -split ';') -notcontains $c) { $env:Path = "$c;$env:Path" }
  }
}

# dotenv ne remplace pas une variable déjà définie : une variable DATABASE_URL de la session Windows ferait travailler
# les scripts sur une autre base que celle du .env contrôlé. On retire donc de ce processus tout ce que l'API sait lire.
function Nettoyer-Environnement {
  $noms = @('DATABASE_URL', 'TEST_DATABASE_URL', 'REDIS_URL', 'NODE_ENV', 'NODE_OPTIONS', 'PORT', 'HOST', 'HOSTNAME', 'STORAGE_LOCAL_ROOT', 'WEB_URL',
    'ADMIN_URL', 'JWT_SECRET', 'TOKEN_PEPPER', 'RESEND_API_KEY', 'DEMO_DATA_ALLOWED', 'DEMO_ACCOUNTS_FILE')
  $contrat = Join-Path $DepotBack 'env.schema.json'
  if (Test-Path -LiteralPath $contrat) {
    $noms += [regex]::Matches([IO.File]::ReadAllText($contrat), '"([A-Z][A-Z0-9_]{2,})"') | ForEach-Object { $_.Groups[1].Value }
  }
  $noms += Get-ChildItem Env: | Where-Object { $_.Name -match '^(PG[A-Z]+|OPENFGA_\w+|NEXT_PUBLIC_\w+)$' } | ForEach-Object { $_.Name }
  foreach ($n in ($noms | Select-Object -Unique)) { [Environment]::SetEnvironmentVariable($n, $null, 'Process') }
  $env:PGCLIENTENCODING = 'UTF8'
  $env:LC_MESSAGES = 'C'          # messages de PostgreSQL en anglais : les accents seraient illisibles à l'écran
  $env:NEXT_TELEMETRY_DISABLED = '1'
}

function Prendre-Verrou {
  Nouveau-Dossier $Racine
  try { $script:Verrou = New-Object IO.FileStream((Join-Path $Racine 'kit.verrou'), [IO.FileMode]::OpenOrCreate, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None) }
  catch [IO.IOException] { Echec 'une autre commande du kit est en cours. Attendez qu''elle se termine, puis recommencez.' }
  foreach ($d in @($Journaux, $Donnees)) { Nouveau-Dossier $d }
  if (-not (Test-Path -LiteralPath $FichierKit)) {
    Ecrire-Texte $FichierKit @((@{ format = 1; racine = $Racine; decalagePorts = $Decalage } | ConvertTo-Json))
  }
}

function Confirmer([string]$mot, [string]$question) {
  if ($Oui) {
    # Réservé aux essais automatiques : l'installation habituelle demande toujours une confirmation à la personne
    if ($EstRacineParDefaut) { Echec '-Oui est refusé sur l''installation par défaut : lancez la commande sans -Oui et confirmez.' }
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
  return Start-Process -FilePath 'cmd.exe' -ArgumentList '/d', '/s', '/c', "`"$commande > `"$log`" 2>&1`"" -WorkingDirectory $dossier -WindowStyle Hidden -PassThru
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
  $node = "`"$Outils\node\node.exe`""
  switch ($service) {
    'postgres' {
      $log = Join-Path $Journaux 'postgres.log'
      Tourner-Journal $log
      # Pas de « | Out-Null » ni de redirection : PostgreSQL hériterait du tuyau et le garderait ouvert tant qu'il tourne,
      # et PowerShell attendrait indéfiniment (blocage constaté le 22/12/2026). Start-Process sans redirection ne
      # transmet aucun descripteur ; on n'attend que pg_ctl (-w : il rend la main quand la base accepte les connexions).
      $pgctl = Start-Process -FilePath (Chemin-Postgres (Join-Path $Outils 'pgsql\bin\pg_ctl.exe')) -WindowStyle Hidden -PassThru -ArgumentList @(
        '-D', "`"$(Chemin-Postgres $PgDonnees)`"", '-l', "`"$log`"", '-o', "`"-p $PortPg -c listen_addresses=127.0.0.1`"", '-w', '-t', '120', 'start')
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
    Natif { & $tar -xf $archive -C $dest }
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
    Extraire (Telecharger $outil) $cible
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
    foreach ($sous in @('bin', 'lib', 'share')) { Copier-Dossier (Join-Path $tmp $sous) (Join-Path $Outils "pgsql\$sous") }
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
  if ($modifies.Count) {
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
      Info "$d : mise à jour"
      Garder-Fins-De-Ligne $chemin $d
      Natif { & git $sansCompte -C $chemin pull --quiet --ff-only }; Verifier-Code "git pull ($d)"
    } else {
      Natif { & git $sansCompte clone --quiet -c core.autocrlf=false "https://github.com/$Proprietaire/$d.git" $chemin }; Verifier-Code "git clone ($d)"
    }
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
    Push-Location -LiteralPath (Join-Path $Depots $d)
    try { Natif { & npm.cmd ci --no-audit --no-fund }; Verifier-Code "npm ci ($d)" } finally { Pop-Location }
    Ecrire-Texte (Join-Path $Depots "$d\node_modules\.wisal-verrou") @((Empreinte (Join-Path $Depots "$d\package-lock.json")))
    Ok $d
  }
}

function Initialiser-Base {
  Titre 'Base de données locale'
  if (-not (Test-Path -LiteralPath (Join-Path $PgDonnees 'PG_VERSION'))) {
    Muet 'initdb' { & "$(Chemin-Postgres "$Outils\pgsql\bin\initdb.exe")" -D (Chemin-Postgres $PgDonnees) -U postgres -A trust -E UTF8 --locale=C --locale-provider=icu --icu-locale=und 2>&1 } | Out-Null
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

function Lire-Env([string]$f) {
  $h = @{}
  foreach ($l in [IO.File]::ReadAllLines($f)) {
    if ($l -match '^\s*(?:export\s+)?([A-Za-z_][A-Za-z0-9_]*)\s*=\s*(.*?)\s*$') { $h[$Matches[1]] = $Matches[2].Trim('"', '''') }
  }
  return $h
}

function Changer-Env([hashtable]$valeurs) {
  $garde = @([IO.File]::ReadAllLines($EnvBack) | Where-Object { $c = ($_ -split '=', 2)[0].Trim(); -not $valeurs.ContainsKey($c) })
  # Première ligne abîmée par les versions précédentes du kit (accents relus dans le mauvais codage à chaque démarrage)
  $garde = @($garde | ForEach-Object { if ($_ -match '^# G.*wisal-local\.ps1') { '# Généré par wisal-local.ps1 : environnement de développement sur ce PC uniquement' } else { $_ } })
  foreach ($c in ($valeurs.Keys | Sort-Object)) { $garde += "$c=$($valeurs[$c])" }
  # Écriture à côté puis remplacement : une coupure ne laisse jamais un .env à moitié écrit
  Ecrire-Texte "$EnvBack.nouveau" $garde
  Move-Item -LiteralPath "$EnvBack.nouveau" -Destination $EnvBack -Force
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

function Npm-Back([string]$quoi, [string[]]$arguments) {
  Push-Location -LiteralPath $DepotBack
  try { Natif { & npm.cmd run -s $arguments }; Verifier-Code $quoi } finally { Pop-Location }
}

function Migrer([switch]$SansSauvegarde) {
  Titre 'Schéma de la base'
  Verifier-Base-Locale
  Creer-Base $BaseDev
  $attente = @(Migrations-En-Attente)
  if ($attente.Count -eq 0) { Ok 'schéma déjà à jour'; return }
  Info "$($attente.Count) migration(s) à appliquer, jusqu'à $($attente[-1].tag)"
  $sauvegarde = $null
  if (-not $SansSauvegarde -and @(Migrations-De-La-Base $BaseDev).Count) {
    Arreter-Services @('worker', 'api')
    $sauvegarde = Sauvegarder 'avant-migration' -Automatique
  }
  try { Npm-Back 'La migration' @('db:migrate:dev') }
  catch {
    if ($sauvegarde) { Echec "$($_.Exception.Message)`nL'API n'a pas été relancée. Pour revenir à l'état d'avant :`n  wisal restore -Fichier $(Split-Path $sauvegarde -Leaf)" }
    throw
  }
  Ok 'schéma à jour'
}

function Configurer-Droits {
  # Premier lancement : crée le magasin de droits ; ensuite : met le modèle à jour dans le même magasin, s'il a changé
  $e = Lire-Env $EnvBack
  $modele = Empreinte (Join-Path $DepotBack 'authz\model.json')
  $attendu = "$($e['OPENFGA_STORE_ID']) $($e['OPENFGA_MODEL_ID']) $modele"
  if ($e['OPENFGA_STORE_ID'] -and (Test-Path -LiteralPath $TemoinDroits) -and [IO.File]::ReadAllText($TemoinDroits).Trim() -eq $attendu) { Ok 'droits OpenFGA à jour'; return }
  $arguments = @('authz:bootstrap')
  if ($e['OPENFGA_STORE_ID']) { $arguments += @('--', '--store', $e['OPENFGA_STORE_ID']) }
  Push-Location -LiteralPath $DepotBack
  try { $sortie = (Muet 'Initialisation des droits OpenFGA' { & npm.cmd run -s $arguments 2>&1 }) -join "`n" } finally { Pop-Location }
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
  foreach ($s in @('seed:legal', 'seed:media', 'seed:demo')) { Info "npm run $s"; Npm-Back $s @($s) }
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
  # Une sauvegarde contient des données personnelles et des clés : lisible par vous seul
  $sid = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
  Muet 'Protection du dossier de sauvegarde' { & icacls.exe "$d" /inheritance:r /grant:r "*${sid}:(OI)(CI)F" /Q 2>&1 } | Out-Null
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

# Écrit une sauvegarde complète et rend son dossier. Les services arrêtés le temps de la copie sont toujours relancés
# par l'appelant (Retablir-Services).
function Sauvegarder([string]$motif, [switch]$Automatique, [string]$Proteger = '') {
  Titre "Sauvegarde ($motif)"
  Verifier-Base-Locale
  if (@(Migrations-De-La-Base $BaseDev).Count -eq 0) { Echec 'la base est vide : rien à sauvegarder.' }
  if (-not (Base-Existe $BaseFga)) { Echec 'la base des droits (openfga) est absente : sauvegarde impossible.' }
  Arreter-Services @('worker', 'api')     # la base, les droits et les fichiers doivent dater du même instant

  $octets = [long](Valeur 'postgres' "SELECT pg_database_size('$BaseDev') + pg_database_size('$BaseFga')")
  foreach ($f in Lister-Fichiers $Stockage) { $octets += (Get-Item -LiteralPath (Join-Path $Stockage $f)).Length }
  $libre = (New-Object IO.DriveInfo ([IO.Path]::GetPathRoot($Racine))).AvailableFreeSpace
  if ($libre -lt $octets + 500MB) { Echec "espace disque insuffisant pour la sauvegarde ($([math]::Round($libre / 1GB, 1)) Go libres)." }

  $final = Join-Path $Sauvegardes ("{0}-{1}" -f (Get-Date -Format 'yyyy-MM-dd_HH-mm-ss'), $motif)
  $d = "$final.partiel"
  Nouveau-Dossier $d
  Limiter-A-Moi $d
  foreach ($b in @($BaseDev, $BaseFga)) {
    Muet "Sauvegarde de la base $b" { & pg_dump.exe -w -h 127.0.0.1 -p $PortPg -U postgres -Fc -f "$d\$b.dump" $b 2>&1 } | Out-Null
  }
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
    nombres = $nombres; pieces = $pieces
  }
  Ecrire-Texte "$d\manifeste.json" @(($manifeste | ConvertTo-Json -Depth 6))
  Controler-Sauvegarde $d -EnCours | Out-Null
  [IO.Directory]::Move($d, $final)          # le nom définitif n'apparaît qu'une fois la copie contrôlée
  Ok "sauvegarde : $final"
  Info (Phrase-Comptes $nombres)
  Info 'Elle contient des données personnelles et des clés : ne la partagez pas et ne l''envoyez pas par e-mail.'
  Purger-Sauvegardes $Proteger $final
  return $final
}

function Sauvegardes-Presentes {
  if (-not (Test-Path -LiteralPath $Sauvegardes)) { return @() }
  return @(Get-ChildItem -LiteralPath $Sauvegardes -Directory | Where-Object { $_.Name -notlike '*.partiel' -and (Test-Path -LiteralPath (Join-Path $_.FullName 'manifeste.json')) } | Sort-Object Name -Descending)
}

function Purger-Sauvegardes([string]$proteger, [string]$nouvelle) {
  # Les 10 dernières automatiques sont gardées ; une sauvegarde demandée par la personne n'est jamais supprimée
  $auto = @(Sauvegardes-Presentes | Where-Object { try { (Lire-Json (Join-Path $_.FullName 'manifeste.json')).automatique } catch { $false } })
  foreach ($vieille in @($auto | Select-Object -Skip 10)) {
    if ($vieille.FullName -eq $proteger -or $vieille.FullName -eq $nouvelle) { continue }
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
  foreach ($b in @($BaseDev, $BaseFga)) { Muet "Lecture de la sauvegarde $b.dump" { & pg_restore.exe --list "$d\$b.dump" 2>&1 } | Out-Null }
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
  foreach ($b in @($BaseDev, $BaseFga)) { Supprimer-Base "${b}_avant" }
  Supprimer-Dossier $DossierAvant
  Nouveau-Dossier $DossierAvant
  Nouveau-Dossier $Stockage
  Limiter-A-Moi $DossierAvant
  foreach ($n in $FichiersSuivis.Keys) { if (Test-Path -LiteralPath $FichiersSuivis[$n]) { Copy-Item -LiteralPath $FichiersSuivis[$n] -Destination (Join-Path $DossierAvant $n) } }

  Ecrire-Texte "$FichierBascule.tmp" @((@{ motif = $motif; date = (Get-Date -Format o) } | ConvertTo-Json))
  Move-Item -LiteralPath "$FichierBascule.tmp" -Destination $FichierBascule -Force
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
    Echec 'l''opération a échoué : l''état d''avant a été remis, aucune donnée n''est perdue.'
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

function Controler-Contenu([string]$dossierReference) {
  Attendre-Pret
  # Un droit : le magasin désigné par le .env accepte un droit présent dans la base restaurée
  $e = Lire-Env $EnvBack
  $ligne = "$(@(Psql $BaseFga "SELECT object_type || '|' || object_id || '|' || relation || '|' || _user FROM tuple WHERE store = '$($e['OPENFGA_STORE_ID'])' LIMIT 1")[0])"
  if ($ligne) {
    $t = $ligne -split '\|'
    $corps = @{ authorization_model_id = $e['OPENFGA_MODEL_ID']; tuple_key = @{ user = $t[3]; relation = $t[2]; object = "$($t[0]):$($t[1])" } } | ConvertTo-Json
    $r = Invoke-RestMethod -Method Post -Uri "http://127.0.0.1:$PortFga/stores/$($e['OPENFGA_STORE_ID'])/check" -ContentType 'application/json' -Body $corps -TimeoutSec 30
    if (-not $r.allowed) { Echec 'OpenFGA refuse un droit pourtant présent dans la sauvegarde.' }
    Ok 'droits OpenFGA vérifiés'
  }
  # Un fichier : servi par l'API, identique à la sauvegarde
  $public = @(Lister-Fichiers (Join-Path $dossierReference 'storage\public')) | Select-Object -First 1
  if ($public) {
    $tmp = Join-Path $DossierPrepa 'fichier-controle'
    Nouveau-Dossier $DossierPrepa
    Invoke-WebRequest -Uri "http://127.0.0.1:$PortApi/media/$($public -replace '\\', '/')" -OutFile $tmp -UseBasicParsing -TimeoutSec 30
    if ((Empreinte $tmp) -ne (Empreinte (Join-Path $dossierReference "storage\public\$public"))) { Echec "le fichier $public n'est pas servi à l'identique." }
    Ok 'fichiers vérifiés'
  }
}

function Restaurer([string]$f) {
  $d = Trouver-Sauvegarde $f
  Titre 'Contrôle de la sauvegarde'
  $m = Controler-Sauvegarde $d
  Ok 'empreintes conformes'
  $connues = @(Migrations-Du-Code | ForEach-Object { [long]$_.when })
  if (@($m.migrations | Where-Object { $connues -notcontains [long]$_ }).Count) { Echec 'cette sauvegarde vient d''une version plus récente du code. Lancez d''abord « wisal mettre-a-jour ».' }

  Verifier-Configuration
  Refuser-Ports-Pris
  $avant = Services-Actifs
  try {
    Demarrer-Service 'postgres'
    Verifier-Base-Locale
    Info "Sauvegarde du $($m.date) ($($m.motif))"
    Info "  contient      : $(Phrase-Comptes $m.nombres)"
    $n = Compter $BaseDev $BaseFga; $n['fichiers'] = @(Lister-Fichiers $Stockage).Count
    Info "  sera remplacé : $(Phrase-Comptes $n)"
    Confirmer 'RESTAURER' 'Les données actuelles seront remplacées (elles sont sauvegardées avant).'
    Sauvegarder 'avant-restauration' -Automatique -Proteger $d | Out-Null

    Titre 'Préparation de la restauration'
    Supprimer-Dossier $DossierPrepa
    foreach ($b in @($BaseDev, $BaseFga)) {
      Supprimer-Base "${b}_restauration"
      Creer-Base "${b}_restauration"
      Muet "Restauration de la base $b" { & pg_restore.exe -w -h 127.0.0.1 -p $PortPg -U postgres -d "${b}_restauration" --no-owner --exit-on-error "$d\$b.dump" 2>&1 } | Out-Null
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
    $sauvegarde = Sauvegarder 'avant-reinitialisation' -Automatique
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
      Npm-Back 'La suppression des exemples' @('seed:demo', '--', '--supprimer')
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
  $texte = (Natif { & $exe $option 2>&1 } | ForEach-Object { "$_" }) -join ' '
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
  try { Chemin-Postgres $Racine | Out-Null } catch { Mauvais $_.Exception.Message; $erreurs++ }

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
  if (Test-Path -LiteralPath $EnvBack) {
    $e = Lire-Env $EnvBack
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
  $derniere = @(Sauvegardes-Presentes) | Select-Object -First 1
  if ($derniere) { Ok "dernière sauvegarde : $($derniere.Name)" } else { Attention 'aucune sauvegarde : wisal backup'; $alertes++ }
  if (Test-Path -LiteralPath $Sauvegardes) { foreach ($p in Get-ChildItem -LiteralPath $Sauvegardes -Directory -Filter '*.partiel') { Attention "sauvegarde inachevée, à supprimer : $($p.FullName)"; $alertes++ } }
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
        Natif { & node.exe $arguments }
        if ($LASTEXITCODE -ne 0) { $script:CodeSortie = 1 }
      }
    } finally { Pop-Location }
  } finally { Nettoyer-Environnement; Retablir-Services $avant }
  if ($script:CodeSortie) { Mauvais 'des tests ont échoué' } else { Write-Host 'WISAL_TEST_BACKEND_OK' -ForegroundColor Green }
}

function Creer-Admin {
  $email = Read-Host 'E-mail du compte super admin'
  $prenom = Read-Host 'Prénom'
  $nomFamille = Read-Host 'Nom'
  $tel = Read-Host 'Téléphone marocain (ex. 0612345678)'
  # Le mot de passe est demandé par le script lui-même, dans cette fenêtre (jamais en argument)
  Npm-Back 'Création du compte' @('admin:create', '--', '--email', $email, '--first', $prenom, '--last', $nomFamille, '--phone', $tel)
  Attendre-Outbox
  Ok "compte créé : connectez-vous sur http://localhost:$PortAdmin"
}

function Demarrer-Tout {
  Preparer-Socle
  Migrer
  Configurer-Droits
  Titre 'API, worker, site et admin'
  Demarrer-Services @('api', 'worker', 'site', 'admin')
}

# ------------------------------------------------------------------------------------------------ Actions
$CodeSortie = 0
$Verrou = $null
$AncienCodage = $null
try { $AncienCodage = [Console]::OutputEncoding; [Console]::OutputEncoding = New-Object Text.UTF8Encoding($false) } catch { }

try {
  Nettoyer-Environnement
  Ajouter-Chemins
  if ($Oui -and $EstRacineParDefaut) { Echec '-Oui est refusé sur l''installation par défaut.' }

  switch ($Commande) {
    'installer' {
      if (-not [Environment]::Is64BitOperatingSystem) { Echec 'Windows 64 bits requis' }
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
      Cloner-Depots
      Installer-Dependances
      Write-Host ''
      Write-Host 'Code à jour. Lancez « wisal start » : si le schéma change, une sauvegarde est faite avant.' -ForegroundColor Cyan
    }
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
