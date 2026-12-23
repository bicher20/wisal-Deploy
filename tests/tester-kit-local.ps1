<#
  Tests du kit local Windows (local\wisal-local.ps1), sans Pester, sans droits administrateur.

    powershell -ExecutionPolicy Bypass -File tests\tester-kit-local.ps1 -Rapide
        syntaxe 5.1, codages, archives (adresses et empreintes), garde-fous sans base : 1 à 2 min, avec internet

    powershell -ExecutionPolicy Bypass -File tests\tester-kit-local.ps1 -Racine <dossier neuf> [-OutilsDe <dossier outils>]
                                                                        [-ModulesDe <dossier>] [-ArchivesDe <dossier>] [-Etapes a,b] [-Garder]
        installation, démarrage, pannes, sauvegardes, restaurations, remises à neuf : 1 à 2 h sur un poste lent

  -OutilsDe  : reprend des outils déjà installés par jonction, en lecture seule (sauf OpenFGA, installé pour de vrai)
  -ArchivesDe : reprend des archives déjà téléchargées (leur empreinte est contrôlée comme les autres)
  -ModulesDe : dossier qui contient wisal-backend, wisal-front et wisal-admin avec leur node_modules (copié, pas de npm ci)
  Le test refuse l'installation habituelle, travaille sur des ports décalés et n'arrête que ce qu'il a lancé.
  Sortie : KIT_LOCAL_TEST_OK et code 0, ou la liste des échecs et code 1.
#>
param(
  [string]$Racine, [string]$OutilsDe, [string]$ModulesDe, [string]$ArchivesDe,
  [int]$DecalagePorts = 20000, [string[]]$Etapes, [switch]$Rapide, [switch]$Garder
)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
[Console]::OutputEncoding = New-Object Text.UTF8Encoding($false)

$Local = Join-Path (Split-Path $PSScriptRoot -Parent) 'local'
$Script = Join-Path $Local 'wisal-local.ps1'
$Lanceur = Join-Path $Local 'wisal.cmd'
$Echecs = New-Object Collections.ArrayList
$Reussis = 0
$Marque = 'essai-du-kit.txt'

function Verifier([string]$quoi, [bool]$vrai, [string]$detail = '') {
  if ($vrai) { $script:Reussis++; Write-Host "  ok     $quoi" -ForegroundColor Green }
  else { [void]$Echecs.Add($quoi); Write-Host "  ECHEC  $quoi" -ForegroundColor Red; if ($detail) { ($detail -split "`n") | Select-Object -Last 25 | ForEach-Object { Write-Host "         | $_" } } }
}
function Etape([string]$nom, [scriptblock]$corps) {
  if (($Etapes -and $Etapes -notcontains $nom) -or $script:Abandon) { return }
  Write-Host ''; Write-Host "== $nom  ($(Get-Date -Format HH:mm:ss))" -ForegroundColor Cyan
  try { & $corps } catch {
    Verifier "$nom : étape menée à son terme" $false "$($_.Exception.Message)`n$($_.ScriptStackTrace)"
    # Sans installation, la suite n'afficherait que des échecs sans cause propre
    if (@('preparation', 'installation') -contains $nom) { $script:Abandon = $true; Write-Host '  Étapes suivantes abandonnées.' -ForegroundColor Yellow }
  }
}

# Un nom d'étape mal écrit ne doit pas donner un résultat vert sans rien tester
if ($Etapes) { $Etapes = @(($Etapes -join ',') -split '[,\s]+' | Where-Object { $_ }) }
$connues = @([regex]::Matches([IO.File]::ReadAllText($PSCommandPath), "(?m)^Etape '([^']+)'") | ForEach-Object { $_.Groups[1].Value })
$inconnues = @($Etapes | Where-Object { $_ -and $connues -notcontains $_ })
if ($inconnues.Count) { Write-Host "Étape inconnue : $($inconnues -join ', '). Étapes : $($connues -join ', ')"; exit 2 }

# ---------------------------------------------------------------- isolement
if ($Rapide -or -not $Racine) {
  if (-not $Rapide) { Write-Host 'Indiquez -Racine <dossier neuf>, ou -Rapide.'; exit 2 }
  $Racine = Join-Path ([IO.Path]::GetTempPath()) "Wisal essai é $PID"
}
$Racine = [IO.Path]::GetFullPath($Racine).TrimEnd('\')
$habituelle = [IO.Path]::GetFullPath((Join-Path $env:USERPROFILE 'wisal-local'))
if ("$Racine\".StartsWith("$habituelle\", [StringComparison]::OrdinalIgnoreCase) -or "$habituelle\".StartsWith("$Racine\", [StringComparison]::OrdinalIgnoreCase)) {
  Write-Host "Refusé : $Racine est (ou contient) l'installation habituelle. Le test ne travaille que sur un dossier à part." -ForegroundColor Red; exit 2
}
if ($DecalagePorts -lt 1000) { Write-Host 'Refusé : -DecalagePorts doit valoir au moins 1000.' -ForegroundColor Red; exit 2 }
if ((Test-Path -LiteralPath $Racine) -and -not (Test-Path -LiteralPath (Join-Path $Racine $Marque))) { Write-Host "Refusé : $Racine existe déjà et ne vient pas de ce test." -ForegroundColor Red; exit 2 }
[void][IO.Directory]::CreateDirectory($Racine)
[IO.File]::WriteAllText((Join-Path $Racine $Marque), "Dossier du test tester-kit-local.ps1`r`n")

$PortPg = 5433 + $DecalagePorts; $PortApi = 4000 + $DecalagePorts; $PortFga = 8081 + $DecalagePorts
$PortsKit = @(5433, 6380, 8081, 8082, 4000, 3000, 3200 | ForEach-Object { $_ + $DecalagePorts })
$Outils = Join-Path $Racine 'outils'; $Back = Join-Path $Racine 'depots\wisal-backend'; $EnvBack = Join-Path $Back '.env'
$Sauvegardes = Join-Path $Racine 'sauvegardes'; $Essai = Join-Path $Racine 'essai'
[void][IO.Directory]::CreateDirectory($Essai)

# ---------------------------------------------------------------- aides
function Wisal {
  # Lance « wisal.cmd » comme le ferait une personne ; la sortie est capturée, le code gardé dans $script:Code
  $avant = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
  $t0 = Get-Date
  try { $r = @(& $Lanceur @args -Racine $Racine -DecalagePorts $DecalagePorts 2>&1 | ForEach-Object { "$_" }) -join "`n"; $script:Code = $LASTEXITCODE } finally { $ErrorActionPreference = $avant }
  Write-Host "         wisal $args -> code $script:Code en $([int]((Get-Date) - $t0).TotalSeconds) s" -ForegroundColor DarkGray
  [IO.File]::AppendAllText((Join-Path $Essai 'sorties.log'), "`n##### wisal $args (code $script:Code)`n$r`n")
  $script:Sortie = $r
}
function Dans-Le-Kit([string]$code) {
  # Exécute du code avec les fonctions du kit, sans lancer d'action, dans un PowerShell à part
  $source = [IO.File]::ReadAllText($Script)
  $coupe = $source.IndexOf('# ------------------------------------------------------------------------------------------------ Actions')
  if ($coupe -lt 0) { throw 'repère « Actions » introuvable dans wisal-local.ps1' }
  $f = Join-Path $Essai 'dans-le-kit.ps1'
  $suite = "`n[Console]::OutputEncoding = New-Object Text.UTF8Encoding(`$false)`n`$CodeSortie = 0; `$Verrou = `$null`ntry { Nettoyer-Environnement; Ajouter-Chemins`n$code`n} catch { Write-Host `"ERREUR : `$(`$_.Exception.Message)`"; exit 1 }`nexit `$CodeSortie`n"
  [IO.File]::WriteAllText($f, $source.Substring(0, $coupe) + $suite, (New-Object Text.UTF8Encoding($true)))
  $avant = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
  try { $r = @(& powershell.exe -NoProfile -ExecutionPolicy Bypass -File $f -Racine $Racine -DecalagePorts $DecalagePorts 2>&1 | ForEach-Object { "$_" }) -join "`n"; $script:Code = $LASTEXITCODE } finally { $ErrorActionPreference = $avant }
  [IO.File]::AppendAllText((Join-Path $Essai 'sorties.log'), "`n##### fonctions du kit (code $script:Code)`n$code`n---`n$r`n")
  $script:Sortie = $r
}
function Sql([string]$base, [string]$sql) {
  $r = @(& (Join-Path $Outils 'pgsql\bin\psql.exe') -X -w -h 127.0.0.1 -p $PortPg -U postgres -d $base -tAc $sql)
  if ($LASTEXITCODE -ne 0) { throw "psql : $sql" }
  return ($r -join "`n").Trim()
}
function Numero([int]$port) {
  foreach ($l in & "$env:SystemRoot\System32\netstat.exe" -ano) { if ($l -match "^\s*TCP\s+\S+:$port\s+(0\.0\.0\.0|\[::\]):0\s+.*?(\d+)\s*$") { return [int]$Matches[2] } }
  return 0
}
function Processus-Worker {
  return @(Get-CimInstance Win32_Process -Filter "Name = 'node.exe'" | Where-Object { "$($_.CommandLine)".Contains("$Back\src\worker.ts") })
}
function Rien-Ne-Tourne { return @($PortsKit | Where-Object { Numero $_ }).Count -eq 0 -and @(Processus-Worker).Count -eq 0 }
function Tuer([int]$n) { if ($n) { Stop-Process -Id $n -Force -ErrorAction SilentlyContinue } }
function Lire([string]$f) { return [IO.File]::ReadAllText($f) }
function Ecrire([string]$f, [string]$t) { [IO.File]::WriteAllText($f, $t, (New-Object Text.UTF8Encoding($false))) }
function Derniere-Sauvegarde([string]$motif) { return @(Get-ChildItem -LiteralPath $Sauvegardes -Directory | Where-Object { $_.Name -like "*-$motif" } | Sort-Object Name)[-1].Name }
function Retirer-Dossier([string]$d) {
  # Une jonction est retirée elle-même : jamais son contenu
  if (-not (Test-Path -LiteralPath $d)) { return }
  if ((Get-Item -LiteralPath $d -Force).Attributes -band [IO.FileAttributes]::ReparsePoint) { [IO.Directory]::Delete($d, $false); return }
  & cmd.exe /d /c rd /s /q "$d"
}
function Node-Back([string]$code) {
  # Petit script TypeScript lancé avec le code et le .env de l'API
  $f = Join-Path $Back 'essai-kit.mts'
  Ecrire $f $code
  Push-Location -LiteralPath $Back
  $avant = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
  try { $r = @(& (Join-Path $Outils 'node\node.exe') --import tsx essai-kit.mts 2>&1 | ForEach-Object { "$_" }) -join "`n"; $script:Code = $LASTEXITCODE } finally { $ErrorActionPreference = $avant; Pop-Location; Remove-Item -LiteralPath $f -Force }
  return $r
}
function Etat-Fichiers {
  $d = Join-Path $Back 'storage'
  return (@([IO.Directory]::GetFiles($d, '*', 'AllDirectories') | Sort-Object | ForEach-Object { "$($_.Substring($d.Length)) $((Get-FileHash -LiteralPath $_).Hash)" }) -join "`n")
}
# TOTP : la clé écrite dans comptes-demo.txt doit être celle que l'API relit en base avec TOKEN_PEPPER
$CodeTotp = @'
import { readFileSync } from 'node:fs';
import { db, pool } from './src/db/client.js';
import { users } from './src/db/schema.js';
import { eq } from 'drizzle-orm';
import { decryptSecret } from './src/shared/utils/totp.js';
const t = readFileSync('comptes-demo.txt', 'utf8');
const mail = /email : (\S+)/.exec(t)![1]!, cle = /clé TOTP : (\S+)/.exec(t)![1]!;
const [u] = await db.select().from(users).where(eq(users.email, mail));
let r = 'TOTP_KO'; try { if (decryptSecret(u!.totpSecretEnc!) === cle) r = 'TOTP_OK'; } catch { r = 'TOTP_ILLISIBLE'; }
console.log(r); await pool.end();
'@
# Un vrai compte et une vraie annonce (aucun marquage « exemple »), avec son droit et un fichier
$CodeVraiCompte = @'
import { db, pool } from './src/db/client.js';
import { users } from './src/db/schema.js';
import { createImmoSchema } from './src/modules/immo/immo.schema.js';
import { createListing } from './src/modules/listings/listings.service.js';
import { storage } from './src/shared/storage/storage.js';
import { randomUUID } from 'node:crypto';
import { enqueueTuples, orgRef, userRef } from './src/modules/authz/authz.service.js';
const [u] = await db.insert(users).values({ email: 'NOM@essai.test', passwordHash: 'x', firstName: 'Vrai', lastName: 'Compte', phone: '+212612345678', accountType: 'owner', status: 'active', emailVerifiedAt: new Date(), referralCode: 'CODE0000' }).returning();
const input = createImmoSchema.parse({ transaction: 'sale', category: 'equipped_cabinet', title: 'Annonce réelle NOM', description: 'Cabinet lumineux de deux salles, proche du centre, disponible tout de suite. Description assez longue pour être acceptée par le contrôle de saisie.', city: 'Rabat', lat: 34.01, lng: -6.83, locationConfirmed: true, price: 900000, priceUnit: 'total', surfaceM2: 80, details: {} });
const l = await createListing(db, 'immo', u!.id, input as never);
await enqueueTuples(db, { writes: [{ user: userRef(u!.id), relation: 'owner', object: orgRef(randomUUID()) }] });
await storage.put('public', 'essai/NOM.webp', Buffer.from('fichier NOM'), 'image/webp');
console.log('ANNONCE ' + l.id); await pool.end(); process.exit(0);
'@

try {
# ================================================================ 1. sans base
Etape 'statique' {
  $erreurs = $null; $jetons = $null
  $arbre = [Management.Automation.Language.Parser]::ParseFile($Script, [ref]$jetons, [ref]$erreurs)
  Verifier "syntaxe acceptée par PowerShell $($PSVersionTable.PSVersion.Major).$($PSVersionTable.PSVersion.Minor)" ($erreurs.Count -eq 0) ($erreurs -join "`n")
  Verifier 'le test tourne bien dans Windows PowerShell 5.1' ($PSVersionTable.PSVersion.Major -eq 5)
  foreach ($f in @($Script, $PSCommandPath)) { $o = [IO.File]::ReadAllBytes($f); Verifier "$(Split-Path $f -Leaf) : UTF-8 avec BOM" ($o[0] -eq 0xEF -and $o[1] -eq 0xBB -and $o[2] -eq 0xBF) }
  foreach ($f in Get-ChildItem -LiteralPath $Local -Filter '*.cmd') {
    $t = [IO.File]::ReadAllText($f.FullName, [Text.Encoding]::GetEncoding(28591))
    Verifier "$($f.Name) : ASCII et fins de ligne Windows" (-not ($t -match '[^\x00-\x7F]') -and -not ($t -match '(?<!\r)\n'))
  }
  # Une fonction appelée mais absente n'est vue par PowerShell qu'à l'exécution
  $definies = @($arbre.FindAll({ $args[0] -is [Management.Automation.Language.FunctionDefinitionAst] }, $true) | ForEach-Object { $_.Name })
  $appelees = @($arbre.FindAll({ $args[0] -is [Management.Automation.Language.CommandAst] }, $true) | ForEach-Object { $_.GetCommandName() } | Where-Object { $_ -and $_ -notmatch '\.(exe|cmd)$|^(git|gh)$' } | Select-Object -Unique)
  $inconnues = @($appelees | Where-Object { $definies -notcontains $_ -and -not (Get-Command $_ -ErrorAction SilentlyContinue) })
  Verifier 'toutes les fonctions appelées existent' ($inconnues.Count -eq 0) ($inconnues -join ', ')
  Wisal help
  $annoncees = @('install', 'start', 'admin', 'status', 'stop', 'doctor', 'logs', 'migrate', 'seed', 'backup', 'restore', 'reset-demo', 'test', 'mettre-a-jour')
  Verifier 'l''aide présente toutes les commandes' ($Code -eq 0 -and @($annoncees | Where-Object { $Sortie -notmatch "wisal $_\s" }).Count -eq 0) $Sortie
}

Etape 'garde-fous' {
  # Le profil est déplacé : la « racine par défaut » de ces deux essais est un dossier vide, pas l'installation de la personne
  $profil = $env:USERPROFILE
  try {
    $env:USERPROFILE = Join-Path $Essai 'profil'; [void][IO.Directory]::CreateDirectory($env:USERPROFILE)
    $ErrorActionPreference = 'Continue'
    $r = (& $Lanceur reset-demo -Oui 2>&1 | ForEach-Object { "$_" }) -join "`n"
    Verifier '-Oui refusé sur l''installation par défaut' ($LASTEXITCODE -eq 1 -and $r -match '-Oui est refus') $r
    $r = (& $Lanceur start 2>&1 | ForEach-Object { "$_" }) -join "`n"
    Verifier 'start avant install : message clair, code 1' ($LASTEXITCODE -eq 1 -and $r -match 'wisal install') $r
    Verifier 'aucun dossier créé par ces refus' (-not (Test-Path -LiteralPath (Join-Path $env:USERPROFILE 'wisal-local')))
  } finally { $env:USERPROFILE = $profil; $ErrorActionPreference = 'Stop' }
}

Etape 'archives' {
  Dans-Le-Kit 'foreach ($o in $Archives.Keys) { $a = $Archives[$o]; try { $r = Invoke-WebRequest -Uri $a.Url -Method Head -UseBasicParsing; $n = $r.StatusCode } catch { $n = $_.Exception.Message }; Write-Host "$o|$n|$($a.Url.EndsWith($a.Fichier))|$($a.Sha256 -cmatch ''^[0-9a-f]{64}$'')" }'
  foreach ($o in @('Node.js', 'Git', 'GitHub CLI', 'PostgreSQL', 'PostGIS', 'Redis', 'OpenFGA')) { Verifier "$o : l'adresse répond, nom et empreinte bien formés" ($Sortie -match "(?m)^$([regex]::Escape($o))\|200\|True\|True") $Sortie }
  # Même OpenFGA qu'en production
  $prod = [regex]::Match((Lire (Join-Path (Split-Path $Local -Parent) 'dokploy\docker-compose.yml')), 'openfga/openfga:v([\d.]+)').Groups[1].Value
  Verifier "OpenFGA $prod, comme la production" ((Lire $Script).Contains("openfga_${prod}_windows_amd64.tar.gz"))

  $telech = Join-Path $Racine 'telechargements'; [void][IO.Directory]::CreateDirectory($telech)
  $nom = "openfga_${prod}_windows_amd64.tar.gz"; $bonne = Join-Path $telech $nom
  if ($ArchivesDe -and (Test-Path -LiteralPath (Join-Path $ArchivesDe $nom))) { Copy-Item -LiteralPath (Join-Path $ArchivesDe $nom) -Destination $bonne }
  Dans-Le-Kit 'Telecharger ''OpenFGA'' | Out-Null'
  Verifier 'archive officielle OpenFGA acceptée' ($Code -eq 0 -and (Test-Path -LiteralPath $bonne)) $Sortie
  Dans-Le-Kit '$Archives[''OpenFGA''].Url = ''http://127.0.0.1:1/rien''; Telecharger ''OpenFGA'' | Out-Null'
  Verifier 'archive correcte déjà présente : acceptée sans réseau' ($Code -eq 0) $Sortie
  Copy-Item -LiteralPath $bonne -Destination "$bonne.garde"
  $flux = [IO.File]::Open($bonne, 'Open', 'ReadWrite'); $flux.Position = 1000000; $octet = $flux.ReadByte(); $flux.Position = 1000000; $flux.WriteByte($octet -bxor 1); $flux.Dispose()
  Dans-Le-Kit '$Outils = Join-Path $Racine ''essai\outils-vides''; Installer-Outil ''OpenFGA'' ''openfga'' ''openfga.exe'''
  Verifier 'archive modifiée d''un octet : refusée' ($Code -eq 1 -and $Sortie -match 'empreinte SHA-256 inattendue') $Sortie
  Verifier 'archive refusée supprimée, rien d''installé' (-not (Test-Path -LiteralPath $bonne) -and -not (Test-Path -LiteralPath (Join-Path $Racine 'essai\outils-vides\openfga')))
  Move-Item -LiteralPath "$bonne.garde" -Destination $bonne
}

if (-not $Rapide) {
# ================================================================ 2. installation
# Avec -ModulesDe, npm ci ne doit jamais partir : sans dépendances reprises, l'étape s'arrête
function Exiger-Modules {
  foreach ($d in 'wisal-backend', 'wisal-front', 'wisal-admin') {
    if ($ModulesDe -and -not (Test-Path -LiteralPath (Join-Path $Racine "depots\$d\node_modules\.wisal-verrou"))) { throw "$d : dépendances non reprises de $ModulesDe" }
  }
}

Etape 'preparation' {
  [void][IO.Directory]::CreateDirectory($Outils)
  if ($OutilsDe) {
    foreach ($o in @('node', 'git', 'pgsql', 'redis')) { if (-not (Test-Path -LiteralPath (Join-Path $Outils $o))) { New-Item -ItemType Junction -Path (Join-Path $Outils $o) -Target (Join-Path $OutilsDe $o) | Out-Null } }
  }
  if ($ArchivesDe -and -not $OutilsDe) { & robocopy.exe $ArchivesDe (Join-Path $Racine 'telechargements') *.zip *.tar.gz /NFL /NDL /NJH /NJS /NP | Out-Null }
  Dans-Le-Kit 'Nouveau-Dossier $Racine; Installer-Outils; Cloner-Depots'
  if (-not $OutilsDe) {
    Dans-Le-Kit 'foreach ($o in $Archives.Keys) { if ($o -ne ''GitHub CLI'') { Write-Host "$o|$((Version-Outil $o) -eq $Archives[$o].Version)" } }'
    Verifier 'outils décompressés : les six versions fixées répondent' (@([regex]::Matches($Sortie, '(?m)\|True')).Count -eq 6) $Sortie
  }
  Verifier 'outils installés et code cloné' ($Code -eq 0 -and (Test-Path -LiteralPath (Join-Path $Outils 'openfga\openfga.exe')) -and (Test-Path -LiteralPath (Join-Path $Back 'package.json'))) $Sortie
  if (-not $OutilsDe) {
    # DLL dont PostGIS a besoin et que son paquet n'apporte pas : absence signalée, puis réparée par l'installation
    $dll = Join-Path $Outils 'pgsql\bin\libnghttp2-14.dll'
    if (Test-Path -LiteralPath $dll) { [IO.File]::Delete($dll) }
    Dans-Le-Kit 'Write-Host "absentes=$(Dll-Postgis-Absentes)"; Installer-Outils; Write-Host "ensuite=$(Dll-Postgis-Absentes)."'
    Verifier 'DLL de PostGIS manquante : vue, puis reprise de Git' ($Code -eq 0 -and $Sortie -match 'absentes=libnghttp2-14.dll' -and $Sortie -match 'ensuite=\.') $Sortie
  }
  $git = Join-Path $Outils 'git\cmd\git.exe'
  $eol = @(& $git -C $Back ls-files --eol | Where-Object { $_ -match 'i/lf\s+w/crlf' })
  Verifier 'clonage : aucun fichier passé en CRLF' ($eol.Count -eq 0)

  # Installation faite par l'ancienne version du kit : pas de réglage, fichiers mis à jour en CRLF, code en retard
  & $git -C $Back config --unset core.autocrlf
  & $git -C $Back -c core.autocrlf=true reset --quiet --hard HEAD~3
  & $git -C $Back rm -r --quiet --cached src; & $git -C $Back -c core.autocrlf=true reset --quiet --hard
  Remove-Item -LiteralPath (Join-Path $Back 'src') -Recurse -Force; & $git -C $Back -c core.autocrlf=true checkout --quiet -- src
  $eol = @(& $git -C $Back ls-files --eol | Where-Object { $_ -match 'i/lf\s+w/crlf' })
  Verifier 'défaut reproduit : des fichiers sont en CRLF' ($eol.Count -gt 50)
  Dans-Le-Kit 'Cloner-Depots'
  $eol = @(& $git -C $Back ls-files --eol | Where-Object { $_ -match 'i/lf\s+w/crlf' })
  Verifier 'mise à jour : plus aucun fichier en CRLF' ($Code -eq 0 -and $eol.Count -eq 0) $Sortie
  Verifier 'mise à jour : dépôt propre et à jour' (-not (& $git -C $Back status --porcelain) -and (& $git -C $Back rev-parse HEAD) -eq (& $git -C $Back rev-parse origin/main))

  if ($ModulesDe) {
    $verif = Join-Path $Racine 'essai\modules.cjs'
    Ecrire $verif @'
const lire = (f) => JSON.parse(require('fs').readFileSync(f, 'utf8')).packages;
const [voulu, present] = process.argv.slice(2).map(lire);
const manque = Object.keys(voulu).filter((k) => k && !voulu[k].optional && present[k]?.version !== voulu[k].version);
console.log(manque.slice(0, 5).join(' '));
process.exit(manque.length ? 1 : 0);
'@
    foreach ($d in @('wisal-backend', 'wisal-front', 'wisal-admin')) {
      $de = Join-Path $ModulesDe "$d\node_modules"; $vers = Join-Path $Racine "depots\$d"
      # Les paquets installés doivent couvrir tout le verrou du code cloné, aux mêmes versions (des paquets en plus ne gênent pas)
      $manque = @(& (Join-Path $Outils 'node\node.exe') $verif (Join-Path $vers 'package-lock.json') (Join-Path $de '.package-lock.json'))
      if ($LASTEXITCODE -ne 0) { throw "$d : dépendances non reprises, elles ne correspondent pas au code cloné ($($manque -join ' '))" }
      & robocopy.exe $de "$vers\node_modules" /E /SL /MT:8 /R:1 /W:1 /NFL /NDL /NJH /NJS /NP | Out-Null
      if ($LASTEXITCODE -ge 8) { throw "copie de $de" }
      Ecrire "$vers\node_modules\.wisal-verrou" (Get-FileHash -LiteralPath (Join-Path $vers 'package-lock.json')).Hash.ToLowerInvariant()
    }
  }
}

Etape 'installation' {
  Exiger-Modules
  Wisal install
  Verifier 'install : code 0' ($Code -eq 0) $Sortie
  if ($Code -ne 0) { throw 'installation en échec' }
  Wisal status
  Verifier 'status : WISAL_LOCAL_OK, code 0' ($Code -eq 0 -and $Sortie -match 'WISAL_LOCAL_OK') $Sortie
  Wisal etat
  Verifier 'etat (nom français) : même résultat' ($Code -eq 0 -and $Sortie -match 'WISAL_LOCAL_OK') $Sortie
  Wisal test
  Verifier 'test : pages et écoute, WISAL_TEST_OK' ($Code -eq 0 -and $Sortie -match 'WISAL_TEST_OK') $Sortie
  $adresses = @(Get-NetTCPConnection -State Listen | Where-Object { $PortsKit -contains $_.LocalPort })
  Verifier 'écoute : 7 ports, sur 127.0.0.1 seulement' (@($adresses | Select-Object -ExpandProperty LocalPort -Unique).Count -eq 7 -and @($adresses | Where-Object { $_.LocalAddress -ne '127.0.0.1' }).Count -eq 0) ($adresses | Out-String)
  Wisal doctor
  Verifier 'doctor : WISAL_DIAGNOSTIC_OK' ($Code -eq 0 -and $Sortie -match 'WISAL_DIAGNOSTIC_OK') $Sortie
  $e = Lire $EnvBack
  $secret = [regex]::Match($e, 'TOKEN_PEPPER=(\w+)').Groups[1].Value
  Verifier 'doctor n''affiche aucun secret' ($secret.Length -ge 64 -and -not $Sortie.Contains($secret))
  Verifier '.env lisible (accents intacts)' ($e.StartsWith('# Généré par'))
}

Etape 'codes' {
  Wisal start
  $s = New-Object Microsoft.PowerShell.Commands.WebRequestSession
  $api = "http://localhost:$PortApi/api/auth"
  $jeton = (Invoke-RestMethod -Uri "$api/csrf" -WebSession $s).csrfToken
  $json = '{"email":"codes@essai.test","password":"Essai-kit-2026-long","firstName":"Essai","lastName":"Codes","phone":"0612345678","accountType":"owner","acceptTerms":true}'
  Invoke-RestMethod -Method Post -Uri "$api/register" -WebSession $s -Headers @{ 'X-CSRF-Token' = $jeton } -ContentType 'application/json' -Body $json | Out-Null
  $lu = ''
  for ($i = 0; $i -lt 20 -and -not $lu; $i++) { Start-Sleep -Seconds 2; Wisal logs -Codes; $lu = [regex]::Match($Sortie, '(\d{6})\s+codes@essai\.test').Groups[1].Value }
  Verifier 'logs -Codes donne le code d''inscription' ($lu -ne '') $Sortie
  $r = Invoke-RestMethod -Method Post -Uri "$api/verify-email" -WebSession $s -Headers @{ 'X-CSRF-Token' = $jeton } -ContentType 'application/json' -Body "{`"email`":`"codes@essai.test`",`"code`":`"$lu`"}"
  Verifier 'ce code valide le compte' ($r.user.email -eq 'codes@essai.test')
  Wisal logs -Nom worker
  Verifier 'logs -Nom worker : un seul journal' ($Code -eq 0 -and $Sortie -match 'worker\.log' -and $Sortie -notmatch 'postgres\.log') $Sortie
  Wisal logs
  Verifier 'logs : tous les journaux' ($Code -eq 0 -and $Sortie -match 'postgres\.log' -and $Sortie -match 'admin\.log') $Sortie
  $f = Join-Path $Essai 'suivre.txt'
  $p = Start-Process powershell.exe -ArgumentList '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$Script`"", 'logs', '-Nom', 'api', '-Suivre', '-Racine', "`"$Racine`"" -RedirectStandardOutput $f -WindowStyle Hidden -PassThru
  Start-Sleep -Seconds 12
  Verifier 'logs -Suivre affiche et reste ouvert' (-not $p.HasExited -and (Get-Item -LiteralPath $f).Length -gt 100)
  Tuer $p.Id
}

# ================================================================ 3. pannes
Etape 'worker' {
  Wisal start
  $api = Numero $PortApi
  Tuer (Processus-Worker)[0].ProcessId
  Start-Sleep -Seconds 2
  Wisal status
  Verifier 'worker tué : status en échec et le nomme' ($Code -eq 1 -and $Sortie -match 'Worker : à l''arrêt') $Sortie
  Wisal doctor
  Verifier 'worker tué : doctor le signale' ($Code -eq 1 -and $Sortie -match 'worker est arrêté') $Sortie
  Wisal start
  Verifier 'start relance le worker' ($Code -eq 0 -and @(Processus-Worker).Count -eq 1) $Sortie
  Verifier 'start n''a pas touché à l''API' ((Numero $PortApi) -eq $api)
}

Etape 'arret-brutal' {
  Wisal start
  foreach ($p in $PortsKit) { Tuer (Numero $p) }
  Processus-Worker | ForEach-Object { Tuer $_.ProcessId }
  Start-Sleep -Seconds 5
  Wisal demarrer
  Verifier 'tout tué, puis demarrer : tout repart' ($Code -eq 0) $Sortie
  Wisal status
  Verifier 'status de nouveau vert' ($Code -eq 0) $Sortie
}

Etape 'arret' {
  Wisal start
  # Liste périmée d'une ancienne version du kit, dont un numéro désigne aujourd'hui une fenêtre de la personne
  $etranger = Start-Process cmd.exe -ArgumentList '/k', 'rem essai' -WindowStyle Hidden -PassThru
  Ecrire (Join-Path $Racine 'processus.txt') "redis=$($etranger.Id)`r`napi=$($etranger.Id)`r`n"
  # Orphelin : le « cmd » du worker disparaît, le programme Node continue
  $w = (Processus-Worker)[0]; Tuer $w.ParentProcessId; Start-Sleep -Seconds 1
  Verifier 'orphelin en place' (@(Processus-Worker).Count -eq 1)
  Wisal stop
  Verifier 'stop : code 0, plus aucun port ni worker' ($Code -eq 0 -and (Rien-Ne-Tourne)) $Sortie
  Verifier 'fenêtre étrangère au kit intacte' (-not $etranger.HasExited)
  Tuer $etranger.Id
  Wisal status
  Verifier 'status après arrêt : code 1' ($Code -eq 1 -and $Sortie -notmatch 'WISAL_LOCAL_OK') $Sortie
  Wisal arreter
  Verifier 'arreter deux fois : sans erreur' ($Code -eq 0) $Sortie
}

Etape 'port-pris' {
  Wisal stop
  $serveur = Join-Path $Essai 'autre-programme.cjs'
  Ecrire $serveur 'require("node:http").createServer((q, r) => r.end("autre")).listen(Number(process.argv[2]), "127.0.0.1");'
  $node = (Get-Command node.exe).Source
  $autre = Start-Process $node -ArgumentList "`"$serveur`"", $PortApi -WindowStyle Hidden -PassThru
  for ($i = 0; $i -lt 30 -and -not (Numero $PortApi); $i++) { Start-Sleep -Milliseconds 500 }
  Wisal start
  Verifier 'port 4000 pris : start refuse et nomme le programme' ($Code -eq 1 -and $Sortie -match "node\.exe, n° $($autre.Id)") $Sortie
  Verifier 'rien n''a été lancé' (@($PortsKit | Where-Object { $_ -ne $PortApi -and (Numero $_) }).Count -eq 0)
  Wisal status
  Verifier 'status : port tenu par un autre programme' ($Code -eq 1 -and $Sortie -match 'autre programme') $Sortie
  Wisal stop
  Verifier 'stop ne ferme pas l''autre programme' (-not $autre.HasExited) $Sortie
  Tuer $autre.Id
  # Un autre serveur PostgreSQL (mêmes fichiers programme) sur le port du kit : ce n'est pas notre base
  $d = Join-Path $Essai 'autre base'
  $pgBin = (New-Object -ComObject Scripting.FileSystemObject).GetFolder((Join-Path $Outils 'pgsql\bin')).ShortPath    # initdb n'accepte pas les accents
  & "$pgBin\initdb.exe" -D $d -U postgres -A trust -E UTF8 --locale=C | Out-Null
  $pg = Start-Process (Join-Path $Outils 'pgsql\bin\pg_ctl.exe') -ArgumentList '-D', "`"$d`"", '-l', "`"$Essai\autre-base.log`"", '-o', "`"-p $PortPg -c listen_addresses=127.0.0.1`"", '-w', 'start' -WindowStyle Hidden -PassThru; $pg.WaitForExit()
  Verifier 'autre serveur PostgreSQL en place' ((Numero $PortPg) -ne 0)
  foreach ($c in @('start', 'migrate', 'seed', 'backup')) { Wisal $c; Verifier "$c refusé sur la base d'un autre" ($Code -eq 1 -and $Sortie -match 'autre programme') $Sortie }
  & (Join-Path $Outils 'pgsql\bin\pg_ctl.exe') -D $d -m fast -w stop | Out-Null
  Retirer-Dossier $d
}

Etape 'verrou' {
  $v = New-Object IO.FileStream((Join-Path $Racine 'kit.verrou'), 'OpenOrCreate', 'ReadWrite', 'None')
  try { Wisal backup } finally { $v.Dispose() }
  Verifier 'deux commandes en même temps : la seconde est refusée' ($Code -eq 1 -and $Sortie -match 'autre commande du kit') $Sortie
}

Etape 'base-distante' {
  Wisal start
  $bon = Lire $EnvBack
  Wisal backup
  $sauve = Derniere-Sauvegarde 'manuelle'
  $variantes = @{
    'hôte distant' = @('DATABASE_URL=.*', "DATABASE_URL=postgresql://postgres@db.exemple.test:$PortPg/wisal_dev")
    'hôte caché en paramètre' = @('DATABASE_URL=.*', "DATABASE_URL=postgresql://postgres@127.0.0.1:$PortPg/wisal_dev?host=db.exemple.test")
    'autre port (tunnel)' = @('DATABASE_URL=.*', 'DATABASE_URL=postgresql://postgres@127.0.0.1:5432/wisal_dev')
    'droits distants' = @('OPENFGA_API_URL=.*', 'OPENFGA_API_URL=http://fga.exemple.test:8080')
    'mode production' = @('NODE_ENV=.*', 'NODE_ENV=production')
  }
  $avant = Sql 'wisal_dev' 'SELECT count(*) FROM users'
  try {
    foreach ($v in $variantes.Keys) {
      Ecrire $EnvBack ($bon -replace "(?m)^$($variantes[$v][0])$", $variantes[$v][1])
      foreach ($c in @(@('migrate'), @('seed'), @('restore', '-Fichier', $sauve, '-Oui'), @('reset-demo', '-Oui'))) {
        Wisal @c
        Verifier "$v : $($c[0]) refusé" ($Code -eq 1 -and $Sortie -match 'ne désigne pas l''installation locale') $Sortie
      }
    }
  } finally { Ecrire $EnvBack $bon }
  # Une variable de la session Windows l'emporterait sur le .env : elle doit être ignorée
  try { $env:DATABASE_URL = 'postgresql://postgres@db.exemple.test:5432/wisal_dev'; Dans-Le-Kit '& node.exe -p "String(process.env.DATABASE_URL)"' } finally { Remove-Item Env:DATABASE_URL }
  Verifier 'DATABASE_URL de la session ignorée' ($Code -eq 0 -and $Sortie.Trim() -eq 'undefined') $Sortie
  Verifier 'base inchangée après ces refus' ((Sql 'wisal_dev' 'SELECT count(*) FROM users') -eq $avant)
}

# ================================================================ 4. sauvegardes
Etape 'sauvegarde' {
  Wisal start
  $api = Numero $PortApi
  Wisal backup
  Verifier 'backup : WISAL_SAUVEGARDE_OK' ($Code -eq 0 -and $Sortie -match 'WISAL_SAUVEGARDE_OK') $Sortie
  Verifier 'API et worker relancés après la copie' ((Numero $PortApi) -ne 0 -and (Numero $PortApi) -ne $api -and @(Processus-Worker).Count -eq 1)
  $nom = Derniere-Sauvegarde 'manuelle'; $d = Join-Path $Sauvegardes $nom
  $acl = @((Get-Acl -LiteralPath (Join-Path $d 'cles.env')).Access | ForEach-Object { "$($_.IdentityReference)" } | Select-Object -Unique)
  Verifier 'clés lisibles par la seule personne' ($acl.Count -eq 1 -and $acl[0] -eq [Security.Principal.WindowsIdentity]::GetCurrent().Name) ($acl -join ', ')
  $fichiers = Etat-Fichiers; $env0 = Lire $EnvBack; $demo0 = Lire (Join-Path $Back 'comptes-demo.txt')
  $comptes = Sql 'wisal_dev' 'SELECT count(*) FROM users'; $droits = Sql 'openfga' 'SELECT count(*) FROM tuple'

  # Après la sauvegarde : un compte, une annonce, un droit, un fichier, un fichier perdu et une clé changée
  $ajoute = "apres$(Get-Random -Maximum 99999)"
  $r = Node-Back ($CodeVraiCompte -replace 'NOM', $ajoute -replace 'CODE0000', ('A' + (Get-Random -Minimum 1000000 -Maximum 9999999)))
  Verifier 'données ajoutées après la sauvegarde' ($r -match '(?m)^ANNONCE [0-9a-f-]{36}') $r
  for ($i = 0; $i -lt 60 -and (Sql 'wisal_dev' "SELECT count(*) FROM outbox WHERE status = 'pending'") -ne '0'; $i++) { Start-Sleep -Seconds 1 }
  Verifier 'droit ajouté après la sauvegarde' ([int](Sql 'openfga' 'SELECT count(*) FROM tuple') -gt [int]$droits)
  $perdu = @([IO.Directory]::GetFiles((Join-Path $Back 'storage\public'), '*.webp', 'AllDirectories'))[0]; Remove-Item -LiteralPath $perdu
  Ecrire $EnvBack ($env0 -replace 'TOKEN_PEPPER=\w+', "TOKEN_PEPPER=$('ab' * 48)")
  Verifier 'clé changée : TOTP illisibles' ((Node-Back $CodeTotp) -match 'TOTP_ILLISIBLE')

  Wisal restore
  Verifier 'restore sans -Fichier : liste, sans rien changer' ($Code -eq 0 -and $Sortie.Contains($nom)) $Sortie
  Wisal restore -Fichier $nom
  Verifier 'restore sans confirmation : annulé' ($Code -eq 1 -and $Sortie -match 'annulé' -and (Sql 'wisal_dev' "SELECT count(*) FROM users WHERE email = '$ajoute@essai.test'") -eq '1') $Sortie
  Wisal restore -Fichier $nom -Oui
  Verifier 'restore : WISAL_RESTAURATION_OK' ($Code -eq 0 -and $Sortie -match 'WISAL_RESTAURATION_OK') $Sortie
  Verifier 'restore contrôle un droit et un fichier' ($Sortie -match 'droits OpenFGA vérifiés' -and $Sortie -match 'fichiers vérifiés') $Sortie
  Verifier 'compte ajouté absent, mêmes comptes qu''avant' ((Sql 'wisal_dev' 'SELECT count(*) FROM users') -eq $comptes -and (Sql 'wisal_dev' "SELECT count(*) FROM users WHERE email = '$ajoute@essai.test'") -eq '0')
  Verifier 'droits revenus au même nombre' ((Sql 'openfga' 'SELECT count(*) FROM tuple') -eq $droits)
  Verifier 'fichiers identiques (ajouté retiré, perdu revenu)' ((Etat-Fichiers) -eq $fichiers)
  Verifier 'clés et comptes d''exemple d''origine' ((Lire $EnvBack) -match [regex]::Match($env0, 'TOKEN_PEPPER=\w+').Value -and (Lire (Join-Path $Back 'comptes-demo.txt')) -eq $demo0)
  Verifier 'TOTP valide de nouveau' ((Node-Back $CodeTotp) -match 'TOTP_OK')
  Verifier 'sauvegarde automatique faite avant la restauration' ([bool](Derniere-Sauvegarde 'avant-restauration'))
  Wisal status
  Verifier 'tout tourne après la restauration' ($Code -eq 0) $Sortie

  # L'état remplacé se retrouve avec la sauvegarde automatique
  Wisal restore -Fichier (Derniere-Sauvegarde 'avant-restauration') -Oui
  Verifier 'sauvegarde automatique restaurable : le compte ajouté revient' ($Code -eq 0 -and (Sql 'wisal_dev' "SELECT count(*) FROM users WHERE email = '$ajoute@essai.test'") -eq '1') $Sortie
  Ecrire $EnvBack $env0        # cette sauvegarde contenait la clé faussée par le test
  Wisal stop
}

Etape 'sauvegarde-abimee' {
  Wisal start
  $nom = Derniere-Sauvegarde 'manuelle'; $d = Join-Path $Sauvegardes $nom
  $avant = Sql 'wisal_dev' 'SELECT count(*) FROM users'
  function Essayer([string]$quoi, [string]$copie, [scriptblock]$abimer) {
    $c = Join-Path $Essai $copie; Retirer-Dossier $c
    & robocopy.exe $d $c /E /NFL /NDL /NJH /NJS /NP | Out-Null
    & $abimer $c
    Wisal restore -Fichier $c -Oui
    Verifier "$quoi : refusée" ($Code -eq 1 -and $Sortie -match 'refusée') $Sortie
    Retirer-Dossier $c
  }
  Essayer 'base tronquée' 'tronquee' { param($c) $f = [IO.File]::Open("$c\wisal_dev.dump", 'Open', 'ReadWrite'); $f.SetLength([long]($f.Length / 2)); $f.Dispose() }
  Essayer 'base des droits absente' 'sans-droits' { param($c) Remove-Item -LiteralPath "$c\openfga.dump" }
  Essayer 'fichier de contenu manquant' 'sans-fichier' { param($c) Remove-Item -LiteralPath @([IO.Directory]::GetFiles("$c\storage", '*', 'AllDirectories'))[0] }
  Essayer 'manifeste coupé' 'manifeste' { param($c) $t = Lire "$c\manifeste.json"; Ecrire "$c\manifeste.json" $t.Substring(0, 200) }
  Essayer 'sauvegarde inachevée' 'copie.partiel' { param($c) }
  Verifier 'base inchangée après ces refus' ((Sql 'wisal_dev' 'SELECT count(*) FROM users') -eq $avant)
}

Etape 'restauration-interrompue' {
  Wisal start
  $nom = Derniere-Sauvegarde 'manuelle'
  $r = Node-Back ($CodeVraiCompte -replace 'NOM', "coupure$(Get-Random -Maximum 99999)" -replace 'CODE0000', ('C' + (Get-Random -Minimum 1000000 -Maximum 9999999)))
  Verifier 'compte ajouté avant la coupure' ($r -match '(?m)^ANNONCE [0-9a-f-]{36}') $r
  $comptes = Sql 'wisal_dev' 'SELECT count(*) FROM users'; $fichiers = Etat-Fichiers; $env0 = Lire $EnvBack
  # Coupure à trois moments de l'échange : dès qu'il commence, puis après 1 s et 8 s
  foreach ($delai in @(0, 1000, 8000)) {
    $p = Start-Process powershell.exe -ArgumentList '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$Script`"", 'restore', '-Fichier', $nom, '-Oui', '-Racine', "`"$Racine`"" -WindowStyle Hidden -PassThru
    $bascule = Join-Path $Racine 'bascule.json'
    while (-not $p.HasExited -and -not (Test-Path -LiteralPath $bascule)) { Start-Sleep -Milliseconds 20 }
    Start-Sleep -Milliseconds $delai
    Verifier "coupure à $delai ms : la restauration était en cours" (-not $p.HasExited -and (Test-Path -LiteralPath $bascule))
    Tuer $p.Id
    Start-Sleep -Seconds 2
    if ($delai -eq 0) { Wisal status; Verifier 'status signale la restauration interrompue' ($Code -eq 1 -and $Sortie -match 'interrompue') $Sortie }
    Wisal start
    Verifier "coupure à $delai ms : start remet l'état d'avant" ($Code -eq 0 -and $Sortie -match 'ceux d''avant' -and -not (Test-Path -LiteralPath $bascule)) $Sortie
    Verifier "coupure à $delai ms : comptes, fichiers et clés intacts" ((Sql 'wisal_dev' 'SELECT count(*) FROM users') -eq $comptes -and (Etat-Fichiers) -eq $fichiers -and [regex]::Match((Lire $EnvBack), 'TOKEN_PEPPER=\w+').Value -eq [regex]::Match($env0, 'TOKEN_PEPPER=\w+').Value)
  }
  # Échec du contrôle final : retour automatique, sans aide de la personne
  Dans-Le-Kit "`$Oui = `$true; Prendre-Verrou; function Controler-Contenu { throw 'panne simulée' }; try { Restaurer '$nom' } finally { `$Verrou.Dispose() }"
  Verifier 'contrôle final en échec : état d''avant remis automatiquement' ($Code -eq 1 -and $Sortie -match 'panne simulée' -and $Sortie -match 'aucune donnée n''est perdue' -and (Sql 'wisal_dev' 'SELECT count(*) FROM users') -eq $comptes -and (Etat-Fichiers) -eq $fichiers) $Sortie
  Wisal status
  Verifier 'tout tourne après ce retour' ($Code -eq 0) $Sortie
}

Etape 'migrations' {
  Wisal start
  $git = Join-Path $Outils 'git\cmd\git.exe'
  $journal = Join-Path $Back 'drizzle\meta\_journal.json'
  Wisal migrate
  Verifier 'migrate sans rien à faire : pas de sauvegarde' ($Code -eq 0 -and $Sortie -match 'déjà à jour' -and $Sortie -notmatch 'avant-migration') $Sortie
  function Ajouter-Migration([int]$rang, [string]$sql) {
    $j = Lire $journal | ConvertFrom-Json
    $j.entries += [pscustomobject]@{ idx = $j.entries.Count; version = '7'; when = [long]$j.entries[-1].when + 1000; tag = "9${rang}_essai"; breakpoints = $true }
    Ecrire $journal ($j | ConvertTo-Json -Depth 5)
    Ecrire (Join-Path $Back "drizzle\9${rang}_essai.sql") $sql
  }
  try {
    Ajouter-Migration 1 'CREATE TABLE essai_kit (id int);'
    Wisal doctor
    Verifier 'doctor annonce la migration en attente' ($Sortie -match '1 migration\(s\) en attente') $Sortie
    Wisal migrate
    Verifier 'migrate : sauvegarde automatique, puis schéma à jour' ($Code -eq 0 -and $Sortie -match 'avant-migration' -and (Sql 'wisal_dev' "SELECT count(*) FROM pg_tables WHERE tablename = 'essai_kit'") -eq '1') $Sortie
    $ancienne = Derniere-Sauvegarde 'avant-migration'
    Verifier 'API et worker relancés' ((Numero $PortApi) -ne 0 -and @(Processus-Worker).Count -eq 1)
    Wisal backup
    $recente = Derniere-Sauvegarde 'manuelle'
    Ajouter-Migration 2 'CREATE TABLE essai_kit (id int);'
    Wisal migrate
    Verifier 'migration ratée : code 1 et commande de retour affichée' ($Code -eq 1 -and $Sortie -match 'wisal restore -Fichier \S+avant-migration') $Sortie
    Verifier 'migration ratée : API non relancée' ((Numero $PortApi) -eq 0)
  } finally {
    & $git -C $Back checkout --quiet -- drizzle; Remove-Item -Path (Join-Path $Back 'drizzle\9*_essai.sql') -ErrorAction SilentlyContinue
  }
  Wisal restore -Fichier $recente -Oui
  Verifier 'sauvegarde d''un code plus récent : refusée' ($Code -eq 1 -and $Sortie -match 'version plus récente') $Sortie
  Wisal restore -Fichier $ancienne -Oui
  Verifier 'retour à l''état d''avant migration' ($Code -eq 0 -and (Sql 'wisal_dev' "SELECT count(*) FROM pg_tables WHERE tablename = 'essai_kit'") -eq '0') $Sortie
  Retirer-Dossier (Join-Path $Sauvegardes $recente)
}

# ================================================================ 5. données d'exemple
Etape 'remise-a-neuf' {
  Wisal start
  $marque = "garde$(Get-Random -Maximum 99999)"
  $r = Node-Back ($CodeVraiCompte -replace 'NOM', $marque -replace 'CODE0000', ('G' + (Get-Random -Minimum 1000000 -Maximum 9999999)))
  Verifier 'vrai compte et vraie annonce créés' ($r -match '(?m)^ANNONCE [0-9a-f-]{36}') $r
  $exemple = Sql 'wisal_dev' 'SELECT id FROM users WHERE is_example ORDER BY created_at LIMIT 1'
  $nombre = Sql 'wisal_dev' 'SELECT count(*) FROM listings WHERE is_example'
  Wisal seed
  Verifier 'seed relancé : WISAL_EXEMPLES_OK, aucun doublon' ($Code -eq 0 -and $Sortie -match 'WISAL_EXEMPLES_OK' -and (Sql 'wisal_dev' 'SELECT count(*) FROM listings WHERE is_example') -eq $nombre) $Sortie
  Wisal reset-demo
  Verifier 'reset-demo sans confirmation : annulé' ($Code -eq 1 -and $Sortie -match 'annulé') $Sortie
  Wisal reset-demo -Oui
  Verifier 'reset-demo : WISAL_REINITIALISATION_OK' ($Code -eq 0 -and $Sortie -match 'WISAL_REINITIALISATION_OK' -and $Sortie -match 'avant-reinitialisation') $Sortie
  Verifier 'exemples recréés' ((Sql 'wisal_dev' "SELECT count(*) FROM users WHERE id = '$exemple'") -eq '0' -and (Sql 'wisal_dev' 'SELECT count(*) FROM listings WHERE is_example') -eq $nombre)
  Verifier 'vrai compte, annonce et fichier gardés' ((Sql 'wisal_dev' "SELECT count(*) FROM listings l JOIN users u ON u.id = l.owner_id WHERE u.email = '$marque@essai.test'") -eq '1' -and (Test-Path -LiteralPath (Join-Path $Back "storage\public\essai\$marque.webp")))
  Verifier 'nouveaux identifiants d''exemple valables' ((Node-Back $CodeTotp) -match 'TOTP_OK')
  $sauve = Derniere-Sauvegarde 'avant-reinitialisation'

  Wisal reset-demo -Complet -Oui
  Verifier 'reset-demo -Complet : réussi' ($Code -eq 0 -and $Sortie -match 'WISAL_REINITIALISATION_OK') $Sortie
  # redaction.demo@wisal.test : auteur des contenus, créé par seed:media sans la marque « exemple »
  Verifier 'tout est effacé, sauf les exemples recréés' ((Sql 'wisal_dev' "SELECT count(*) FROM users WHERE NOT is_example AND email <> 'redaction.demo@wisal.test'") -eq '0' -and (Sql 'wisal_dev' 'SELECT count(*) FROM listings WHERE is_example') -eq $nombre -and -not (Test-Path -LiteralPath (Join-Path $Back "storage\public\essai\$marque.webp")))
  Wisal status
  Verifier 'tout tourne après la remise à zéro' ($Code -eq 0) $Sortie
  Wisal restore -Fichier $sauve -Oui
  Verifier 'remise à zéro réversible : le vrai compte revient' ($Code -eq 0 -and (Sql 'wisal_dev' "SELECT count(*) FROM users WHERE email = '$marque@essai.test'") -eq '1') $Sortie
}

Etape 'conservation' {
  # 12 fausses sauvegardes automatiques anciennes et une manuelle : 10 automatiques restent, la manuelle aussi
  1..12 | ForEach-Object { $d = Join-Path $Sauvegardes ('2020-01-{0:00}_00-00-00-avant-migration' -f $_); [void][IO.Directory]::CreateDirectory($d); Ecrire "$d\manifeste.json" '{"format":1,"automatique":true}' }
  $m = Join-Path $Sauvegardes '2020-01-01_00-00-00-manuelle'; [void][IO.Directory]::CreateDirectory($m); Ecrire "$m\manifeste.json" '{"format":1,"automatique":false}'
  Dans-Le-Kit 'Purger-Sauvegardes (Join-Path $Sauvegardes ''2020-01-01_00-00-00-avant-migration'') '''''
  $auto = @(Get-ChildItem -LiteralPath $Sauvegardes -Directory | Where-Object { $_.Name -notlike '*-manuelle' })
  Verifier '10 automatiques gardées, plus celle à restaurer' ($auto.Count -eq 11 -and $auto.Name -contains '2020-01-01_00-00-00-avant-migration') ($auto.Name -join "`n")
  Verifier 'sauvegarde manuelle jamais supprimée' (Test-Path -LiteralPath $m)
  Get-ChildItem -LiteralPath $Sauvegardes -Directory -Filter '2020-*' | ForEach-Object { Retirer-Dossier $_.FullName }
}

Etape 'tests-api' {
  Wisal test -Backend -Filtre tests/sante.test.ts
  Verifier 'test -Backend (un fichier) : WISAL_TEST_BACKEND_OK' ($Code -eq 0 -and $Sortie -match 'WISAL_TEST_BACKEND_OK') $Sortie
}

Etape 'mise-a-jour' {
  Exiger-Modules
  if ($ModulesDe) {
    # Modules copiés : npm ci ne doit pas partir. On s'arrête si le code publié demande d'autres dépendances.
    $git = Join-Path $Outils 'git\cmd\git.exe'; $autres = @()
    foreach ($d in 'wisal-backend', 'wisal-front', 'wisal-admin') {
      $c = Join-Path $Racine "depots\$d"
      & $git -C $c -c credential.helper= fetch -q origin main
      if ("$(& $git -C $c rev-parse HEAD:package-lock.json)" -ne "$(& $git -C $c rev-parse FETCH_HEAD:package-lock.json)") { $autres += $d }
    }
    if ($autres.Count) { Write-Host "  NON ESSAYÉ : nouvelles dépendances ($($autres -join ', ')), relancer sans -ModulesDe" -ForegroundColor Yellow; return }
  }
  Wisal mettre-a-jour
  Verifier 'mettre-a-jour : code 0, tout arrêté' ($Code -eq 0 -and (Rien-Ne-Tourne)) $Sortie
  Wisal start
  Verifier 'start après la mise à jour' ($Code -eq 0) $Sortie
}
}
} finally {
  # Arrêt par le kit, puis contrôle : seuls les processus de cette racine sont concernés
  if (Test-Path -LiteralPath (Join-Path $Racine 'depots')) { Wisal stop; Verifier 'arrêt final : plus rien ne tourne' (Rien-Ne-Tourne) $Sortie }
  if (-not $Garder) {
    if (Test-Path -LiteralPath $Outils) { Get-ChildItem -LiteralPath $Outils -Directory -Force | Where-Object { $_.LinkType -eq 'Junction' } | ForEach-Object { [IO.Directory]::Delete($_.FullName, $false) } }
    Retirer-Dossier $Racine
  }
}

Write-Host ''
if ($Echecs.Count) { Write-Host "$Reussis contrôles réussis, $($Echecs.Count) en échec :" -ForegroundColor Red; $Echecs | ForEach-Object { Write-Host "  - $_" }; exit 1 }
Write-Host "KIT_LOCAL_TEST_OK ($Reussis contrôles)" -ForegroundColor Green
exit 0
