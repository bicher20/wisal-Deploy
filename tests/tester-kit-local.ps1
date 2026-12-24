<#
  Tests du kit local Windows (local\wisal-local.ps1), sans Pester, sans droits administrateur.

    powershell -ExecutionPolicy Bypass -File tests\tester-kit-local.ps1 -Rapide
        syntaxe 5.1, codages, archives (adresses et empreintes), garde-fous sans base : 1 à 2 min, avec internet

    powershell -ExecutionPolicy Bypass -File tests\tester-kit-local.ps1 -Racine <dossier neuf> [-OutilsDe <dossier outils>]
                                                                        [-ModulesDe <dossier>] [-ArchivesDe <dossier>] [-Etapes a,b] [-Garder]
        installation, démarrage, pannes, sauvegardes, restaurations, remises à neuf : 1 à 2 h sur un poste lent

  -OutilsDe  : copie des outils déjà installés (sauf OpenFGA, installé pour de vrai) ; aucune jonction, donc rien n'y est écrit
  -ArchivesDe : reprend des archives déjà téléchargées (leur empreinte est contrôlée comme les autres)
  -ModulesDe : dossier qui contient wisal-backend, wisal-front et wisal-admin avec leur node_modules (lu et copié,
               pas de npm ci) ; avec plusieurs dossiers, le premier dont les paquets conviennent est pris pour chaque dépôt
  Le test refuse l'installation habituelle, travaille sur des ports décalés et n'arrête que ce qu'il a lancé.
  Sortie : KIT_LOCAL_TEST_OK et code 0, ou la liste des échecs et code 1.
#>
param(
  [string]$Racine, [string]$OutilsDe, [string[]]$ModulesDe, [string]$ArchivesDe,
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
$Jouees = New-Object Collections.ArrayList
$Marque = 'essai-du-kit.txt'

function Verifier([string]$quoi, [bool]$vrai, [string]$detail = '') {
  if ($vrai) { $script:Reussis++; Write-Host "  ok     $quoi" -ForegroundColor Green }
  else { [void]$Echecs.Add($quoi); Write-Host "  ECHEC  $quoi" -ForegroundColor Red; if ($detail) { ($detail -split "`n") | Select-Object -Last 25 | ForEach-Object { Write-Host "         | $_" } } }
}
function Etape([string]$nom, [scriptblock]$corps) {
  if (($Etapes -and $Etapes -notcontains $nom) -or $script:Abandon) { return }
  Write-Host ''; Write-Host "== $nom  ($(Get-Date -Format HH:mm:ss))" -ForegroundColor Cyan
  [void]$script:Jouees.Add($nom); $avant = $script:Reussis + $Echecs.Count
  try {
    & $corps
    # Une étape qui n'a rien contrôlé ne doit pas passer pour réussie si elle a été demandée
    if ($Etapes -and $script:Reussis + $Echecs.Count -eq $avant) { Verifier "$nom : au moins un contrôle joué" $false }
  } catch {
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
# Aucun port du test ne doit être celui d'une vraie installation : l'habituelle, ou celle dont kit.json donne le décalage
$PortsBase = @(5433, 6380, 8081, 8082, 4000, 3000, 3200)
$decalages = @(0); $kitReel = Join-Path $habituelle 'kit.json'
if (Test-Path -LiteralPath $kitReel) { $decalages += [int]([IO.File]::ReadAllText($kitReel) | ConvertFrom-Json).decalagePorts }
$reserves = @(foreach ($x in $decalages) { $PortsBase | ForEach-Object { $_ + $x } })
$communs = @($PortsBase | ForEach-Object { $_ + $DecalagePorts } | Where-Object { $reserves -contains $_ -or $_ -gt 65535 -or $_ -lt 1024 })
if ($communs.Count) { Write-Host "Refusé : avec -DecalagePorts $DecalagePorts, le test prendrait des ports de la vraie installation ou hors limites ($($communs -join ', '))." -ForegroundColor Red; exit 2 }
if ((Test-Path -LiteralPath $Racine) -and -not (Test-Path -LiteralPath (Join-Path $Racine $Marque))) { Write-Host "Refusé : $Racine existe déjà et ne vient pas de ce test." -ForegroundColor Red; exit 2 }
# Écrire à travers une jonction changerait un autre dossier, peut-être la vraie installation
$liens = @($Racine; if (Test-Path -LiteralPath $Racine) { Get-ChildItem -LiteralPath $Racine -Directory -Force -Recurse -Depth 1 | ForEach-Object { $_.FullName } }) | Where-Object { (Test-Path -LiteralPath $_) -and ([IO.File]::GetAttributes($_) -band [IO.FileAttributes]::ReparsePoint) }
if ($liens) { Write-Host "Refusé : $(@($liens)[0]) est un lien vers un autre dossier." -ForegroundColor Red; exit 2 }
[void][IO.Directory]::CreateDirectory($Racine)
[IO.File]::WriteAllText((Join-Path $Racine $Marque), "Dossier du test tester-kit-local.ps1`r`n")
# Même marque que celle du kit : le dossier du test contient déjà des fichiers, le kit le refuserait sinon
function Marquer([string]$r) { [IO.File]::WriteAllText((Join-Path $r 'kit.json'), (@{ kit = 'wisal-local'; format = 1; racine = $r; decalagePorts = $DecalagePorts } | ConvertTo-Json), (New-Object Text.UTF8Encoding($false))) }
function Marquer-Dossier([string]$r) { [void][IO.Directory]::CreateDirectory($r); Marquer $r }
if (-not (Test-Path -LiteralPath (Join-Path $Racine 'kit.json'))) { Marquer $Racine }

$PortPg = 5433 + $DecalagePorts; $PortApi = 4000 + $DecalagePorts; $PortFga = 8081 + $DecalagePorts
$PortsKit = @(5433, 6380, 8081, 8082, 4000, 3000, 3200 | ForEach-Object { $_ + $DecalagePorts })
$Outils = Join-Path $Racine 'outils'; $Back = Join-Path $Racine 'depots\wisal-backend'; $EnvBack = Join-Path $Back '.env'
$Sauvegardes = Join-Path $Racine 'sauvegardes'; $Essai = Join-Path $Racine 'essai'
$Pieges = Join-Path ([IO.Path]::GetFullPath([IO.Path]::GetDirectoryName($Racine))) "wisal-pieges-$PID"
[void][IO.Directory]::CreateDirectory($Essai)
# PowerShell écrit parfois son cache (Microsoft\Windows\PowerShell) dans le dossier courant quand le test déplace le profil
$DossierAppelant = (Get-Location).Path
if ($OutilsDe) { $OutilsDe = (Resolve-Path -LiteralPath $OutilsDe).ProviderPath }
if ($ArchivesDe) { $ArchivesDe = (Resolve-Path -LiteralPath $ArchivesDe).ProviderPath }
if ($ModulesDe) { $ModulesDe = @($ModulesDe | ForEach-Object { (Resolve-Path -LiteralPath $_).ProviderPath }) }
Set-Location -LiteralPath $Essai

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
function Dans-Le-Kit([string]$code, [string]$autreRacine = $Racine) {
  # Exécute du code avec les fonctions du kit, sans lancer d'action, dans un PowerShell à part
  $source = [IO.File]::ReadAllText($Script)
  $coupe = $source.IndexOf('# ------------------------------------------------------------------------------------------------ Actions')
  if ($coupe -lt 0) { throw 'repère « Actions » introuvable dans wisal-local.ps1' }
  $f = Join-Path $Essai 'dans-le-kit.ps1'
  $suite = "`n[Console]::OutputEncoding = New-Object Text.UTF8Encoding(`$false)`n`$CodeSortie = 0; `$Verrou = `$null`ntry { Nettoyer-Environnement; Ajouter-Chemins`n$code`n} catch { Write-Host `"ERREUR : `$(`$_.Exception.Message)`"; exit 1 }`nexit `$CodeSortie`n"
  [IO.File]::WriteAllText($f, $source.Substring(0, $coupe) + $suite, (New-Object Text.UTF8Encoding($true)))
  $avant = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
  try { $r = @(& powershell.exe -NoProfile -ExecutionPolicy Bypass -File $f -Racine $autreRacine -DecalagePorts $DecalagePorts 2>&1 | ForEach-Object { "$_" }) -join "`n"; $script:Code = $LASTEXITCODE } finally { $ErrorActionPreference = $avant }
  [IO.File]::AppendAllText((Join-Path $Essai 'sorties.log'), "`n##### fonctions du kit (code $script:Code)`n$code`n---`n$r`n")
  $script:Sortie = $r
}
function Sql([string]$base, [string]$sql) {
  # Nom court : psql écrit une erreur si son dossier est en arabe
  if (-not $script:PgBin) { $script:PgBin = (New-Object -ComObject Scripting.FileSystemObject).GetFolder((Join-Path $Outils 'pgsql\bin')).ShortPath }
  $avant = $ErrorActionPreference; $ErrorActionPreference = 'Continue'      # un simple « NOTICE » n'est pas une erreur
  try { $r = @(& "$script:PgBin\psql.exe" -X -w -h 127.0.0.1 -p $PortPg -U postgres -d $base -tAc $sql) } finally { $ErrorActionPreference = $avant }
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
function Tuer-Du-Test([int]$n) {
  # Avant de tuer ce qui tient un port : le programme est-il bien dans le dossier du test ? (nom long ou nom court)
  if (-not $n) { return }
  $p = Get-CimInstance Win32_Process -Filter "ProcessId = $n"
  $court = (New-Object -ComObject Scripting.FileSystemObject).GetFolder($Racine).ShortPath
  foreach ($r in @($Racine, $court)) { if ("$($p.ExecutablePath)".StartsWith("$r\", [StringComparison]::OrdinalIgnoreCase)) { Tuer $n; return } }
  throw "le programme n° $n ($($p.ExecutablePath)) n'appartient pas au test : il n'est pas arrêté"
}
function Lire([string]$f) { return [IO.File]::ReadAllText($f) }
function Ecrire([string]$f, [string]$t) { [IO.File]::WriteAllText($f, $t, (New-Object Text.UTF8Encoding($false))) }
# Mots de passe inventés par le test : tests\journaux-kit-local.ps1 les retire des journaux, et la CI de son affichage
function Garder-Secret([string]$x) { [IO.File]::AppendAllText((Join-Path $Essai 'secrets-essai.txt'), "$x`r`n"); if ($env:GITHUB_ACTIONS -eq 'true') { Write-Host "::add-mask::$x" } }
function Derniere-Sauvegarde([string]$motif) { return @(Get-ChildItem -LiteralPath $Sauvegardes -Directory | Where-Object { $_.Name -like "*-$motif" } | Sort-Object Name)[-1].Name }
# Même suppression que le kit : la fonction est lue dans wisal-local.ps1
$arbreKit = [Management.Automation.Language.Parser]::ParseFile($Script, [ref]$null, [ref]$null)
$supprimer = $arbreKit.Find({ $args[0] -is [Management.Automation.Language.FunctionDefinitionAst] -and $args[0].Name -eq 'Supprimer-Arbre' }, $true)
if (-not $supprimer) { Write-Host 'Supprimer-Arbre est introuvable dans wisal-local.ps1.' -ForegroundColor Red; exit 2 }
. ([scriptblock]::Create($supprimer.Extent.Text))
function Retirer-Dossier([string]$d) {
  $d = [IO.Path]::GetFullPath($d).TrimEnd('\')
  if ($d -ne $Pieges -and -not "$d\".StartsWith("$Racine\", [StringComparison]::OrdinalIgnoreCase)) { throw "suppression refusée hors du test : $d" }
  Supprimer-Arbre $d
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
  foreach ($f in @($Script, $PSCommandPath, (Join-Path $PSScriptRoot 'journaux-kit-local.ps1'))) { $o = [IO.File]::ReadAllBytes($f); Verifier "$(Split-Path $f -Leaf) : UTF-8 avec BOM" ($o[0] -eq 0xEF -and $o[1] -eq 0xBB -and $o[2] -eq 0xBF) }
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
  $annoncees = @('install', 'start', 'admin', 'status', 'stop', 'doctor', 'logs', 'migrate', 'seed', 'backup', 'restore', 'reset-demo', 'test', 'mettre-a-jour', 'revenir')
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
    $r = (& $Lanceur reset-demo -Oui -Racine (Join-Path $Essai 'vraie') 2>&1 | ForEach-Object { "$_" }) -join "`n"
    Verifier '-Oui refusé sur toute racine qui ne vient pas du test' ($LASTEXITCODE -eq 1 -and $r -match '-Oui est refus') $r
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

# Noms qui trompent cmd. Le voisin porte le début du nom : c'est lui que « rd » effaçait.
$NomsPieges = @('a,b', 'a;b', 'a=b', 'R&D', 'a^b', 'a%b%c', 'a(b)', 'a!b', "d'or", 'a b', 'a[b]', 'é,ة')
Etape 'suppression' {
  # Chemin sans espace : avec une espace, PowerShell ajoute des guillemets et cache le défaut. Le nom court ne convient
  # pas, Windows rétablit le nom long : dossier à part, à côté de la racine du test.
  Verifier 'dossier d''essai sans espace' (-not $Pieges.Contains(' ')) $Pieges
  [void][IO.Directory]::CreateDirectory($Pieges)
  $contenu = Join-Path $Pieges 'contenu'; [void][IO.Directory]::CreateDirectory("$contenu\outil-1.0"); Ecrire "$contenu\outil-1.0\programme.txt" 'x'
  $archive = Join-Path $Pieges 'archive.zip'; Add-Type -AssemblyName System.IO.Compression.FileSystem; [IO.Compression.ZipFile]::CreateFromDirectory($contenu, $archive)
  foreach ($nom in $NomsPieges) {
    $base = Join-Path $Pieges "sup$($NomsPieges.IndexOf($nom))"; $r = Join-Path $base $nom
    $voisin = Join-Path $base ([regex]::Match($nom, '^[^,;=&^%()! ''\[]+').Value); $cible = Join-Path $base 'cible'
    foreach ($d in @($voisin, $cible)) { [void][IO.Directory]::CreateDirectory($d); Ecrire "$d\temoin.txt" 'intact' }
    $x = Join-Path $r 'telechargements\x-essai'
    $long = "\\?\$x\$('l' * 90)\$('m' * 90)\$('n' * 90)"
    [void][IO.Directory]::CreateDirectory($long); Ecrire "$x\lecture-seule.txt" 'x'; [IO.File]::SetAttributes("$x\lecture-seule.txt", 'ReadOnly, Hidden')
    [IO.File]::WriteAllText("$long\f.txt", 'x')
    & "$env:SystemRoot\System32\cmd.exe" /d /c "mklink /J `"$base\lien`" `"$cible`"" | Out-Null
    [IO.Directory]::Move("$base\lien", "$x\lien")
    Dans-Le-Kit 'Supprimer-Dossier (Join-Path $Telech ''x-essai'')' $r
    $etat = "code $Code ; dossier encore là : $([IO.Directory]::Exists("\\?\$x")) ; voisin : $(Test-Path -LiteralPath "$voisin\temoin.txt") ; cible du lien : $(Test-Path -LiteralPath "$cible\temoin.txt")"
    Verifier "« $nom » : dossier supprimé (chemin long, lecture seule), voisin et cible du lien intacts" ($Code -eq 0 -and -not [IO.Directory]::Exists("\\?\$x") -and (Test-Path -LiteralPath "$voisin\temoin.txt") -and (Test-Path -LiteralPath "$cible\temoin.txt")) "$etat`n$Sortie"
    # La même extraction que l'installation des outils, deux fois : la seconde remplace la première
    Dans-Le-Kit "Nouveau-Dossier `$Outils; foreach (`$i in 1, 2) { Copy-Item -LiteralPath '$archive' -Destination `"`$Telech\outil.zip`"; Extraire `"`$Telech\outil.zip`" `"`$Outils\outil`" }" $r
    Verifier "« $nom » : outil extrait puis remplacé, voisin intact" ($Code -eq 0 -and (Test-Path -LiteralPath "$r\outils\outil\programme.txt") -and -not (Test-Path -LiteralPath "$r\telechargements\x-outil") -and (Lire "$voisin\temoin.txt") -eq 'intact') $Sortie
  }
  # Toutes les commandes, tapées comme une personne, sur un dossier dont le nom est coupé ou étranger au kit
  foreach ($nom in @('a,b', 'a;b', 'a=b', 'R&D')) {
    $base = Join-Path $Pieges "cde$($NomsPieges.IndexOf($nom))"; $r = Join-Path $base $nom; $voisin = Join-Path $base $nom.Substring(0, 1)
    foreach ($d in @($voisin, $r)) { [void][IO.Directory]::CreateDirectory($d); Ecrire "$d\temoin.txt" 'intact' }
    $avant = (Get-Acl -LiteralPath $voisin).Sddl; $ErrorActionPreference = 'Continue'; $t = ''; $reussies = @()
    foreach ($c in @('install'), @('start'), @('stop'), @('migrate'), @('seed'), @('backup'), @('restore', '-Fichier', 'x'), @('reset-demo', '-Complet'), @('mettre-a-jour'), @('revenir'), @('test', '-Backend')) {
      $t += (& $Lanceur @c -Racine $r 2>&1 | ForEach-Object { "$_" }) -join "`n"
      if ($LASTEXITCODE -eq 0) { $reussies += $c[0] }
    }
    $ErrorActionPreference = 'Stop'
    $restes = @(foreach ($d in @($voisin, $r)) { Get-ChildItem -LiteralPath $d -Force | ForEach-Object { $_.Name } })
    Verifier "« $nom » : onze commandes refusées, dossier et voisin inchangés, droits compris" ($reussies.Count -eq 0 -and ($restes -join ',') -eq 'temoin.txt,temoin.txt' -and (Get-Acl -LiteralPath $voisin).Sddl -eq $avant) ("réussies : $($reussies -join ', ') ; présents : $($restes -join ', ')`n$t")
  }
  # node_modules remplacé par un lien : npm ne doit pas vider la cible
  $base = Join-Path $Pieges 'npm'; $r = Join-Path $base 'kit'; $c = Join-Path $base 'modules partagés'
  foreach ($d in @($c, "$r\depots\wisal-backend")) { [void][IO.Directory]::CreateDirectory($d) }; Ecrire "$c\temoin.txt" 'intact'; Ecrire "$r\depots\wisal-backend\package-lock.json" '{}'
  New-Item -ItemType Junction -Path "$r\depots\wisal-backend\node_modules" -Target $c | Out-Null
  Dans-Le-Kit 'function node.exe { $script:modules = Test-Path -LiteralPath (Join-Path (Get-Location).Path ''node_modules''); throw "NPM modules=$script:modules" }; Installer-Dependances' $r
  Verifier 'node_modules qui est un lien : retiré avant npm ci, cible intacte' ($Sortie -match 'NPM modules=False' -and (Test-Path -LiteralPath "$c\temoin.txt")) $Sortie
  # Hors de l'installation, l'installation elle-même, à travers une jonction : refusé
  $base = Join-Path $Pieges 'sup-garde'; $r = Join-Path $base 'kit'
  foreach ($d in @("$base\voisin", "$base\kit-2", "$r\donnees")) { [void][IO.Directory]::CreateDirectory($d); Ecrire "$d\temoin.txt" 'intact' }
  New-Item -ItemType Junction -Path "$r\outils" -Target "$base\voisin" | Out-Null; [void][IO.Directory]::CreateDirectory("$base\voisin\node"); Ecrire "$base\voisin\node\temoin.txt" 'intact'
  foreach ($c in @('"$Racine\..\voisin"', '"$Racine-2"', '$Racine', '"$Racine\outils\node"')) {
    Dans-Le-Kit "Supprimer-Dossier $c" $r
    Verifier "suppression de $c : refusée" ($Code -eq 1 -and $Sortie -match 'suppression refusée' -and @([IO.Directory]::GetFiles("$base\voisin", 'temoin.txt', 'AllDirectories')).Count -eq 2 -and (Test-Path -LiteralPath "$base\kit-2\temoin.txt") -and (Test-Path -LiteralPath "$r\donnees\temoin.txt")) $Sortie
  }
  Retirer-Dossier $Pieges
  $natifs = @((Lire $Script), (Lire $PSCommandPath) | ForEach-Object { [regex]::Matches($_, '(?m)^[^#\r\n]*(/c rd |cmd(\.exe)? /c rd|& npm\.cmd|Invoke-Expression).*$') } | ForEach-Object { $_.Value } | Where-Object { $_ -notmatch 'natifs = ' })
  Verifier 'plus aucune suppression par cmd ni appel de npm.cmd' ($natifs.Count -eq 0) ($natifs -join "`n")
}

# Démarrage d'un service : cmd écrit le journal, au bon endroit quel que soit le nom du dossier
Etape 'lancement' {
  foreach ($nom in $NomsPieges | Where-Object { $_ -ne 'a[b]' }) {     # crochets : refusés dès l'installation, voir « racine »
    $r = Join-Path $Essai "lance$($NomsPieges.IndexOf($nom))\$nom"
    Dans-Le-Kit 'foreach ($d in $Journaux, $Outils) { Nouveau-Dossier $d }; Copy-Item "$env:SystemRoot\System32\whoami.exe" "$Outils\essai.exe"; $l = Lancer ''redis'' $Outils "`"$Outils\essai.exe`" /user"; if (-not $l.WaitForExit(20000)) { throw ''bloqué'' }; Write-Host ([IO.File]::ReadAllText("$Journaux\redis.log"))' $r
    if ($nom.Contains('%')) { Verifier "« $nom » : lancement refusé, rien d'écrit ailleurs" ($Code -eq 1 -and $Sortie -match 'contient « % »') $Sortie }
    else { Verifier "« $nom » : programme lancé, journal au bon endroit" ($Code -eq 0 -and $Sortie -match 'S-1-\d') $Sortie }
  }
}

Etape 'racine' {
  $zone = Join-Path $Essai 'racines'; [void][IO.Directory]::CreateDirectory($zone)
  $telechargement = 'function Invoke-WebRequest { throw ''TELECHARGEMENT'' }; '
  foreach ($nom in @('a,b', 'a;b', 'a=b', 'R&D', 'a^b', 'a%b', 'a!b', 'a[b]')) {
    Dans-Le-Kit 'Verifier-Racine' (Join-Path $zone $nom)
    Verifier "installation dans « $nom » : refusée, dossier conseillé" ($Code -eq 1 -and $Sortie -match 'Racine C:\\wisal' -and -not (Test-Path -LiteralPath (Join-Path $zone $nom))) $Sortie
  }
  foreach ($nom in @("kit (d'essai) é", 'محمد')) { Dans-Le-Kit 'Verifier-Racine; Write-Host "RACINE_ACCEPTEE"' (Join-Path $zone $nom); Verifier "installation dans « $nom » : acceptée" ($Code -eq 0 -and $Sortie -match 'RACINE_ACCEPTEE') $Sortie }
  $arabe = Join-Path $zone 'محمد'; [void][IO.Directory]::CreateDirectory($arabe)
  Dans-Le-Kit 'Write-Host (($env:Path -split '';'' | Where-Object { $_ -like ''*pgsql\bin'' } | Select-Object -First 1))' $arabe
  Verifier 'racine en arabe : PostgreSQL appelé par un nom court' ($Code -eq 0 -and $Sortie -match 'pgsql' -and $Sortie -notmatch '[^\x00-\x7F]') $Sortie
  Dans-Le-Kit 'foreach ($c in "$Journaux\postgres.log", "$Sauvegardes\x.partiel\wisal_dev.dump", $PgDonnees) { Write-Host (Chemin-Postgres $c) }' $arabe
  Verifier 'racine en arabe : journal, sauvegardes et données désignés par un nom court' ($Code -eq 0 -and $Sortie -notmatch '[^\x00-\x7F]' -and $Sortie -match 'postgres\.log' -and $Sortie -match 'wisal_dev\.dump') $Sortie
  # Disque sans noms courts : Windows rend alors le nom long
  $sans = 'function Nom-Court([string]$d) { return $d }; '
  $neuf = Join-Path $zone 'محمد neuf'
  Dans-Le-Kit ($sans + 'Verifier-Racine') $neuf
  Verifier 'dossier arabe neuf sans nom court : refusé, rien ne reste' ($Code -eq 1 -and $Sortie -match 'Racine C:\\wisal' -and -not (Test-Path -LiteralPath $neuf)) $Sortie
  Dans-Le-Kit ($sans + 'Verifier-Racine') $arabe
  Verifier 'arabe sans nom court : install refuse avant tout téléchargement' ($Code -eq 1 -and $Sortie -match 'Racine C:\\wisal' -and @(Get-ChildItem -LiteralPath $arabe).Count -eq 0) $Sortie
  Dans-Le-Kit ($sans + 'Diagnostiquer') $arabe
  Verifier 'arabe sans nom court : doctor le dit, avec le dossier conseillé' ($Code -eq 1 -and $Sortie -match 'nom court' -and $Sortie -match 'Racine C:\\wisal') $Sortie
  $occupe = Join-Path $zone 'photos'; [void][IO.Directory]::CreateDirectory($occupe); Ecrire "$occupe\photo.jpg" 'x'
  Dans-Le-Kit 'Verifier-Racine' $occupe
  Verifier 'dossier existant qui contient autre chose : refusé' ($Code -eq 1 -and $Sortie -match 'n''y reconnaît pas une installation') $Sortie
  $source = Lire $Script
  Verifier 'install contrôle le dossier en premier' ($source -match "'installer' \{\r?\n[^\r\n]*\r?\n\s+Verifier-Racine") ''
}

# Dossier laissé par la version du kit d'avant la marque kit.json (première ligne du .env abîmée, comme sur les vrais postes)
function Ancienne-Racine([string]$r) {
  foreach ($d in @('outils\git\cmd', 'outils\node', 'outils\pgsql\bin', 'depots\wisal-front', 'depots\wisal-backend\storage\public', 'donnees\postgres\base', 'journaux', 'telechargements', 'rapports')) { [void][IO.Directory]::CreateDirectory("$r\$d") }
  Ecrire "$r\donnees\postgres\PG_VERSION" "16`n"; Ecrire "$r\donnees\postgres\base\1" 'donnees'; Ecrire "$r\donnees\exemples-charges.txt" 'x'
  Ecrire "$r\depots\wisal-backend\package.json" '{"name":"wisal-backend","scripts":{}}'; Ecrire "$r\depots\wisal-backend\storage\public\photo.webp" 'photo'
  Ecrire "$r\depots\wisal-backend\.env" "# GÃƒÂ©nÃƒÂ©rÃƒÂ© par wisal-local.ps1 : environnement`nNODE_ENV=development`nDATABASE_URL=postgresql://postgres@127.0.0.1:$PortPg/wisal_dev`nTOKEN_PEPPER=garde`n"
  Ecrire "$r\outils\git\cmd\git.exe" 'x'; Ecrire "$r\outils\node\node.exe" 'x'; Ecrire "$r\journaux\api.log" 'x'; Ecrire "$r\rapports\note.md" 'à moi'
}
function Empreintes([string]$r) { return @([IO.Directory]::GetFiles($r, '*', 'AllDirectories') | Where-Object { $_ -notmatch '\\kit\.(json|verrou)$' } | Sort-Object | ForEach-Object { "$_ $((Get-FileHash -LiteralPath $_).Hash)" }) -join "`n" }

Etape 'marque' {
  $z = Join-Path $Essai 'marques'
  # Dossiers de quelqu'un d'autre qui ressemblent à une installation
  $cas = @{
    'son propre depots\wisal-backend' = { param($r) [void][IO.Directory]::CreateDirectory("$r\depots\wisal-backend"); Ecrire "$r\depots\wisal-backend\package.json" '{"name":"wisal-backend"}' }
    'le kit.json d''un autre projet' = { param($r) Ecrire "$r\kit.json" '{"name":"mon-kit","format":1}' }
    'la marque d''un autre dossier' = { param($r) Marquer $r; Ecrire "$r\kit.json" (Lire "$r\kit.json").Replace('marques', 'ailleurs') }
    'outils et données, sans .env du kit' = { param($r) Ancienne-Racine $r; Ecrire "$r\depots\wisal-backend\.env" "DATABASE_URL=postgresql://moi@db/x`n" }
  }
  $n = 0
  foreach ($c in $cas.Keys) {
    $n++; $r = Join-Path $z "cas$n"; [void][IO.Directory]::CreateDirectory("$r\outils\git"); & $cas[$c] $r
    foreach ($exe in 'cmd\git.exe') { if (Test-Path -LiteralPath "$r\outils\git\$exe") { [IO.File]::Delete("$r\outils\git\$exe") } }
    Ecrire "$r\outils\git\personnel.txt" 'à moi'
    $avant = Empreintes $r
    Dans-Le-Kit 'function Telecharger { return "$Racine\rien.zip" }; function Extraire([string]$a, [string]$v) { Supprimer-Dossier $v; Nouveau-Dossier "$v\cmd"; Ecrire-Texte "$v\cmd\git.exe" @(''x'') }; Prendre-Verrou; Installer-Outil ''Git'' ''git'' ''cmd\git.exe''' $r
    Verifier "$c : refusé, rien d'écrit ni d'effacé" ($Code -eq 1 -and $Sortie -match 'rien n''y a été changé' -and (Empreintes $r) -eq $avant -and -not (Test-Path -LiteralPath "$r\kit.verrou")) $Sortie
  }
  # Installation d'avant la marque : reconnue, marquée, rien d'autre ne change
  $r = Join-Path $z 'ancienne'; Ancienne-Racine $r; $avant = Empreintes $r
  Dans-Le-Kit 'Prendre-Verrou; $Verrou.Dispose(); $m = Lire-Marque; Write-Host "marque=$($m.kit) $($m.racine)"' $r
  Verifier 'installation d''avant la marque : reconnue et marquée' ($Code -eq 0 -and $Sortie.Contains("marque=wisal-local $r")) $Sortie
  Verifier 'installation d''avant la marque : tous ses fichiers inchangés' ((Empreintes $r) -eq $avant)
  Dans-Le-Kit 'Prendre-Verrou; $Verrou.Dispose(); Write-Host ''DE_NOUVEAU''' $r
  Verifier 'puis reconnue par sa marque' ($Code -eq 0 -and $Sortie -match 'DE_NOUVEAU') $Sortie
  # Dans une vraie installation : un dossier d'outil que le kit n'a pas créé n'est pas effacé, le sien est réparé
  $faux = 'function Telecharger { return "$Racine\rien.zip" }; function Extraire([string]$a, [string]$v) { Supprimer-Dossier $v; Nouveau-Dossier "$v\cmd"; Ecrire-Texte "$v\cmd\git.exe" @(''x'') }; '
  $r = Join-Path $z 'outil'; [void][IO.Directory]::CreateDirectory("$r\outils\git"); Marquer $r; Ecrire "$r\outils\git\personnel.txt" 'à moi'
  Dans-Le-Kit ($faux + 'Installer-Outil ''Git'' ''git'' ''cmd\git.exe''') $r
  Verifier 'outils\git étranger au kit : refusé, fichier gardé' ($Code -eq 1 -and $Sortie -match 'Déplacez ce dossier' -and (Test-Path -LiteralPath "$r\outils\git\personnel.txt")) $Sortie
  [IO.File]::Delete("$r\outils\git\personnel.txt")
  Dans-Le-Kit ($faux + 'Installer-Outil ''Git'' ''git'' ''cmd\git.exe''; [IO.File]::Delete("$Outils\git\cmd\git.exe"); Installer-Outil ''Git'' ''git'' ''cmd\git.exe''; Write-Host "repare=$(Test-Path -LiteralPath "$Outils\git\cmd\git.exe")"') $r
  Verifier 'outil du kit incomplet : réparé' ($Code -eq 0 -and $Sortie -match 'repare=True') $Sortie
  foreach ($x in @('C:', 'C:\')) { Dans-Le-Kit 'Prendre-Verrou' $x; Verifier "racine $x : refusée" ($Code -eq 1 -and $Sortie -match 'disque entier') $Sortie }
}

# La personne lit le dossier retenu avant une première installation (« C:\R&D » tapé dans PowerShell arrive coupé)
Etape 'dossier-confirme' {
  $r = Join-Path $Essai 'neuf R'
  Dans-Le-Kit 'function Read-Host { return '''' }; Verifier-Racine -DemanderDossier; Write-Host ''CONTINUE''' $r
  Verifier 'première installation sans réponse : annulée, dossier affiché, rien créé' ($Code -eq 1 -and $Sortie.Contains("dans ce dossier : $r") -and $Sortie -notmatch 'CONTINUE' -and -not (Test-Path -LiteralPath $r)) $Sortie
  Dans-Le-Kit 'function Read-Host { return ''OUI'' }; Verifier-Racine -DemanderDossier; Write-Host ''CONTINUE''' $r
  Verifier 'première installation confirmée : continue' ($Code -eq 0 -and $Sortie -match 'CONTINUE') $Sortie
  $a = Join-Path $Essai 'deja'; Ancienne-Racine $a
  Dans-Le-Kit 'function Read-Host { throw ''QUESTION'' }; Verifier-Racine -DemanderDossier; Write-Host ''CONTINUE''' $a
  Verifier 'installation existante : aucune question' ($Code -eq 0 -and $Sortie -match 'CONTINUE') $Sortie
  Verifier 'install pose la question' ((Lire $Script) -match "'installer' \{\r?\n[^\r\n]*\r?\n\s+Verifier-Racine -DemanderDossier") ''
}

# « revenir » qui n'aboutit pas : services simulés, aucun programme lancé
Etape 'revenir-refuse' {
  $faux = '$git = ''x''; function git { $global:LASTEXITCODE = 0 }; $DepotsWisal = @(''wisal-backend''); function Code-Precedent { return [pscustomobject]@{ date = ''hier''; code = [pscustomobject]@{ ''wisal-backend'' = ''abcdef0123'' } } }; function Code-Actuel { return [ordered]@{ ''wisal-backend'' = ''1234567890'' } }; function Refuser-Ports-Pris { }; $script:tourne = @(''api'', ''worker''); function Services-Actifs { return $script:tourne }; function Verifier-Base-Locale { }; function Demarrer-Service { }; function Arreter-Services($l) { Write-Host "ARRET $l"; $script:tourne = @() }; function Retablir-Services($a) { Write-Host "RETABLI $a"; $script:tourne = $a }; function Migrations-De-La-Base { return @([long]5) }; '
  $r = Join-Path $Essai 'revenir'; [void][IO.Directory]::CreateDirectory("$r\depots\wisal-backend")
  # git show rend un journal vide : la base est plus récente que l'ancien code, et il n'y a aucune sauvegarde
  $journal = 'function git { $global:LASTEXITCODE = 0; if ("$args" -match '' show '') { return ''{"entries":[{"when":1}]}'' } }; '
  Dans-Le-Kit ($faux + $journal + 'Revenir') $r
  Verifier 'aucune sauvegarde : refus, services dans leur état d''avant' ($Code -eq 1 -and $Sortie -match 'aucune sauvegarde ne correspond' -and ($Sortie -notmatch 'ARRET' -or $Sortie -match 'RETABLI api worker')) $Sortie
  $memes = $journal.Replace('"when":1', '"when":5')
  Dans-Le-Kit ($faux + $memes + 'function Installer-Dependances { throw ''npm en panne'' }; function Dependances-A-Jour { return $false }; Revenir') $r
  Verifier 'dépendances en échec : dit que les services sont arrêtés et quoi lancer' ($Code -eq 1 -and $Sortie -match 'npm en panne' -and $Sortie -match 'services sont arrêtés : lancez « wisal install »') $Sortie
  Dans-Le-Kit ($faux + $memes + 'function Installer-Dependances { throw ''npm en panne'' }; function Dependances-A-Jour { return $true }; function Retablir-Services($a) { throw ''port pris'' }; Revenir') $r
  Verifier 'services impossibles à relancer : nommés, avec la commande' ($Code -eq 1 -and $Sortie -match 'Arrêté\(s\) : API, Worker\. Pour relancer : wisal start') $Sortie
}

# Envoie des réponses à « wisal admin » comme le ferait un clavier : exactement ces octets, rien avant
function Repondre-Admin([string]$fichier, [string[]]$options, [string[]]$reponses, [int]$page = 65001, [byte[]]$avant = @()) {
  $sortie = Join-Path $Essai 'admin.txt'
  $i = New-Object Diagnostics.ProcessStartInfo 'cmd.exe'
  $i.Arguments = "/d /s /c `"chcp $page >nul & powershell.exe -NoProfile -ExecutionPolicy Bypass -File `"$fichier`" $($options -join ' ') -Racine `"$Racine`" > `"$sortie`" 2>&1`""
  $i.UseShellExecute = $false; $i.CreateNoWindow = $true; $i.RedirectStandardInput = $true
  # Avec une console en 65001, .NET écrit de lui-même une marque d'encodage (EF BB BF) avant la première réponse
  $codage = [Console]::InputEncoding
  try { [Console]::InputEncoding = New-Object Text.UTF8Encoding($false); $p = [Diagnostics.Process]::Start($i) } finally { [Console]::InputEncoding = $codage }
  $octets = $avant + [Text.Encoding]::GetEncoding($page).GetBytes(($reponses -join "`r`n") + "`r`n")
  $p.StandardInput.BaseStream.Write($octets, 0, $octets.Length); $p.StandardInput.BaseStream.Flush(); $p.StandardInput.Close()
  if (-not $p.WaitForExit(600000)) { & taskkill.exe /PID $p.Id /T /F | Out-Null; $p.WaitForExit() }
  $script:Code = $p.ExitCode; $script:Sortie = Lire $sortie
  [IO.File]::AppendAllText((Join-Path $Essai 'sorties.log'), "`n##### wisal admin (code $script:Code)`n$script:Sortie`r`n")
}

# Saisies de « wisal admin » avec un faux script de création : ni base ni serveur
Etape 'admin-saisie' {
  $node = Get-Command node.exe -ErrorAction SilentlyContinue
  if (-not $node) { Write-Host '  NON ESSAYÉ : pas de Node.js sur ce PC' -ForegroundColor Yellow; return }
  $faux = Join-Path $Essai 'saisie'; $b = Join-Path $faux 'depots\wisal-backend'
  foreach ($d in "$b\scripts", "$b\node_modules\tsx", "$faux\outils\node") { [void][IO.Directory]::CreateDirectory($d) }
  Copy-Item -LiteralPath $node.Source -Destination "$faux\outils\node\node.exe"
  Ecrire "$b\package.json" '{"type":"module","scripts":{"admin:create":"tsx scripts/faux.mjs"}}'
  Ecrire "$b\node_modules\tsx\package.json" '{"name":"tsx","type":"module","exports":"./i.mjs"}'; Ecrire "$b\node_modules\tsx\i.mjs" ''
  Ecrire "$b\scripts\faux.mjs" @'
import { createInterface } from 'node:readline/promises';
import { appendFileSync } from 'node:fs';
const v = (n) => process.argv[process.argv.indexOf('--' + n) + 1];
const refus = (m) => { const e = new Error(JSON.stringify([{ code: 'custom', path: [], message: m }], null, 2)); e.name = 'ZodError'; throw e; };
if (v('email').startsWith('refusee')) refus('Adresse email invalide.');
if (v('email').startsWith('panne')) throw new Error('base injoignable');
const rl = createInterface({ input: process.stdin, output: process.stdout });
const mdp = await rl.question('Mot de passe (10 caractères min.) : '); rl.close();
appendFileSync('recu.txt', JSON.stringify([v('email'), v('first'), v('last'), v('phone'), mdp]) + '\n');
'@
  $source = Lire $Script; $coupe = $source.IndexOf('# ------------------------------------------------------------------------------------------------ Actions')
  $f = Join-Path $Essai 'saisie.ps1'
  [IO.File]::WriteAllText($f, $source.Substring(0, $coupe) + "`n[Console]::OutputEncoding = New-Object Text.UTF8Encoding(`$false)`n`$Racine = '$($faux -replace '''', '''''')'; `$Outils = `"`$Racine\outils`"; `$DepotBack = `"`$Racine\depots\wisal-backend`"`nfunction Attendre-Outbox { }`ntry { Nettoyer-Environnement; Ajouter-Chemins; Creer-Admin } catch { Write-Host `"ERREUR : `$(`$_.Exception.Message)`"; exit 1 }`nexit 0`n", (New-Object Text.UTF8Encoding($true)))
  $ficRecu = "$b\recu.txt"; $mdp = 'Mdp-secret-2026'
  function Saisir([string[]]$reponses, [int]$page = 65001, [byte[]]$avant = @()) { if (Test-Path -LiteralPath $ficRecu) { [IO.File]::Delete($ficRecu) }; Repondre-Admin $f @('admin') $reponses $page $avant; $script:Recu = ''; if (Test-Path -LiteralPath $ficRecu) { $script:Recu = (Lire $ficRecu).Trim() } }
  function Propre { return $Sortie -notmatch 'ZodError|node:internal|(?m)^\s+at ' -and -not $Sortie.Contains($mdp) }

  foreach ($page in 65001, 850) {
    Saisir @('sara@essai.test', 'Zoé', "O'Brien \", '0612345678', $mdp, $mdp) $page
    Verifier "console en $page : réponses reçues à l'octet près" ($Code -eq 0 -and $Recu -ceq "[`"sara@essai.test`",`"Zoé`",`"O'Brien \\`",`"0612345678`",`"$mdp`"]" -and (Propre)) "$Recu`n$Sortie"
    Saisir @('sara@essai.test', 'Zoé', 'Alaoui', '0612345678', $mdp, $mdp) $page ([byte[]](0xEF, 0xBB, 0xBF))
    Verifier "console en $page : marque d'encodage retirée" ($Code -eq 0 -and $Recu -match '^\["sara@essai\.test"') "$Recu`n$Sortie"
  }
  Saisir @('pas une adresse', '  Sara@Essai.TEST  ', '', 'Sara', 'Le "Grand"', '12', '+212 6 12 34 56 78', 'court', 'sanschiffreici', $mdp, $mdp)
  Verifier 'une faute par question : dite en français, question reposée' ($Code -eq 0 -and $Recu -match '^\["sara@essai\.test","Sara","Le \\"Grand\\""' -and $Sortie -match 'adresse e-mail invalide' -and $Sortie -match 'réponse vide' -and $Sortie -match 'numéro marocain invalide' -and $Sortie -match 'au moins 10 caractères' -and $Sortie -match 'une lettre et un chiffre' -and (Propre)) "$Recu`n$Sortie"
  $bonnes = @('sara@essai.test', 'Sara', 'Alaoui', '0612345678')
  foreach ($c in @(@('adresse', @('a', 'b', 'c')), @('téléphone', @('sara@essai.test', 'Sara', 'Alaoui', '1', '2', '3')), @('mot de passe', ($bonnes + @('court', 'court', 'court'))), @('confirmation', ($bonnes + @($mdp, 'x', $mdp, 'y', $mdp, 'z'))), @('aucune réponse', @('')))) {
    Saisir $c[1]
    Verifier "$($c[0]) refusée trois fois : arrêt propre, aucun compte" ($Code -eq 1 -and $Sortie -match 'trois réponses refusées : aucun compte' -and -not $Recu -and (Propre)) "$Recu`n$Sortie"
  }
  Saisir @('refusee@essai.test', 'Sara', 'Alaoui', '0612345678', $mdp, $mdp, 'sara@essai.test')
  Verifier 'adresse refusée par l''API : sa phrase, et cette seule question reposée' ($Code -eq 0 -and $Sortie -match 'refusé par l''API : Adresse email invalide' -and $Recu -match '^\["sara@' -and (Propre)) "$Recu`n$Sortie"
  Saisir @('panne@essai.test', 'Sara', 'Alaoui', '0612345678', $mdp, $mdp)
  Verifier 'autre erreur : une ligne, sans pile' ($Code -eq 1 -and $Sortie -match 'base injoignable' -and (Propre)) $Sortie
}

Etape 'copies' {
  $r = Join-Path $Essai 'copies'; $z = Join-Path $r 'sauvegardes'
  function Copie([string]$nom, [int]$mo, [bool]$complete) { $d = Join-Path $z $nom; [void][IO.Directory]::CreateDirectory("$d\storage"); $f = [IO.File]::Create("$d\storage\f"); $f.SetLength($mo * 1MB); $f.Dispose(); if ($complete) { Ecrire "$d\manifeste.json" '{"format":1}' } }
  Copie '2026-01-01_00-00-00-avant-restauration' 3 $true; Copie '2026-01-02_00-00-00-avant-restauration-brute' 5 $false; Copie '2026-01-03_00-00-00-manuelle' 7 $true
  Copie '2026-01-04_00-00-00-avant-reinitialisation' 2 $true; Copie '2026-01-05_00-00-00-manuelle.partiel' 1 $false
  Dans-Le-Kit 'Diagnostiquer' $r
  Verifier 'doctor : nombre et taille de toutes les copies' ($Sortie -match '5 copie\(s\).* : (18|19) Mo en tout' -and $Sortie -match '5 Mo\s+2026-01-02_00-00-00-avant-restauration-brute') $Sortie
  $marquees = @($Sortie -split "`n" | Where-Object { $_ -match 'peut être supprimée' } | ForEach-Object { [regex]::Match($_, '2026-01-0\d').Value }) -join ' '
  Verifier 'doctor : anciennes copies supprimables, jamais la manuelle ni la plus récente complète' ($marquees -eq '2026-01-05 2026-01-02 2026-01-01') "$marquees`n$Sortie"
}

Etape 'droits-dossier' {
  # Un parent ouvert à tous les comptes du PC, comme C:\ ; hors du dossier personnel (profil déplacé pour cet essai)
  $parent = Join-Path $Essai 'disque'; [void][IO.Directory]::CreateDirectory($parent)
  & icacls.exe $parent /grant '*S-1-5-11:(OI)(CI)M' /Q | Out-Null
  $r = Join-Path $parent 'wisal'; $profil = $env:USERPROFILE
  $env:USERPROFILE = Join-Path $Essai 'profil'; [void][IO.Directory]::CreateDirectory($env:USERPROFILE)
  function Comptes([string]$f) { return @((Get-Acl -LiteralPath $f).Access | ForEach-Object { "$($_.IdentityReference)" } | Select-Object -Unique) }
  try {
    Dans-Le-Kit 'Prendre-Verrou; Nouveau-Dossier $DepotBack; foreach ($d in ''wisal-front'', ''wisal-admin'') { Nouveau-Dossier (Join-Path $Depots $d) }; Ecrire-Configuration; Ecrire-Texte "$Journaux\worker.log" ''123456''; $Verrou.Dispose()' $r
    $moi = [Security.Principal.WindowsIdentity]::GetCurrent().Name; $ouverts = @()
    foreach ($f in @('', '\kit.json', '\kit.verrou', '\depots\wisal-backend\.env', '\journaux\worker.log')) { $c = @(Comptes "$r$f"); if ($c.Count -ne 1 -or $c[0] -ne $moi) { $ouverts += "$f : $($c -join ', ')" } }
    Verifier 'dossier neuf hors du profil : .env, codes et dossier lisibles par vous seul' ($Code -eq 0 -and $ouverts.Count -eq 0) ("$Sortie`n" + ($ouverts -join "`n"))
    # Installation faite par une version précédente du kit
    $r2 = Join-Path $parent 'ancien'; Ancienne-Racine $r2
    Dans-Le-Kit 'Diagnostiquer' $r2
    Verifier 'ancien dossier ouvert : doctor le signale' ($Code -eq 1 -and $Sortie -match 'd''autres comptes de ce PC ont accès') $Sortie
    Dans-Le-Kit 'Prendre-Verrou; $Verrou.Dispose()' $r2
    $c = @(Comptes "$r2\depots\wisal-backend\.env")
    Verifier 'ancien dossier ouvert : fermé à la commande suivante, .env compris' ($Code -eq 0 -and $c.Count -eq 1 -and $c[0] -eq $moi) ("$Sortie`n" + ($c -join "`n"))
    # Droits donnés directement à un autre compte (Utilisateurs), sur le dossier et sur un fichier intérieur
    $r3 = Join-Path $parent 'direct'; Ancienne-Racine $r3
    & icacls.exe $r3 /grant '*S-1-5-32-545:(OI)(CI)F' /Q | Out-Null; & icacls.exe "$r3\depots\wisal-backend\.env" /grant '*S-1-5-32-545:F' /Q | Out-Null
    Dans-Le-Kit 'Prendre-Verrou; $Verrou.Dispose()' $r3
    $vus = @(foreach ($f in '', '\depots\wisal-backend\.env', '\journaux\api.log') { Comptes "$r3$f" }) | Select-Object -Unique
    Verifier 'droits directs d''un autre compte : retirés, fichier intérieur compris' ($Code -eq 0 -and @($vus).Count -eq 1 -and @($vus)[0] -eq $moi) ("$Sortie`n" + ($vus -join "`n"))
    & icacls.exe $r3 /grant '*S-1-5-32-545:(OI)(CI)R' /Q | Out-Null
    Dans-Le-Kit 'function Limiter-A-Moi { }; Prendre-Verrou; $Verrou.Dispose()' $r3
    Verifier 'droits impossibles à retirer : le dit, n''annonce pas « accès limité »' ($Code -eq 1 -and $Sortie -match 'gardent un accès' -and $Sortie -notmatch 'accès limité') $Sortie
  } finally { $env:USERPROFILE = $profil }
  # Dans le dossier personnel : un partage fait à la main est retiré aussi
  $r4 = Join-Path $Essai 'profil partage'; Ancienne-Racine $r4; & icacls.exe $r4 /grant '*S-1-5-32-545:(OI)(CI)R' /Q | Out-Null
  Dans-Le-Kit 'Prendre-Verrou; $Verrou.Dispose()' $r4
  Verifier 'dossier personnel partagé à la main : partage retiré' ($Code -eq 0 -and @(Get-Acl -LiteralPath $r4 | ForEach-Object { $_.Access } | Where-Object { -not $_.IsInherited -and "$($_.IdentityReference)" -ne $moi }).Count -eq 0) $Sortie
}

Etape 'ecriture' {
  $r = Join-Path $Essai 'ecriture'; [void][IO.Directory]::CreateDirectory($r); $f = Join-Path $r '.env'
  foreach ($x in 'ouvert par un autre programme', 'en lecture seule') {
    Ecrire $f 'TOKEN_PEPPER=ancien'; $verrou = $null
    if ($x -like 'ouvert*') { $verrou = New-Object IO.FileStream($f, 'Open', 'Read', 'Read') } else { [IO.File]::SetAttributes($f, 'ReadOnly') }
    try { Dans-Le-Kit 'Ecrire-Texte "$Racine\.env" @(''TOKEN_PEPPER=nouveau'')' $r } finally { if ($verrou) { $verrou.Dispose() }; [IO.File]::SetAttributes($f, 'Normal') }
    Verifier "fichier $x : échec qui le nomme, ancien contenu gardé, aucune copie des clés" ($Code -eq 1 -and $Sortie.Contains($f) -and (Lire $f) -eq 'TOKEN_PEPPER=ancien' -and -not (Test-Path -LiteralPath "$f.nouveau")) $Sortie
  }
}

Etape 'environnement'  {
  # Première installation : pas encore de code cloné, donc aucune liste de variables à lire
  $pieges = @{ OPENAI_API_KEY = 'cle-session'; GOOGLE_CLIENT_ID = 'g'; CMI_STORE_KEY = 'c'; EMAIL_FROM = 'e'; DATABASE_URL = 'postgresql://x@db.exemple.test/x'; NODE_OPTIONS = '--no-warnings'; VARIABLE_INCONNUE = 'v'; HTTPS_PROXY = 'http://proxy.exemple.test:1' }
  $r = Join-Path $Essai 'env neuf'
  foreach ($n in $pieges.Keys) { [Environment]::SetEnvironmentVariable($n, $pieges[$n], 'Process') }
  try { Dans-Le-Kit 'foreach ($d in $Journaux, $Donnees) { Nouveau-Dossier $d }; $l = Lancer ''api'' $Donnees "set"; if (-not $l.WaitForExit(20000)) { throw ''bloqué'' }; Write-Host "MANDATAIRE=$env:HTTPS_PROXY"; Write-Host ([IO.File]::ReadAllText("$Journaux\api.log"))' $r }
  finally { foreach ($n in $pieges.Keys) { [Environment]::SetEnvironmentVariable($n, $null, 'Process') } }
  $vues = @($pieges.Keys | Where-Object { $Sortie -match "(?m)^$_=" })
  Verifier 'un service ne reçoit aucune variable de la session' ($Code -eq 0 -and $Sortie -match '(?m)^SystemRoot=' -and $vues.Count -eq 0) ("reçues : $($vues -join ', ')")
  Verifier 'le mandataire réseau reste utilisable pour télécharger' ($Sortie -match 'MANDATAIRE=http://proxy') $Sortie
  $f = Join-Path $Essai 'essai.env'; Ecrire $f "A=1`nDATABASE_URL: postgresql://x@db.exemple.test/x`n"
  Dans-Le-Kit "Write-Host (Lire-Env '$($f -replace , '')').DATABASE_URL"
  Verifier '.env à la forme « CLE: valeur » : lu comme le fait dotenv' ($Sortie -match 'db\.exemple\.test') $Sortie
}

Etape 'reessai' {
  Dans-Le-Kit '$script:n = 0; $r = Reessayer { $script:n++; if ($script:n -lt 3) { throw ''passagère'' }; ''bonne'' } 60; Write-Host "$r $script:n"'
  Verifier 'erreur passagère du contrôle final : réessayée' ($Code -eq 0 -and $Sortie -match 'bonne 3') $Sortie
  Dans-Le-Kit 'Reessayer { throw ''durable'' } 4'
  Verifier 'erreur durable : signalée' ($Code -eq 1 -and $Sortie -match 'durable') $Sortie
}

Etape 'isolement' {
  # Le test lui-même : ports de la vraie installation et jonctions refusés
  $ErrorActionPreference = 'Continue'
  foreach ($x in @(0, 1000, 60000)) {
    $r = Join-Path $Essai "ports$x"
    $t = (& powershell.exe -NoProfile -ExecutionPolicy Bypass -File $PSCommandPath -Racine $r -DecalagePorts $x -Etapes statique 2>&1 | ForEach-Object { "$_" }) -join "`n"
    Verifier "-DecalagePorts $x : refusé, rien créé" ($LASTEXITCODE -eq 2 -and $t -match 'Refusé' -and -not (Test-Path -LiteralPath $r)) $t
  }
  foreach ($x in @(@('admin', 1, 'non jouée'), @('nimporte', 2, 'inconnue'), @('statique,nimporte', 2, 'inconnue'))) {
    $t = (& powershell.exe -NoProfile -ExecutionPolicy Bypass -File $PSCommandPath -Rapide -Etapes $x[0] 2>&1 | ForEach-Object { "$_" }) -join "`n"
    Verifier "-Rapide -Etapes $($x[0]) : échec, jamais un vert sans contrôle" ($LASTEXITCODE -eq $x[1] -and $t -match $x[2] -and $t -notmatch 'KIT_LOCAL_TEST_OK') $t
  }
  $r = Join-Path $Essai 'avec-lien'; $c = Join-Path $Essai 'cible-lien'; foreach ($d in $r, $c) { [void][IO.Directory]::CreateDirectory($d) }
  Ecrire (Join-Path $r $Marque) 'x'; New-Item -ItemType Junction -Path "$r\outils" -Target $c | Out-Null
  $t = (& powershell.exe -NoProfile -ExecutionPolicy Bypass -File $PSCommandPath -Racine $r -Etapes statique 2>&1 | ForEach-Object { "$_" }) -join "`n"
  Verifier 'dossier du test qui contient une jonction : refusé' ($LASTEXITCODE -eq 2 -and $t -match 'lien vers un autre dossier') $t
  $ErrorActionPreference = 'Stop'
  $moi = Get-Process -Id $PID; $refus = $false; try { Tuer-Du-Test $moi.Id } catch { $refus = $true }
  Verifier 'un programme étranger au test n''est jamais arrêté' $refus
}

Etape 'conservation' {
  # 12 sauvegardes « avant-migration », et les seules copies de données effacées : celles-ci ne partent jamais
  $r = Join-Path $Essai 'conservation'; $z = Join-Path $r 'sauvegardes'
  function Fausse([string]$nom, [string]$motif, [string]$auto) { $d = Join-Path $z $nom; [void][IO.Directory]::CreateDirectory($d); Ecrire "$d\manifeste.json" "{`"format`":1,`"motif`":`"$motif`",`"automatique`":$auto}" }
  1..12 | ForEach-Object { Fausse ('2021-01-{0:00}_00-00-00-avant-migration' -f $_) 'avant-migration' 'true' }
  1..12 | ForEach-Object { Fausse ('2020-01-{0:00}_00-00-00-avant-restauration' -f $_) 'avant-restauration' 'true' }
  Fausse '2020-01-01_00-00-00-avant-reinitialisation' 'avant-reinitialisation' 'true'; Fausse '2020-01-01_00-00-00-manuelle' 'manuelle' 'false'
  Dans-Le-Kit 'Purger-Sauvegardes' $r
  $noms = @(Get-ChildItem -LiteralPath $z -Directory | ForEach-Object { $_.Name })
  Verifier '10 « avant-migration » gardées' (@($noms -like '*-avant-migration').Count -eq 10 -and $noms -notcontains '2021-01-01_00-00-00-avant-migration') ($noms -join "`n")
  Verifier 'avant restauration, avant remise à zéro et manuelles : jamais supprimées' (@($noms -like '2020-*').Count -eq 14) ($noms -join "`n")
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
    foreach ($o in @('node', 'git', 'pgsql', 'redis')) { & robocopy.exe (Join-Path $OutilsDe $o) (Join-Path $Outils $o) /E /XJ /MT:8 /R:1 /W:1 /NFL /NDL /NJH /NJS /NP | Out-Null; if ($LASTEXITCODE -ge 8) { throw "copie de $o" } }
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

  # Reprise des fins de ligne coupée entre l'effacement et la remise : la commande suivante la termine
  & $git -C $Back config --unset core.autocrlf
  foreach ($f in 'package.json', 'src\server.ts') { [IO.File]::Delete((Join-Path $Back $f)) }
  Dans-Le-Kit 'Cloner-Depots'
  Verifier 'reprise des fins de ligne coupée : terminée à la commande suivante' ($Code -eq 0 -and (Test-Path -LiteralPath (Join-Path $Back 'src\server.ts')) -and "$(& $git -C $Back config core.autocrlf)" -eq 'false') $Sortie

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
      $vers = Join-Path $Racine "depots\$d"; $temoin = "$vers\node_modules\.wisal-verrou"
      if ((Test-Path -LiteralPath $temoin) -and (Lire $temoin).Trim() -eq (Get-FileHash -LiteralPath (Join-Path $vers 'package-lock.json')).Hash) { continue }
      # Les paquets installés doivent couvrir tout le verrou du code cloné, aux mêmes versions (des paquets en plus ne gênent pas)
      $de = ''
      foreach ($m in $ModulesDe) {
        $manque = @(& (Join-Path $Outils 'node\node.exe') $verif (Join-Path $vers 'package-lock.json') (Join-Path $m "$d\node_modules\.package-lock.json"))
        if ($LASTEXITCODE -eq 0) { $de = Join-Path $m "$d\node_modules"; break }
      }
      if (-not $de) { throw "$d : dépendances non reprises, elles ne correspondent pas au code cloné ($($manque -join ' '))" }
      & robocopy.exe $de "$vers\node_modules" /E /SL /MT:8 /R:1 /W:1 /NFL /NDL /NJH /NJS /NP | Out-Null
      if ($LASTEXITCODE -ge 8) { throw "copie de $de" }
      Ecrire "$vers\node_modules\.wisal-verrou" (Get-FileHash -LiteralPath (Join-Path $vers 'package-lock.json')).Hash.ToLowerInvariant()
    }
  }
}

# Coupures réelles, comme une fenêtre fermée : le programme est arrêté en plein travail, puis la commande est relancée.
# Dossier à part, avec les outils déjà installés ; un seul dépôt.
Etape 'installation-coupee' {
  $r = Join-Path $Essai 'coupee'; [void][IO.Directory]::CreateDirectory($r); Marquer $r
  $depot = Join-Path $r 'depots\wisal-backend'; $base = Join-Path $r 'donnees\postgres'
  $debut = "`$Outils = '$($Outils -replace "'", "''")'; Ajouter-Chemins; `$DepotsWisal = @('wisal-backend'); foreach (`$d in `$Journaux, `$Donnees) { Nouveau-Dossier `$d }; "
  function Couper([string]$commande, [scriptblock]$moment) {
    # Même préparation que Dans-Le-Kit, puis arrêt de tout l'arbre au moment voulu
    Dans-Le-Kit 'exit 0' $r
    $f = Join-Path $Essai 'coupe.ps1'; [IO.File]::WriteAllText($f, (Lire (Join-Path $Essai 'dans-le-kit.ps1')).Replace("Ajouter-Chemins`nexit 0`n", "Ajouter-Chemins`n$debut$commande`n"), (New-Object Text.UTF8Encoding($true)))
    $p = Start-Process powershell.exe -ArgumentList '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$f`"", '-Racine', "`"$r`"", '-DecalagePorts', $DecalagePorts -WindowStyle Hidden -PassThru
    $montre = [Diagnostics.Stopwatch]::StartNew()
    while (-not $p.HasExited -and $montre.Elapsed.TotalMinutes -lt 5 -and -not (& $moment)) { Start-Sleep -Milliseconds 5 }
    $enCours = -not $p.HasExited
    if ($enCours) { $ErrorActionPreference = 'Continue'; & taskkill.exe /PID $p.Id /T /F 2>&1 | Out-Null; $ErrorActionPreference = 'Stop' }
    Start-Sleep -Seconds 2
    return $enCours
  }
  function Restes { return @(Get-ChildItem -LiteralPath (Join-Path $r 'depots'), (Join-Path $r 'donnees') -Directory -Force -ErrorAction SilentlyContinue | Where-Object { $_.Name -match 'clonage|creation|incomplet' } | ForEach-Object { $_.Name }) }
  function Code-Entier { return (Test-Path -LiteralPath "$depot\package.json") -and @(& (Join-Path $Outils 'git\cmd\git.exe') -C $depot status --porcelain).Count -eq 0 }

  try {
  $lieux = @("$r\depots\.clonage-wisal-backend", $depot)
  $moments = [ordered]@{
    'au début du clonage' = { @($lieux | Where-Object { Test-Path -LiteralPath "$_\.git" }).Count }
    'pendant l''écriture des fichiers' = { @($lieux | Where-Object { [IO.Directory]::Exists("$_\src") -or [IO.Directory]::Exists("$_\drizzle") }).Count }
  }
  foreach ($m in $moments.Keys) {
    Retirer-Dossier $depot
    $coupe = Couper 'Cloner-Depots' $moments[$m]
    Verifier "coupure $m : le clonage était en cours" ($coupe -and -not (Code-Entier)) ''
    Dans-Le-Kit ($debut + 'Cloner-Depots') $r
    Verifier "coupure $m : repris seul, code entier, aucun reste" ($Code -eq 0 -and (Code-Entier) -and (Restes).Count -eq 0) "$Sortie`n$((Restes) -join ', ')"
  }
  # Le même reste, à la place définitive : ce que laissait une version précédente du kit
  Retirer-Dossier $depot
  $coupe = Couper 'Cloner-Depots' $moments['pendant l''écriture des fichiers']
  if (Test-Path -LiteralPath $lieux[0]) { [IO.Directory]::Move($lieux[0], $depot) }
  Dans-Le-Kit ($debut + 'Cloner-Depots') $r
  Verifier 'reste d''un ancien kit coupé en pleine écriture : repris, mis de côté sans conseil de suppression' ($coupe -and $Code -eq 0 -and (Code-Entier) -and $Sortie -match 'gardé ici' -and $Sortie -match 'vérifiez vous-même' -and $Sortie -notmatch 'supprim') $Sortie
  Get-ChildItem -LiteralPath (Join-Path $r 'depots') -Directory -Force | Where-Object { $_.Name -match 'incomplet' } | ForEach-Object { Retirer-Dossier $_.FullName }
  $coupe = Couper 'Initialiser-Base' { @("$base.creation", $base | Where-Object { [IO.File]::Exists("$_\PG_VERSION") }).Count }
  Verifier 'coupure pendant initdb : la création était en cours' ($coupe -and -not (Test-Path -LiteralPath "$base\base\5\PG_VERSION")) ''
  $essaiBase = $debut + 'Initialiser-Base; Demarrer-Service ''postgres''; Write-Host "REPONSE=$(Valeur ''postgres'' ''SELECT 40 + 2'')"; Arreter-Services @(''postgres'')'
  Dans-Le-Kit $essaiBase $r
  Verifier 'coupure pendant initdb : reprise seule, PostgreSQL démarre, aucun reste' ($Code -eq 0 -and $Sortie -match 'REPONSE=42' -and (Restes).Count -eq 0) "$Sortie`n$((Restes) -join ', ')"

  # La même base, démarrée une fois mais où rien n'a été créé, puis abîmée : aucune fausse trace
  [IO.File]::Delete("$base\pg_hba.conf")
  Dans-Le-Kit $essaiBase $r
  Verifier 'vraie base jamais utilisée, abîmée : refaite, l''ancienne mise de côté' ($Code -eq 0 -and $Sortie -match 'REPONSE=42' -and @((Restes) -match 'postgres\.incomplet').Count -eq 1) $Sortie
  Get-ChildItem -LiteralPath (Join-Path $r 'donnees') -Directory | Where-Object { $_.Name -match 'incomplet' } | ForEach-Object { Retirer-Dossier $_.FullName }

  # Restes laissés à la place définitive par une version précédente du kit : mis de côté, jamais effacés
  $git = Join-Path $Outils 'git\cmd\git.exe'
  Retirer-Dossier $depot; [void][IO.Directory]::CreateDirectory("$depot\.git\objects"); Ecrire "$depot\.git\config" ''; Ecrire "$depot\.git\objects\temoin" 'x'
  Dans-Le-Kit ($debut + 'Cloner-Depots') $r
  Verifier 'dépôt illisible d''un ancien kit : repris, reste mis de côté' ($Code -eq 0 -and (Code-Entier) -and @(Get-ChildItem -Path (Join-Path $r 'depots\wisal-backend.incomplet-*\.git\objects\temoin')).Count -eq 1) $Sortie
  $vide = Join-Path $r 'depots\sans-fichiers'; & $git -c core.autocrlf=false clone --quiet --no-checkout $depot $vide; & $git -C $vide remote set-url origin 'https://github.com/bicher20/wisal-backend.git'
  Retirer-Dossier $depot; [IO.Directory]::Move($vide, $depot)
  Dans-Le-Kit ($debut + 'Cloner-Depots') $r
  Verifier 'dépôt sans aucun fichier d''un ancien kit : repris' ($Code -eq 0 -and (Code-Entier)) $Sortie
  Ecrire "$depot\.env" 'A=1'; [IO.File]::Delete("$depot\package.json")
  Dans-Le-Kit ($debut + 'Cloner-Depots') $r
  Verifier 'dépôt déjà utilisé et incomplet : jamais « OK », commande donnée, .env gardé' ($Code -eq 1 -and $Sortie -notmatch 'OK  wisal-backend' -and $Sortie -match 'restore --source=HEAD -- ''package.json''' -and (Test-Path -LiteralPath "$depot\.env")) $Sortie
  Retirer-Dossier $base; [void][IO.Directory]::CreateDirectory("$base\base\1"); Ecrire "$base\PG_VERSION" "16`n"; Ecrire "$r\donnees\exemples-charges.txt" 'x'
  Dans-Le-Kit $essaiBase $r
  Verifier 'base qui a servi et abîmée : refus, rien de changé' ($Code -eq 1 -and $Sortie -match 'base de données est abîmée.*a pu servir' -and $Sortie -notmatch 'OK  base PostgreSQL' -and (Test-Path -LiteralPath "$base\PG_VERSION")) $Sortie
  [IO.File]::Delete("$r\donnees\exemples-charges.txt")
  Dans-Le-Kit $essaiBase $r
  Verifier 'base inachevée d''un ancien kit : reprise, reste mis de côté' ($Code -eq 0 -and $Sortie -match 'REPONSE=42' -and @((Restes) -match 'postgres\.incomplet').Count -eq 1) $Sortie
  } finally {
    # Même si un contrôle a échoué : aucun PostgreSQL de cet essai ne reste en marche
    Dans-Le-Kit ($debut + 'Arreter-Services @(''postgres'')') $r
    Retirer-Dossier $r
  }
}

# Dossiers abîmés mais qui ont servi : le kit refuse, ne change rien, et n'invite jamais à supprimer. Dépôts locaux, sans réseau.
Etape 'dossier-servi' {
  $z = Join-Path $Essai 'servi'; if (Test-Path -LiteralPath $z) { Retirer-Dossier $z }
  $git = Join-Path $Outils 'git\cmd\git.exe'; $origine = Join-Path $z 'origine'; [void][IO.Directory]::CreateDirectory("$origine\src")
  foreach ($f in 'package.json', 'package-lock.json', 'src\a.ts', 'src\b.ts', "src\l'été.ts") { Ecrire "$origine\$f" "{`"f`":1}`n" }; Ecrire "$origine\.gitignore" "node_modules/`n.env`n.env.*`n/storage/`n"
  function G { $e = $ErrorActionPreference; $ErrorActionPreference = 'Continue'; try { & $git -c user.name=essai -c user.email=essai@essai.test -c core.autocrlf=false @args 2>&1 | Out-Null } finally { $ErrorActionPreference = $e } }
  G init --quiet -b main $origine; G -C $origine add --all; G -C $origine commit --quiet -m depart
  function Tout([string]$d) { return @([IO.Directory]::GetFiles($d, '*', 'AllDirectories') | Where-Object { $_ -notmatch '\\\.git\\index$' } | Sort-Object | ForEach-Object { "$_ $((Get-FileHash -LiteralPath $_).Hash)" }) -join "`n" }
  function Local-Commit([string]$c) { Ecrire "$c\src\a.ts" "mon travail`n"; G -C $c commit --quiet -am 'mon travail' }
  $cas = [ordered]@{
    'site : package-lock.json manquant, commit local et .env.local' = @('wisal-front', { param($c) Local-Commit $c; Ecrire "$c\.env.local" 'A=1'; [IO.File]::Delete("$c\package-lock.json") }, 'commits faits sur ce PC')
    'admin : .git\HEAD abîmé, commit local et .env.local' = @('wisal-admin', { param($c) Local-Commit $c; Ecrire "$c\.env.local" 'A=1'; Ecrire "$c\.git\HEAD" '' }, 'historique Git est illisible')
    'API sans .env : package-lock.json manquant, commit local et storage' = @('wisal-backend', { param($c) Local-Commit $c; [void][IO.Directory]::CreateDirectory("$c\storage"); Ecrire "$c\storage\photo.webp" 'photo'; [IO.File]::Delete("$c\package-lock.json") }, 'storage')
    'fichier modifié, jamais enregistré' = @('wisal-front', { param($c) Ecrire "$c\src\b.ts" "en cours`n"; [IO.File]::Delete("$c\package.json"); [IO.File]::Delete("$c\src\l'été.ts") }, 'fichiers modifiés')
    'fichier ajouté, jamais enregistré' = @('wisal-front', { param($c) Ecrire "$c\src\nouveau.ts" 'x'; [IO.File]::Delete("$c\package.json") }, 'fichiers ajoutés')
    'node_modules présent' = @('wisal-front', { param($c) [void][IO.Directory]::CreateDirectory("$c\node_modules"); Ecrire "$c\node_modules\x" 'x'; [IO.File]::Delete("$c\package.json") }, 'node_modules')
    'travail remis de côté (stash)' = @('wisal-front', { param($c) Ecrire "$c\src\b.ts" "en cours`n"; G -C $c stash; [IO.File]::Delete("$c\package.json") }, 'commits faits sur ce PC')
    'dépôt principal d''un worktree lié' = @('wisal-front', { param($c) G -C $c worktree add --quiet --detach (Join-Path $z 'lie'); [IO.File]::Delete("$c\package.json") }, 'git worktree')
    'fichier modifié puis caché (skip-worktree)' = @('wisal-front', { param($c) G -C $c update-index --skip-worktree src/b.ts; Ecrire "$c\src\b.ts" "en cours`n"; [IO.File]::Delete("$c\package.json") }, 'ordre d''ignorer')
    'fichier modifié puis caché (assume-unchanged)' = @('wisal-front', { param($c) G -C $c update-index --assume-unchanged src/b.ts; Ecrire "$c\src\b.ts" "en cours`n"; [IO.File]::Delete("$c\package.json") }, 'ordre d''ignorer')
    'branche locale sans commit propre' = @('wisal-front', { param($c) G -C $c branch mon-idee; [IO.File]::Delete("$c\package.json") }, 'branches locales \(mon-idee\)')
    'sans liste de fichiers, un fichier changé' = @('wisal-front', { param($c) [IO.File]::Delete("$c\.git\index"); Ecrire "$c\src\b.ts" "en cours`n"; [IO.File]::Delete("$c\package.json") }, 'fichiers modifiés')
  }
  # Outils vus par un chemin à apostrophe : la commande proposée doit rester valable
  $outilsApostrophe = Join-Path $z "l'outil"; New-Item -ItemType Junction -Path $outilsApostrophe -Target $Outils | Out-Null
  $prepare = "`$Outils = '$($outilsApostrophe -replace "'", "''")'; Ajouter-Chemins; "
  $n = 0
  foreach ($k in $cas.Keys) {
    $n++; $d, $abimer, $attendu = $cas[$k]; $r = Join-Path $z "cas$n"; $c = Join-Path $r "depots\$d"; [void][IO.Directory]::CreateDirectory("$r\depots"); Marquer $r
    G clone --quiet $origine $c; G -C $c config core.autocrlf false; & $abimer $c; $avant = Tout $c
    Dans-Le-Kit ($prepare + "`$DepotsWisal = @('$d'); Cloner-Depots") $r
    Verifier "$k : refus, rien de changé" ($Code -eq 1 -and $Sortie -match 'a pu servir' -and $Sortie -match $attendu -and (Tout $c) -eq $avant -and @(Get-ChildItem -LiteralPath "$r\depots" -Force).Count -eq 1) $Sortie
    Verifier "$k : ni « supprimer », ni « restore . »" ($Sortie -notmatch 'supprim|restore \.') $Sortie
    Verifier "$k : aucun fichier présent dans la commande proposée" (@([regex]::Matches($Sortie, "'(src/[ab]\.ts)'") | Where-Object { Test-Path -LiteralPath (Join-Path $c $_.Groups[1].Value) }).Count -eq 0) $Sortie
    if ($n -eq 4) {
      # La commande proposée, tapée telle quelle : les fichiers absents reviennent, le travail en cours reste
      $commande = [regex]::Match($Sortie, '(?m)^\s+(& ''.+ restore --source=HEAD -- .+)$').Groups[1].Value.Trim()
      if ($commande) { $ErrorActionPreference = 'Continue'; try { & ([scriptblock]::Create($commande)) 2>&1 | Out-Null } catch { $script:Sortie += "`n$_" } finally { $ErrorActionPreference = 'Stop' } }
      Verifier 'commande proposée : fichiers absents remis, fichier modifié intact' ((Test-Path -LiteralPath "$c\package.json") -and (Test-Path -LiteralPath "$c\src\l'été.ts") -and (Lire "$c\src\b.ts") -eq "en cours`n") $Sortie
    }
  }
  # Clonage coupé pendant l'écriture d'un fichier : son début exact n'est pas une modification, un autre contenu en est une
  $r = Join-Path $z 'moitie'; $c = Join-Path $r 'depots\wisal-front'; Marquer-Dossier $r; [void][IO.Directory]::CreateDirectory("$r\depots")
  G clone --quiet $origine $c; [IO.File]::Delete("$c\.git\index"); [IO.File]::Delete("$c\package.json"); $entier = Lire "$c\src\b.ts"
  foreach ($x in @($entier.Substring(0, 5), 0), @('', 0), @(($entier.Substring(0, 4) + 'X'), 1), @(($entier + 'suite'), 1)) {
    Ecrire "$c\src\b.ts" $x[0]
    Dans-Le-Kit ($prepare + 'Write-Host "TRACES=$(@(Traces-Depot (Join-Path $Depots ''wisal-front'')).Count)"') $r
    Verifier "fichier contenant « $($x[0].Trim()) » : $(if ($x[1]) { 'modifié' } else { 'à moitié écrit, sans conséquence' })" ($Code -eq 0 -and $Sortie -match "TRACES=$($x[1])") $Sortie
  }
  Verifier 'contrôle qui peut durer : annoncé' ($Sortie -match 'contrôle du dossier') $Sortie

  # Base avec des données, un fichier manquant, sans témoin de l'ancien kit
  foreach ($avecEnv in $true, $false) {
    $n++; $r = Join-Path $z "cas$n"; $b = Join-Path $r 'donnees\postgres'; Marquer-Dossier $r
    foreach ($x in 'global', 'base\1', 'base\4', 'base\5', 'base\16384') { [void][IO.Directory]::CreateDirectory("$b\$x"); Ecrire "$b\$x\PG_VERSION" "16`n" }
    Ecrire "$b\PG_VERSION" "16`n"; Ecrire "$b\postgresql.conf" ''; Ecrire "$b\global\pg_control" 'x'; Ecrire "$b\base\16384\2619" 'mes annonces'
    if ($avecEnv) { [void][IO.Directory]::CreateDirectory("$r\depots\wisal-backend"); Ecrire "$r\depots\wisal-backend\.env" "NODE_ENV=development`n" }
    $avant = Tout $b
    Dans-Le-Kit 'function Muet { throw ''INITDB LANCE'' }; Initialiser-Base' $r
    Verifier "base avec des données, pg_hba.conf manquant ($(if ($avecEnv) { 'avec' } else { 'sans' }) .env) : refus, rien de changé" ($Code -eq 1 -and $Sortie -match 'a pu servir' -and $Sortie -notmatch 'INITDB|supprim' -and (Tout $b) -eq $avant -and @(Get-ChildItem -LiteralPath "$r\donnees" -Force).Count -eq 1) $Sortie
  }
  foreach ($x in @('table créée dans « postgres »', 'base\5\16385', 'tables ajoutées'), @('tablespace', 'pg_tblspc\16390\PG_16', 'tablespace')) {
    $n++; $r = Join-Path $z "cas$n"; $b = Join-Path $r 'donnees\postgres'; Marquer-Dossier $r
    foreach ($y in 'base\1', 'base\5') { [void][IO.Directory]::CreateDirectory("$b\$y"); Ecrire "$b\$y\1259" 'x' }; Ecrire "$b\PG_VERSION" "16`n"
    $f = Join-Path $b $x[1]; [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($f)); Ecrire $f 'mes données'; $avant = Tout $b
    Dans-Le-Kit 'function Muet { throw ''INITDB LANCE'' }; Initialiser-Base' $r
    Verifier "base abîmée, $($x[0]) : refus, rien de changé" ($Code -eq 1 -and $Sortie -match 'a pu servir' -and $Sortie -match $x[2] -and (Tout $b) -eq $avant) $Sortie
  }
  Retirer-Dossier $z
}

Etape 'installation' {
  Exiger-Modules
  Wisal install -Oui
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
  Garder-Secret 'Essai-kit-2026-long'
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

Etape 'admin' {
  $mail = "admin$(Get-Random -Maximum 99999)@essai.test"; $mdp = "Essai-admin-$(Get-Random -Minimum 100000)"
  Garder-Secret $mdp
  # Une faute à chaque question, puis la bonne réponse
  Repondre-Admin $Script @('admin') @('pas une adresse', "  $mail ", 'Aicha', '', "O'Brien et Fils", '12', '06 12 34 56 78', 'court', $mdp, 'autre', $mdp, $mdp)
  Verifier 'admin : fautes signalées, questions reposées, compte créé' ($Code -eq 0 -and $Sortie -match 'compte créé' -and $Sortie -match 'adresse e-mail invalide' -and $Sortie -match 'numéro marocain invalide' -and $Sortie -match 'au moins 10 caractères' -and $Sortie -match 'saisies sont différentes') $Sortie
  Verifier 'admin : mot de passe jamais affiché' (-not $Sortie.Contains($mdp)) ''
  Wisal start
  Verifier 'admin : compte de l''équipe, super admin, nom entier' ((Sql 'wisal_dev' "SELECT u.kind || '|' || u.last_name || '|' || u.phone || '|' || g.relation FROM users u JOIN staff_grants g ON g.user_id = u.id WHERE u.email = '$mail'") -eq "staff|O'Brien et Fils|+212612345678|super_admin")
  Verifier 'admin : droit présent dans OpenFGA' ([int](Sql 'openfga' "SELECT count(*) FROM tuple WHERE relation = 'super_admin' AND object_type = 'platform'") -ge 1)
  # Le mot de passe enregistré est exactement celui tapé, sans marque ni signe en plus
  $verif = "import { eq } from 'drizzle-orm'; import { db, pool } from './src/db/client.js'; import { users } from './src/db/schema.js'; import { verifyPassword } from './src/modules/auth/password.js'; const [u] = await db.select().from(users).where(eq(users.email, '$mail')); console.log('MDP=' + await verifyPassword(u!.passwordHash, 'VERIF')); await pool.end(); process.exit(0);"
  Verifier 'admin : mot de passe enregistré à l''octet près' ((Node-Back $verif.Replace('VERIF', $mdp)) -match 'MDP=true')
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
  foreach ($p in $PortsKit) { Tuer-Du-Test (Numero $p) }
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

# Suit la consigne affichée, à la lettre : la commande est lue à l'écran, rien n'est réparé par le test
function Nombre-Sauvegardes { if (Test-Path -LiteralPath $Sauvegardes) { return @(Get-ChildItem -LiteralPath $Sauvegardes -Directory).Count }; return 0 }
function Suivre-Consigne {
  $ligne = [regex]::Match($Sortie, '(?m)version précédente :\s*\n\s*wisal ([^\r\n]+?)\s*$').Groups[1].Value
  if (-not $ligne) { Verifier 'une commande de retour est affichée' $false $Sortie; return }
  $mots = @($ligne -split '\s+')
  Wisal @mots @args
}
Etape 'migrations' {
  Wisal start
  $git = Join-Path $Outils 'git\cmd\git.exe'
  $journal = Join-Path $Back 'drizzle\meta\_journal.json'
  $bon = "$(& $git -C $Back rev-parse HEAD)"
  Wisal migrate
  Verifier 'migrate sans rien à faire : pas de sauvegarde' ($Code -eq 0 -and $Sortie -match 'déjà à jour' -and $Sortie -notmatch 'avant-migration') $Sortie
  function Nouvelle-Version([int]$rang, [string]$sql) {
    # Comme après « mettre-a-jour » : un commit de plus, copie de travail propre
    $j = Lire $journal | ConvertFrom-Json
    $j.entries += [pscustomobject]@{ idx = $j.entries.Count; version = '7'; when = [long]$j.entries[-1].when + 1000; tag = "9${rang}_essai"; breakpoints = $true }
    Ecrire $journal ($j | ConvertTo-Json -Depth 5)
    Ecrire (Join-Path $Back "drizzle\9${rang}_essai.sql") $sql
    & $git -C $Back add --all drizzle src
    & $git -C $Back -c user.name=essai -c user.email=essai@essai.test commit --quiet -m "essai $rang"
  }
  $marque = "migre$(Get-Random -Maximum 99999)"
  $r = Node-Back ($CodeVraiCompte -replace 'NOM', $marque -replace 'CODE0000', ('M' + (Get-Random -Minimum 1000000 -Maximum 9999999)))
  Verifier 'compte ajouté avant les mises à jour' ($r -match '(?m)^ANNONCE [0-9a-f-]{36}') $r

  try {
  # 1. Migration ratée : la base ne change pas, seul le code revient
  Nouvelle-Version 1 'CREATE TABLE users (id int);'
  $avant = Nombre-Sauvegardes
  Wisal start
  Verifier 'migration ratée : code 1, données dites intactes, API non relancée' ($Code -eq 1 -and $Sortie -match 'données sont intactes' -and (Numero $PortApi) -eq 0) $Sortie
  Wisal start; Wisal migrate
  Verifier 'trois échecs de suite : une seule sauvegarde' ($Code -eq 1 -and (Nombre-Sauvegardes) -eq $avant + 1 -and $Sortie -match 'sauvegarde déjà faite') $Sortie
  Suivre-Consigne
  Verifier 'consigne suivie : WISAL_RETOUR_OK' ($Code -eq 0 -and $Sortie -match 'WISAL_RETOUR_OK') $Sortie
  Wisal status
  Verifier 'après la consigne, tout tourne' ($Code -eq 0) $Sortie
  Verifier 'code d''avant et données d''avant' ("$(& $git -C $Back rev-parse HEAD)" -eq $bon -and (Sql 'wisal_dev' "SELECT count(*) FROM users WHERE email = '$marque@essai.test'") -eq '1')
  Verifier 'les commits faits sur ce PC restent dans une branche' ("$(& $git -C $Back branch --list 'avant-retour-*')" -ne '')
  Wisal revenir
  Verifier 'revenir sans mise à jour ratée : rien à annuler' ($Code -eq 1 -and $Sortie -match 'rien à annuler') $Sortie

  # 2. Migration réussie, mais l'API ne démarre plus : le code et les données reviennent ensemble
  $serveur = Join-Path $Back 'src\server.ts'; Ecrire $serveur ("throw new Error('version cassée');`n" + (Lire $serveur))
  Nouvelle-Version 2 'CREATE TABLE essai_kit (id int);'
  Wisal doctor
  Verifier 'doctor annonce la migration en attente' ($Sortie -match '1 migration\(s\) en attente') $Sortie
  Wisal start
  Verifier 'API cassée après migration : code 1 et consigne affichée' ($Code -eq 1 -and $Sortie -match 'wisal revenir' -and (Sql 'wisal_dev' "SELECT count(*) FROM pg_tables WHERE tablename = 'essai_kit'") -eq '1') $Sortie
  $affichee = $Sortie
  Suivre-Consigne
  Verifier 'données à remplacer : confirmation demandée, rien changé sans elle' ($Code -eq 1 -and $Sortie -match 'annulé' -and "$(& $git -C $Back rev-parse HEAD)" -ne $bon) $Sortie
  $script:Sortie = $affichee
  Suivre-Consigne -Oui
  Verifier 'consigne suivie et confirmée : WISAL_RETOUR_OK' ($Code -eq 0 -and $Sortie -match 'WISAL_RETOUR_OK') $Sortie
  Wisal status
  Verifier 'tout tourne, code et données d''avant' ($Code -eq 0 -and "$(& $git -C $Back rev-parse HEAD)" -eq $bon -and (Sql 'wisal_dev' "SELECT count(*) FROM pg_tables WHERE tablename = 'essai_kit'") -eq '0' -and (Sql 'wisal_dev' "SELECT count(*) FROM users WHERE email = '$marque@essai.test'") -eq '1') $Sortie
  Wisal restore -Fichier (Derniere-Sauvegarde 'avant-restauration') -Oui
  Verifier 'sauvegarde d''un code plus récent : refusée' ($Code -eq 1 -and $Sortie -match 'version plus récente') $Sortie

  # 3. Migration réussie, tout démarre
  Nouvelle-Version 3 'CREATE TABLE essai_kit (id int);'
  Wisal migrate
  Verifier 'migrate : sauvegarde automatique, puis schéma à jour' ($Code -eq 0 -and $Sortie -match 'avant-migration' -and (Sql 'wisal_dev' "SELECT count(*) FROM pg_tables WHERE tablename = 'essai_kit'") -eq '1') $Sortie
  Verifier 'API et worker relancés' ((Numero $PortApi) -ne 0 -and @(Processus-Worker).Count -eq 1)
  Wisal revenir -Oui
  Verifier 'revenir après une migration réussie : code et données d''avant' ($Code -eq 0 -and "$(& $git -C $Back rev-parse HEAD)" -eq $bon -and (Sql 'wisal_dev' "SELECT count(*) FROM pg_tables WHERE tablename = 'essai_kit'") -eq '0') $Sortie
  } finally { & $git -C $Back reset --quiet --hard $bon }      # seulement pour les étapes suivantes, si un contrôle a échoué
}

Etape 'base-vide' {
  # Sans site ni admin : ces commandes ne relancent que ce qui tournait
  Wisal stop; Dans-Le-Kit "Demarrer-Service 'postgres'"
  Wisal backup
  $sauve = Derniere-Sauvegarde 'manuelle'; $comptes = Sql 'wisal_dev' 'SELECT count(*) FROM users'; $fichiers = Etat-Fichiers
  function Vider([string[]]$bases) { Wisal stop; Dans-Le-Kit "Demarrer-Service 'postgres'; foreach (`$b in '$($bases -join "','")') { Supprimer-Base `$b }" }
  function Est-Revenu { return $Code -eq 0 -and $Sortie -match 'WISAL_RESTAURATION_OK' -and (Sql 'wisal_dev' 'SELECT count(*) FROM users') -eq $comptes -and (Etat-Fichiers) -eq $fichiers }
  Vider 'wisal_dev'; Dans-Le-Kit "Creer-Base 'wisal_dev'"
  Wisal backup
  Verifier 'base sans schéma : backup le dit' ($Code -eq 1 -and $Sortie -match 'base est vide') $Sortie
  $brutes = @(Get-ChildItem -LiteralPath $Sauvegardes -Directory -Filter '*-avant-restauration-brute').Count
  Wisal restore -Fichier $sauve -Oui
  Verifier 'base sans schéma : restore remet tout' (Est-Revenu) $Sortie
  Verifier 'fichiers encore présents copiés avant d''être remplacés' (@(Get-ChildItem -LiteralPath $Sauvegardes -Directory -Filter '*-avant-restauration-brute').Count -eq $brutes + 1) $Sortie
  Vider 'wisal_dev', 'openfga'
  Wisal restore -Fichier $sauve -Oui
  Verifier 'les deux bases absentes : restore remet tout' (Est-Revenu) $Sortie
  Sql 'wisal_dev' 'DROP TABLE users CASCADE' | Out-Null
  Wisal reset-demo -Oui
  Verifier 'base incomplète : reset-demo refuse et dit quoi faire' ($Code -eq 1 -and $Sortie -match 'reset-demo -Complet') $Sortie
  Wisal restore -Fichier $sauve -Oui
  Verifier 'base incomplète : restore remet tout' (Est-Revenu) $Sortie
  Vider 'wisal_dev', 'openfga'
  Wisal reset-demo -Complet -Oui
  Verifier 'bases absentes : reset-demo -Complet réussit' ($Code -eq 0 -and $Sortie -match 'WISAL_REINITIALISATION_OK' -and [int](Sql 'wisal_dev' 'SELECT count(*) FROM users WHERE is_example') -gt 0) $Sortie
  Vider 'wisal_dev', 'openfga'
  Wisal reset-demo -Oui
  Verifier 'bases absentes : reset-demo réussit' ($Code -eq 0 -and $Sortie -match 'WISAL_REINITIALISATION_OK' -and [int](Sql 'openfga' 'SELECT count(*) FROM tuple') -gt 0) $Sortie
  Wisal restore -Fichier $sauve -Oui
  Verifier 'retour aux données de départ' (Est-Revenu) $Sortie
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
  Set-Location -LiteralPath $DossierAppelant
  # Arrêt par le kit, puis contrôle : seuls les processus de cette racine sont concernés
  if (Test-Path -LiteralPath (Join-Path $Racine 'depots')) { Wisal stop; Verifier 'arrêt final : plus rien ne tourne' (Rien-Ne-Tourne) $Sortie }
  if (-not $Garder) {
    Retirer-Dossier $Pieges
    Retirer-Dossier $Racine
  }
}

# Demandée, connue, mais jamais atteinte : par exemple une étape d'installation avec -Rapide
foreach ($e in @($Etapes | Where-Object { $_ -and $Jouees -notcontains $_ })) { Verifier "$e : étape demandée mais non jouée" $false }
if (-not $Etapes -and $Jouees.Count -eq 0) { Verifier 'au moins une étape jouée' $false }
Write-Host ''
if ($Echecs.Count) { Write-Host "$Reussis contrôles réussis, $($Echecs.Count) en échec :" -ForegroundColor Red; $Echecs | ForEach-Object { Write-Host "  - $_" }; exit 1 }
Write-Host "KIT_LOCAL_TEST_OK ($Reussis contrôles)" -ForegroundColor Green
exit 0
