<#
  Wisal en local sur un PC Windows, SANS droits administrateur.

  Tout est installé dans votre dossier personnel (%USERPROFILE%\wisal-local) à partir des archives officielles
  « portables » : Node.js, Git (MinGit), GitHub CLI, PostgreSQL + PostGIS, Redis, OpenFGA. Rien n'est écrit
  dans Program Files ni dans le registre système, aucun service Windows n'est créé.

  Utilisation (PowerShell, dans le dossier de ce fichier) :
    powershell -ExecutionPolicy Bypass -File .\wisal-local.ps1 installer   # une seule fois (20-40 min)
    powershell -ExecutionPolicy Bypass -File .\wisal-local.ps1 demarrer    # lance la base, l'API, le site, l'admin
    powershell -ExecutionPolicy Bypass -File .\wisal-local.ps1 admin       # crée votre compte super admin
    powershell -ExecutionPolicy Bypass -File .\wisal-local.ps1 etat        # vérifie que tout répond
    powershell -ExecutionPolicy Bypass -File .\wisal-local.ps1 arreter     # arrête tout
    powershell -ExecutionPolicy Bypass -File .\wisal-local.ps1 mettre-a-jour  # récupère les dernières versions

  Adresses : site http://localhost:3000 · admin http://localhost:3200 · API http://localhost:4000
  Codes de connexion par e-mail : en local, aucun e-mail n'est envoyé ; le code apparaît dans journaux\api.log.

  Compatible Windows PowerShell 5.1 (celui livré avec Windows 10/11).
#>
param(
  [Parameter(Position = 0)]
  [ValidateSet('installer', 'demarrer', 'arreter', 'etat', 'admin', 'mettre-a-jour', 'aide')]
  [string]$Action = 'aide'
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'   # Invoke-WebRequest est 10x plus lent avec la barre de progression
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$Racine    = Join-Path $env:USERPROFILE 'wisal-local'
$Outils    = Join-Path $Racine 'outils'
$Depots    = Join-Path $Racine 'depots'
$Donnees   = Join-Path $Racine 'donnees'
$Journaux  = Join-Path $Racine 'journaux'
$Telech    = Join-Path $Racine 'telechargements'
$FichierPid = Join-Path $Racine 'processus.txt'

$Proprietaire = 'bicher20'
$DepotsWisal  = @('wisal-backend', 'wisal-front', 'wisal-admin')
$PortPg = 5433; $PortRedis = 6380; $PortFga = 8081; $PortFgaGrpc = 8082
$PortApi = 4000; $PortSite = 3000; $PortAdmin = 3200
$PgDonnees = Join-Path $Donnees 'postgres'
$BaseDev = 'wisal_dev'

function Titre([string]$t) { Write-Host ''; Write-Host "==> $t" -ForegroundColor Cyan }
function Ok([string]$t) { Write-Host "    OK  $t" -ForegroundColor Green }
function Info([string]$t) { Write-Host "    $t" }
function Echec([string]$t) { Write-Host ''; Write-Host "ERREUR : $t" -ForegroundColor Red; exit 1 }

function Verifier-Code([string]$quoi) {
  if ($LASTEXITCODE -ne 0) { Echec "$quoi a échoué (code $LASTEXITCODE). Voir le message ci-dessus." }
}

# Windows PowerShell 5.1 : avec $ErrorActionPreference='Stop', une commande externe qui écrit sur stderr
# (git, npm, gh…) devient une erreur bloquante dès que stderr est redirigé. On exécute donc ces commandes en
# mode « Continue » et on juge leur succès sur le code de retour ($LASTEXITCODE).
function Natif([scriptblock]$bloc) {
  $avant = $ErrorActionPreference
  $ErrorActionPreference = 'Continue'
  try { & $bloc } finally { $ErrorActionPreference = $avant }
}

function Nouveau-Dossier([string]$d) { if (-not (Test-Path $d)) { New-Item -ItemType Directory -Path $d -Force | Out-Null } }

function Ajouter-Chemins {
  $chemins = @(
    (Join-Path $Outils 'node'),
    (Join-Path $Outils 'git\cmd'),
    (Join-Path $Outils 'gh\bin'),
    (Join-Path $Outils 'pgsql\bin'),
    (Join-Path $Outils 'redis'),
    (Join-Path $Outils 'openfga')
  )
  foreach ($c in $chemins) { if (($env:Path -split ';') -notcontains $c) { $env:Path = "$c;$env:Path" } }
}

function Telecharger([string]$url, [string]$fichier) {
  $dest = Join-Path $Telech $fichier
  if (Test-Path $dest) { Info "déjà téléchargé : $fichier"; return $dest }
  Info "téléchargement : $url"
  $tmp = "$dest.partiel"
  try { Invoke-WebRequest -Uri $url -OutFile $tmp -UseBasicParsing -Headers @{ 'User-Agent' = 'wisal-local' } }
  catch { Echec "téléchargement impossible : $url`n$($_.Exception.Message)" }
  Move-Item -Force $tmp $dest
  return $dest
}

function Decompresser([string]$zip, [string]$dest) {
  # tar.exe (intégré à Windows 10 1803+) : plus rapide et plus fiable que Expand-Archive sur les grosses archives
  Nouveau-Dossier $dest
  $tar = Join-Path $env:SystemRoot 'System32\tar.exe'
  if (Test-Path $tar) {
    Natif { & $tar -xf $zip -C $dest }
    if ($LASTEXITCODE -eq 0) { return }
    Info "tar a échoué (code $LASTEXITCODE), nouvel essai avec .NET"
    Remove-Item -Recurse -Force $dest -ErrorAction SilentlyContinue; Nouveau-Dossier $dest
  }
  try {
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    [IO.Compression.ZipFile]::ExtractToDirectory($zip, $dest)
  } catch {
    Echec "décompression impossible : $zip`n$($_.Exception.Message)`nSi un antivirus bloque le fichier, réessayez ; sinon supprimez $zip pour le retélécharger."
  }
}

function Extraire([string]$zip, [string]$vers) {
  $tmp = Join-Path $Telech ('x-' + [IO.Path]::GetFileNameWithoutExtension($zip))
  if (Test-Path $tmp) { Remove-Item -Recurse -Force $tmp }
  Decompresser $zip $tmp
  # Si l'archive contient un seul dossier racine, on prend son contenu
  $enfants = @(Get-ChildItem $tmp)
  $source = $tmp
  if ($enfants.Count -eq 1 -and $enfants[0].PSIsContainer) { $source = $enfants[0].FullName }
  if (Test-Path $vers) { Remove-Item -Recurse -Force $vers }
  Move-Item -Path $source -Destination $vers
  if (Test-Path $tmp) { Remove-Item -Recurse -Force $tmp }
}

function Derniere-Version-GitHub([string]$depot, [string]$motif) {
  $rel = Invoke-RestMethod -Uri "https://api.github.com/repos/$depot/releases/latest" -UseBasicParsing -Headers @{ 'User-Agent' = 'wisal-local' }
  $asset = $rel.assets | Where-Object { $_.name -match $motif } | Select-Object -First 1
  if (-not $asset) { throw "aucun fichier « $motif » dans la dernière version de $depot ($($rel.tag_name))" }
  return $asset
}

function Port-Libre([int]$port) {
  $occupe = Get-NetTCPConnection -LocalPort $port -State Listen -ErrorAction SilentlyContinue
  return -not $occupe
}

function Attendre-Port([int]$port, [string]$nom, [int]$secondes = 120) {
  $fin = (Get-Date).AddSeconds($secondes)
  while ((Get-Date) -lt $fin) {
    if (-not (Port-Libre $port)) { Ok "$nom écoute sur le port $port"; return }
    Start-Sleep -Seconds 2
  }
  Echec "$nom ne répond pas sur le port $port après $secondes s. Voir $Journaux"
}

function Lancer([string]$nom, [string]$dossier, [string]$commande) {
  $log = Join-Path $Journaux "$nom.log"
  # cmd /c : les redirections et npm.cmd fonctionnent sans droits particuliers ; fenêtre réduite
  $p = Start-Process -FilePath 'cmd.exe' -ArgumentList '/c', "$commande > `"$log`" 2>&1" -WorkingDirectory $dossier -WindowStyle Minimized -PassThru
  Add-Content -Path $FichierPid -Value "$nom=$($p.Id)"
  Info "$nom lancé (journal : $log)"
}

# ------------------------------------------------------------------------------------------------ Installation
function Installer-Outils {
  Titre 'Outils portables (dans votre dossier personnel, sans droits administrateur)'
  Nouveau-Dossier $Outils; Nouveau-Dossier $Telech

  # Node.js 22 LTS
  if (-not (Test-Path (Join-Path $Outils 'node\node.exe'))) {
    $index = Invoke-RestMethod -Uri 'https://nodejs.org/dist/index.json' -UseBasicParsing
    $v = ($index | Where-Object { $_.version -like 'v22.*' } | Select-Object -First 1).version
    $zip = Telecharger "https://nodejs.org/dist/$v/node-$v-win-x64.zip" "node-$v-win-x64.zip"
    Extraire $zip (Join-Path $Outils 'node')
  }
  Ok 'Node.js'

  # Git (MinGit, version portable officielle de Git for Windows)
  if (-not (Test-Path (Join-Path $Outils 'git\cmd\git.exe'))) {
    $a = Derniere-Version-GitHub 'git-for-windows/git' '^MinGit-[\d\.]+-64-bit\.zip$'
    $zip = Telecharger $a.browser_download_url $a.name
    $dest = Join-Path $Outils 'git'
    if (Test-Path $dest) { Remove-Item -Recurse -Force $dest }
    Decompresser $zip $dest    # MinGit n'a pas de dossier racine
  }
  Ok 'Git'

  # GitHub CLI (pour cloner les dépôts privés après connexion par le navigateur)
  if (-not (Test-Path (Join-Path $Outils 'gh\bin\gh.exe'))) {
    $a = Derniere-Version-GitHub 'cli/cli' '_windows_amd64\.zip$'
    $zip = Telecharger $a.browser_download_url $a.name
    $dest = Join-Path $Outils 'gh'
    if (Test-Path $dest) { Remove-Item -Recurse -Force $dest }
    Decompresser $zip $dest
  }
  Ok 'GitHub CLI'

  # PostgreSQL 16 (archive « binaries » d'EDB, la même que l'installeur officiel, sans installation)
  if (-not (Test-Path (Join-Path $Outils 'pgsql\bin\pg_ctl.exe'))) {
    $url = $null
    # Nom officiel : postgresql-16.<mineure>-<build>-windows-x64-binaries.zip (ex. 16.16-4) ; on prend la plus récente
    :recherche for ($m = 40; $m -ge 1; $m--) {
      for ($b = 6; $b -ge 1; $b--) {
        $u = "https://get.enterprisedb.com/postgresql/postgresql-16.$m-$b-windows-x64-binaries.zip"
        try { Invoke-WebRequest -Uri $u -Method Head -UseBasicParsing | Out-Null; $url = $u; break recherche } catch { }
      }
    }
    if (-not $url) { Echec 'archive PostgreSQL 16 introuvable chez EnterpriseDB (https://www.enterprisedb.com/download-postgresql-binaries)' }
    $zip = Telecharger $url ([IO.Path]::GetFileName($url))
    Extraire $zip (Join-Path $Outils 'pgsql')
  }
  Ok 'PostgreSQL 16'

  # PostGIS (archive zip officielle du « PostGIS Windows Bundle », à copier dans le dossier de PostgreSQL)
  if (-not (Test-Path (Join-Path $Outils 'pgsql\share\extension\postgis.control'))) {
    $liste = (Invoke-WebRequest -Uri 'https://download.osgeo.org/postgis/windows/pg16/' -UseBasicParsing).Content
    $noms = @([regex]::Matches($liste, 'postgis-bundle-pg16-(\d+\.\d+\.\d+)[^"<>/]*x64\.zip') | ForEach-Object { $_.Value } | Sort-Object -Unique)
    if ($noms.Count -eq 0) { Echec 'archive PostGIS introuvable sur https://download.osgeo.org/postgis/windows/pg16/' }
    $nom = $noms | Sort-Object { [version]([regex]::Match($_, '\d+\.\d+\.\d+').Value) }, { $_ } | Select-Object -Last 1
    $zip = Telecharger "https://download.osgeo.org/postgis/windows/pg16/$nom" $nom
    $tmp = Join-Path $Telech 'x-postgis'
    if (Test-Path $tmp) { Remove-Item -Recurse -Force $tmp }
    Decompresser $zip $tmp
    $src = $tmp
    $enfants = @(Get-ChildItem $tmp)
    if ($enfants.Count -eq 1 -and $enfants[0].PSIsContainer) { $src = $enfants[0].FullName }
    foreach ($sous in @('bin', 'lib', 'share')) {
      $s = Join-Path $src $sous
      if (Test-Path $s) { Copy-Item -Path (Join-Path $s '*') -Destination (Join-Path $Outils "pgsql\$sous") -Recurse -Force }
    }
    Remove-Item -Recurse -Force $tmp
    if (-not (Test-Path (Join-Path $Outils 'pgsql\share\extension\postgis.control'))) { Echec "PostGIS n'a pas été copié correctement dans $Outils\pgsql" }
  }
  Ok 'PostGIS'

  # Redis (compilation Windows du projet redis-windows ; BullMQ demande Redis 6.2 ou plus)
  if (-not (Test-Path (Join-Path $Outils 'redis\redis-server.exe'))) {
    try { $a = Derniere-Version-GitHub 'redis-windows/redis-windows' 'Windows-x64-msys2\.zip$' }
    catch { $a = Derniere-Version-GitHub 'redis-windows/redis-windows' 'Windows-x64.*\.zip$' }
    $zip = Telecharger $a.browser_download_url $a.name
    Extraire $zip (Join-Path $Outils 'redis')
    if (-not (Test-Path (Join-Path $Outils 'redis\redis-server.exe'))) {
      $exe = Get-ChildItem -Path (Join-Path $Outils 'redis') -Recurse -Filter 'redis-server.exe' | Select-Object -First 1
      if (-not $exe) { Echec 'redis-server.exe introuvable dans l''archive Redis' }
      $tmpR = Join-Path $Outils 'redis-tmp'
      Move-Item $exe.Directory.FullName $tmpR; Remove-Item -Recurse -Force (Join-Path $Outils 'redis'); Move-Item $tmpR (Join-Path $Outils 'redis')
    }
  }
  Ok 'Redis'

  # OpenFGA (contrôle des droits ; en local, stockage en mémoire)
  if (-not (Test-Path (Join-Path $Outils 'openfga\openfga.exe'))) {
    $a = Derniere-Version-GitHub 'openfga/openfga' '_windows_amd64\.zip$'
    $zip = Telecharger $a.browser_download_url $a.name
    $dest = Join-Path $Outils 'openfga'
    if (Test-Path $dest) { Remove-Item -Recurse -Force $dest }
    Decompresser $zip $dest
  }
  Ok 'OpenFGA'
  Ajouter-Chemins
}

function Cloner-Depots {
  Titre 'Code de Wisal (dépôts privés GitHub)'
  Nouveau-Dossier $Depots
  Natif { & gh auth status 2>&1 | Out-Null }
  if ($LASTEXITCODE -ne 0) {
    Info 'Connexion à GitHub : un code va s''afficher, votre navigateur s''ouvre, collez le code et validez.'
    & gh auth login --hostname github.com --git-protocol https --web
    Verifier-Code 'La connexion à GitHub'
  }
  & gh auth setup-git | Out-Null
  foreach ($d in $DepotsWisal) {
    $chemin = Join-Path $Depots $d
    if (Test-Path (Join-Path $chemin '.git')) {
      Info "$d : mise à jour"
      Natif { & git -C $chemin pull --ff-only }; Verifier-Code "git pull ($d)"
    } else {
      Natif { & git -c core.autocrlf=false clone "https://github.com/$Proprietaire/$d.git" $chemin }; Verifier-Code "git clone ($d)"
    }
    Ok $d
  }
}

function Ecrire-Configuration {
  Titre 'Configuration locale (fichiers .env)'
  $back = Join-Path $Depots 'wisal-backend'
  $envBack = Join-Path $back '.env'
  if (-not (Test-Path $envBack)) {
    # Secrets générés par le générateur cryptographique de Windows (48 octets -> 96 caractères hexadécimaux)
    $alea = { $o = New-Object byte[] 48; [Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($o); -join ($o | ForEach-Object { $_.ToString('x2') }) }
    $lignes = @(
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
      'GEOCODER_PROVIDER=none'
    )
    # UTF-8 sans BOM (dotenv lirait le BOM comme une partie du premier nom de variable)
    [IO.File]::WriteAllLines($envBack, $lignes, (New-Object Text.UTF8Encoding($false)))
    Ok 'wisal-backend\.env créé (secrets aléatoires propres à ce PC)'
  } else { Ok 'wisal-backend\.env existe déjà (conservé)' }

  foreach ($d in @('wisal-front', 'wisal-admin')) {
    $f = Join-Path (Join-Path $Depots $d) '.env.local'
    if (-not (Test-Path $f)) {
      $lignes = @(
        "NEXT_PUBLIC_API_URL=http://localhost:$PortApi",
        "NEXT_PUBLIC_SITE_URL=http://localhost:$PortSite",
        "NEXT_PUBLIC_MEDIA_URL=http://localhost:$PortApi/media"
      )
      [IO.File]::WriteAllLines($f, $lignes, (New-Object Text.UTF8Encoding($false)))
      Ok "$d\.env.local créé"
    } else { Ok "$d\.env.local existe déjà (conservé)" }
  }
}

function Installer-Dependances {
  Titre 'Dépendances npm (quelques minutes par dépôt)'
  foreach ($d in $DepotsWisal) {
    Push-Location (Join-Path $Depots $d)
    Natif { & npm.cmd ci --no-audit --no-fund }; Verifier-Code "npm ci ($d)"
    Pop-Location
    Ok $d
  }
}

function Initialiser-Base {
  Titre 'Base de données locale'
  Nouveau-Dossier $Donnees
  if (-not (Test-Path (Join-Path $PgDonnees 'PG_VERSION'))) {
    Natif { & initdb.exe -D $PgDonnees -U postgres -A trust -E UTF8 --locale=C }; Verifier-Code 'initdb'
    Ok 'base PostgreSQL initialisée (accès limité à ce PC)'
  }
}

function Demarrer-Services {
  Titre 'Services (PostgreSQL, Redis, OpenFGA)'
  Nouveau-Dossier $Journaux
  if (Port-Libre $PortPg) {
    # Pas de « | Out-Null » ni de redirection : PostgreSQL hériterait du tuyau et le garderait ouvert tant qu'il tourne,
    # et PowerShell attendrait indéfiniment (blocage constaté le 22/12/2026). Start-Process sans redirection ne
    # transmet aucun descripteur ; on n'attend que pg_ctl (-w : il rend la main quand la base accepte les connexions).
    $pgctl = Start-Process -FilePath (Join-Path $Outils 'pgsql\bin\pg_ctl.exe') -WindowStyle Hidden -PassThru -ArgumentList @(
      '-D', "`"$PgDonnees`"", '-l', "`"$(Join-Path $Journaux 'postgres.log')`"", '-o', "`"-p $PortPg -c listen_addresses=127.0.0.1`"", '-w', 'start')
    $null = $pgctl.Handle   # sans cette lecture, PowerShell 5.1 peut perdre le code de sortie
    $pgctl.WaitForExit()
    if ($pgctl.ExitCode -ne 0) { Echec "Démarrage de PostgreSQL (code $($pgctl.ExitCode)). Voir $(Join-Path $Journaux 'postgres.log')" }
  }
  Ok "PostgreSQL (port $PortPg)"
  if (Port-Libre $PortRedis) {
    Lancer 'redis' (Join-Path $Outils 'redis') "redis-server.exe --port $PortRedis --bind 127.0.0.1 --save `"`" --appendonly no"
    Attendre-Port $PortRedis 'Redis' 30
  } else { Ok "Redis (port $PortRedis)" }
  if (Port-Libre $PortFga) {
    Preparer-BaseFga
    Lancer 'openfga' (Join-Path $Outils 'openfga') "openfga.exe run --http-addr 127.0.0.1:$PortFga --grpc-addr 127.0.0.1:$PortFgaGrpc --playground-enabled=false --metrics-enabled=false --datastore-engine postgres --datastore-uri $UriFga"
    Attendre-Port $PortFga 'OpenFGA' 30
  } else { Ok "OpenFGA (port $PortFga)" }
}

$UriFga = "postgres://postgres@127.0.0.1:$PortPg/openfga?sslmode=disable"

function Creer-Base([string]$nom) {
  $existe = Natif { & psql.exe -h 127.0.0.1 -p $PortPg -U postgres -tAc "SELECT 1 FROM pg_database WHERE datname='$nom'" }
  if ("$existe".Trim() -ne '1') {
    Natif { & psql.exe -h 127.0.0.1 -p $PortPg -U postgres -c "CREATE DATABASE $nom" | Out-Null }; Verifier-Code "Création de la base $nom"
  }
}

function Preparer-BaseFga {
  # Droits OpenFGA conservés dans PostgreSQL (base « openfga ») : ils survivent aux redémarrages
  Creer-Base 'openfga'
  Natif { & (Join-Path $Outils 'openfga\openfga.exe') migrate --datastore-engine postgres --datastore-uri $UriFga 2>&1 | Out-Null }
  Verifier-Code 'Préparation de la base OpenFGA'
}

function Preparer-Base {
  Titre 'Schéma et données d''exemple'
  Creer-Base $BaseDev
  Push-Location (Join-Path $Depots 'wisal-backend')
  Natif { & npm.cmd run -s db:migrate:dev }; Verifier-Code 'Migrations'
  Ok 'schéma à jour'
  Pop-Location
}

function Configurer-Droits {
  # Premier lancement : crée le magasin de droits ; ensuite : met seulement le modèle à jour dans le même magasin
  $back = Join-Path $Depots 'wisal-backend'
  $envBack = Join-Path $back '.env'
  $actuel = (Get-Content $envBack | Where-Object { $_ -match '^OPENFGA_STORE_ID=' } | Select-Object -First 1)
  $argStore = @()
  if ($actuel) { $argStore = @('--', '--store', ($actuel -split '=', 2)[1]) }
  Push-Location $back
  $sortie = Natif { (& npm.cmd run -s authz:bootstrap @argStore 2>&1 | Out-String) }
  Pop-Location
  $sid = [regex]::Match($sortie, 'OPENFGA_STORE_ID=([A-Z0-9]+)').Groups[1].Value
  $mid = [regex]::Match($sortie, 'OPENFGA_MODEL_ID=([A-Z0-9]+)').Groups[1].Value
  if (-not $sid -or -not $mid) { Write-Host $sortie; Echec 'Initialisation des droits OpenFGA' }
  $lignes = @(Get-Content $envBack | Where-Object { $_ -notmatch '^OPENFGA_(STORE|MODEL)_ID=' })
  $lignes += "OPENFGA_STORE_ID=$sid"; $lignes += "OPENFGA_MODEL_ID=$mid"
  [IO.File]::WriteAllLines($envBack, $lignes, (New-Object Text.UTF8Encoding($false)))
  Ok 'droits OpenFGA prêts'
}

function Remplir-Exemples {
  $temoin = Join-Path $Donnees 'exemples-charges.txt'
  if (Test-Path $temoin) { Ok 'données d''exemple déjà chargées'; return }
  Push-Location (Join-Path $Depots 'wisal-backend')
  foreach ($s in @('seed:legal', 'seed:media', 'seed:demo')) {
    Info "npm run $s"
    Natif { & npm.cmd run -s $s }; Verifier-Code $s
  }
  Pop-Location
  Set-Content -Path $temoin -Value (Get-Date -Format o)
  Ok "textes légaux, articles et comptes d'exemple chargés (identifiants : $(Join-Path $Depots 'wisal-backend\comptes-demo.txt'))"
}

function Demarrer-Applis {
  Titre 'API, site et admin'
  $back = Join-Path $Depots 'wisal-backend'
  if (Port-Libre $PortApi) {
    Lancer 'api' $back 'npx.cmd tsx src/server.ts'
    Lancer 'worker' $back 'npx.cmd tsx src/worker.ts'
    Attendre-Port $PortApi 'API' 120
  } else { Ok "API (port $PortApi)" }
  if (Port-Libre $PortSite) {
    Lancer 'site' (Join-Path $Depots 'wisal-front') "npx.cmd next dev -p $PortSite"
    Attendre-Port $PortSite 'Site' 180
  } else { Ok "Site (port $PortSite)" }
  if (Port-Libre $PortAdmin) {
    Lancer 'admin' (Join-Path $Depots 'wisal-admin') "npx.cmd next dev -p $PortAdmin"
    Attendre-Port $PortAdmin 'Admin' 180
  } else { Ok "Admin (port $PortAdmin)" }
}

function Afficher-Adresses {
  Write-Host ''
  Write-Host 'Wisal tourne sur ce PC :' -ForegroundColor Green
  Write-Host "  Site   http://localhost:$PortSite   (la 1re ouverture de chaque page prend quelques secondes en mode développement)"
  Write-Host "  Admin  http://localhost:$PortAdmin"
  Write-Host "  API    http://localhost:$PortApi/health"
  Write-Host "  Codes de connexion reçus « par e-mail » : $Journaux\api.log (rechercher « Email (mode développement »)"
  Write-Host '  Arrêter : powershell -ExecutionPolicy Bypass -File .\wisal-local.ps1 arreter'
}

function Verifier-Etat {
  Titre 'État'
  $tout = $true
  foreach ($c in @(@('PostgreSQL', $PortPg), @('Redis', $PortRedis), @('OpenFGA', $PortFga), @('API', $PortApi), @('Site', $PortSite), @('Admin', $PortAdmin))) {
    if (Port-Libre $c[1]) { Write-Host "    --  $($c[0]) arrêté (port $($c[1]))" -ForegroundColor Yellow; $tout = $false } else { Ok "$($c[0]) (port $($c[1]))" }
  }
  try {
    $r = Invoke-WebRequest -Uri "http://127.0.0.1:$PortApi/health" -UseBasicParsing -TimeoutSec 10
    Ok "API /health : HTTP $($r.StatusCode)"
  } catch { Write-Host '    --  API /health ne répond pas' -ForegroundColor Yellow; $tout = $false }
  if ($tout) { Write-Host ''; Write-Host 'WISAL_LOCAL_OK' -ForegroundColor Green }
}

function Arreter-Tout {
  Titre 'Arrêt'
  if (Test-Path $FichierPid) {
    foreach ($l in Get-Content $FichierPid) {
      $nom, $id = $l -split '=', 2
      # Un numéro de processus d'une session précédente (PC redémarré) peut avoir été réattribué à un autre programme :
      # on n'arrête que le « cmd.exe » lancé par ce script (Lancer), avec ses enfants
      $p = Get-Process -Id ([int]$id) -ErrorAction SilentlyContinue
      if ($p -and $p.ProcessName -eq 'cmd') {
        Natif { & taskkill.exe /PID $id /T /F 2>&1 | Out-Null }
        Info "$nom arrêté"
      } else { Info "$nom : déjà arrêté" }
    }
    Remove-Item $FichierPid -Force
  }
  if (Test-Path (Join-Path $PgDonnees 'PG_VERSION')) {
    Ajouter-Chemins
    Natif { & pg_ctl.exe -D $PgDonnees -m fast stop 2>&1 | Out-Null }
    Info 'PostgreSQL arrêté'
  }
  Ok 'tout est arrêté'
}

# ------------------------------------------------------------------------------------------------ Actions
Nouveau-Dossier $Racine; Nouveau-Dossier $Journaux
Ajouter-Chemins

switch ($Action) {
  'installer' {
    if ([Environment]::Is64BitOperatingSystem -eq $false) { Echec 'Windows 64 bits requis' }
    Installer-Outils
    Cloner-Depots
    Ecrire-Configuration
    Installer-Dependances
    Initialiser-Base
    Demarrer-Services
    Preparer-Base
    Configurer-Droits
    Demarrer-Applis
    Remplir-Exemples
    Afficher-Adresses
    Write-Host ''
    Write-Host 'Étape suivante : créez votre compte super admin avec « .\wisal-local.ps1 admin ».' -ForegroundColor Cyan
  }
  'demarrer' {
    if (-not (Test-Path (Join-Path $Depots 'wisal-backend\.env'))) { Echec 'lancez d''abord « .\wisal-local.ps1 installer »' }
    Demarrer-Services
    Preparer-Base
    Configurer-Droits
    Demarrer-Applis
    Afficher-Adresses
  }
  'admin' {
    Demarrer-Services
    $email = Read-Host 'E-mail du compte super admin'
    $prenom = Read-Host 'Prénom'
    $nom = Read-Host 'Nom'
    $tel = Read-Host 'Téléphone marocain (ex. 0612345678)'
    Push-Location (Join-Path $Depots 'wisal-backend')
    # Le mot de passe est demandé par le script lui-même, dans cette fenêtre (jamais en argument)
    Natif { & npm.cmd run -s admin:create -- --email $email --first $prenom --last $nom --phone $tel }
    Verifier-Code 'Création du compte'
    Pop-Location
    Ok "compte créé : connectez-vous sur http://localhost:$PortAdmin"
  }
  'etat' { Verifier-Etat }
  'arreter' { Arreter-Tout }
  'mettre-a-jour' {
    Arreter-Tout
    Cloner-Depots
    Installer-Dependances
    Write-Host ''
    Write-Host 'Code à jour. Relancez : .\wisal-local.ps1 demarrer' -ForegroundColor Cyan
  }
  default { Get-Help $PSCommandPath -Detailed | Out-Host; Write-Host 'Actions : installer, demarrer, admin, etat, arreter, mettre-a-jour' }
}
