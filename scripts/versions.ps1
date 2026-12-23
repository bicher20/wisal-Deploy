<#
.SYNOPSIS
  Lanceur Windows (PowerShell 5.1, SANS droits administrateur) de scripts/versions.sh.

.DESCRIPTION
  Trouve bash.exe de Git pour Windows (installation par utilisateur, « portable » ou système) et la commande gh
  (GitHub CLI), puis lance scripts/versions.sh avec les mêmes actions. Ni Docker, ni WSL, ni installation système.
  Outils réellement nécessaires : bash, git et gh connecté (« gh auth login ») ; ni jq ni curl.

  publier et retour exigent une confirmation tapée (sauf publier -Simulation, qui n'écrit rien).

.EXAMPLE
  powershell -ExecutionPolicy Bypass -File scripts\versions.ps1 etat
  powershell -ExecutionPolicy Bypass -File scripts\versions.ps1 etat -Recette
  powershell -ExecutionPolicy Bypass -File scripts\versions.ps1 proposer -Recette backend=main
  powershell -ExecutionPolicy Bypass -File scripts\versions.ps1 pr -Recette
  powershell -ExecutionPolicy Bypass -File scripts\versions.ps1 publier -Recette -Simulation
  powershell -ExecutionPolicy Bypass -File scripts\versions.ps1 publier -Recette
  powershell -ExecutionPolicy Bypass -File scripts\versions.ps1 retour
  « -ExecutionPolicy Bypass » ne vaut que pour cette commande et ne demande aucun droit administrateur.
  Guide : docs/09-deploiement.md § 11 et 12.
#>
param(
  [Parameter(Position = 0)]
  [ValidateSet('etat', 'proposer', 'pr', 'publier', 'retour', 'aide')]
  [string]$Action = 'aide',
  [switch]$Recette,
  [switch]$Simulation,
  [switch]$DepuisRecette,
  [Parameter(ValueFromRemainingArguments = $true)]
  [string[]]$Arguments = @()
)

$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [Text.Encoding]::UTF8
$OutputEncoding = [Text.Encoding]::UTF8

function Find-Bash {
  $candidats = @()
  if ($env:WISAL_BASH) { $candidats += $env:WISAL_BASH }
  $candidats += @(
    (Join-Path $env:LOCALAPPDATA 'Programs\Git\bin\bash.exe'),
    (Join-Path $env:USERPROFILE 'PortableGit\bin\bash.exe'),
    (Join-Path $env:USERPROFILE 'Documents\PortableGit\bin\bash.exe')
  )
  if ($env:ProgramFiles) { $candidats += (Join-Path $env:ProgramFiles 'Git\bin\bash.exe') }
  $git = Get-Command git.exe -ErrorAction SilentlyContinue
  if ($git) {
    # …\Git\cmd\git.exe ou …\Git\bin\git.exe → …\Git\bin\bash.exe
    $candidats += (Join-Path (Split-Path (Split-Path $git.Source -Parent) -Parent) 'bin\bash.exe')
  }
  foreach ($c in $candidats) { if ($c -and (Test-Path -LiteralPath $c)) { return (Resolve-Path -LiteralPath $c).Path } }
  return $null
}

function Find-Gh {
  $gh = Get-Command gh.exe -ErrorAction SilentlyContinue
  if ($gh) { return $gh.Source }
  foreach ($c in @((Join-Path $env:LOCALAPPDATA 'Programs\gh\bin\gh.exe'), (Join-Path $env:LOCALAPPDATA 'Programs\GitHub CLI\gh.exe'))) {
    if (Test-Path -LiteralPath $c) { return $c }
  }
  return $null
}

$racine = Split-Path -Parent $PSScriptRoot
$script = Join-Path $PSScriptRoot 'versions.sh'
$envNom = if ($Recette) { 'RECETTE' } else { 'PRODUCTION' }

$bash = Find-Bash
if (-not $bash) {
  Write-Host "✘ bash.exe introuvable. Installer Git pour Windows SANS droits administrateur : https://git-scm.com/download/win"
  Write-Host "  → « 64-bit Git for Windows Portable » (archive à décompresser dans votre dossier), ou l'installateur en"
  Write-Host "    choisissant « Only for me ». Sinon indiquer le chemin : `$env:WISAL_BASH = 'C:\...\bin\bash.exe'"
  exit 1
}
$gh = Find-Gh
if (-not $gh) {
  Write-Host "✘ gh (GitHub CLI) introuvable. Sans droits administrateur : https://github.com/cli/cli/releases"
  Write-Host "  → archive « gh_X.Y.Z_windows_amd64.zip », décompresser dans $env:LOCALAPPDATA\Programs\gh, puis « gh auth login »."
  exit 1
}
# gh doit être trouvé par bash : son dossier est ajouté au PATH de ce processus seulement
$env:Path = (Split-Path -Parent $gh) + ';' + $env:Path

if ($Action -eq 'aide') {
  & $bash ($script -replace '\\', '/') aide
  exit 0
}

$argsSh = @($Action)
if ($Recette) { $argsSh += '--recette' }
if ($DepuisRecette) { $argsSh += '--depuis-recette' }
if ($Simulation) {
  if ($Action -ne 'publier') { Write-Host "✘ -Simulation ne s'utilise qu'avec publier"; exit 2 }
  $argsSh += '--simulation'
}
foreach ($a in $Arguments) {
  # Seuls les arguments attendus par versions.sh passent (application=REF ou commit de retour)
  if ($a -notmatch '^((backend|front|admin)=[A-Za-z0-9._/-]+|[0-9a-f]{7,40})$') { Write-Host "✘ argument refusé : $a"; exit 2 }
  $argsSh += $a
}

if (($Action -eq 'publier' -and -not $Simulation) -or $Action -eq 'retour') {
  $mot = if ($Action -eq 'publier') { "PUBLIER $envNom" } else { "RETOUR $envNom" }
  Write-Host ""
  if ($Action -eq 'publier') {
    Write-Host "Vous allez placer les branches « $($envNom.ToLower()) » des 3 dépôts sur les commits de $(if ($Recette) { 'versions-recette.env' } else { 'versions.env' })."
    Write-Host "Conseil : lancer d'abord  scripts\versions.ps1 publier$(if ($Recette) { ' -Recette' }) -Simulation"
  } else {
    Write-Host "Vous allez remettre le fichier de versions $($envNom.ToLower()) à un état précédent, sur cet ordinateur seulement (ensuite : pr, fusion, git pull, publier)."
  }
  $saisie = Read-Host "Pour confirmer, tapez exactement : $mot"
  if ($saisie -cne $mot) { Write-Host "Annulé : rien n'a été fait."; exit 1 }
}

Push-Location $racine
try {
  & $bash ($script -replace '\\', '/') @argsSh
  $code = $LASTEXITCODE
} finally {
  Pop-Location
}
exit $code
