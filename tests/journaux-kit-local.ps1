<#
  Copie les journaux d'un essai du kit (tests\tester-kit-local.ps1 -Garder) sans aucun secret, pour les joindre à la CI.

    powershell -ExecutionPolicy Bypass -File tests\journaux-kit-local.ps1 -Racine <dossier du test> -Vers <dossier neuf>
    … -Masquer : écrit seulement les consignes « ::add-mask:: » de GitHub Actions, pour l'affichage des étapes suivantes

  Seuls les journaux sont copiés : jamais .env, comptes-demo.txt, les sauvegardes ni la base. Les secrets générés sur la
  machine sont remplacés par ***, puis chaque copie est relue : s'il en reste un, rien n'est gardé et le code est 1.
#>
param([Parameter(Mandatory = $true)][string]$Racine, [string]$Vers, [switch]$Masquer)
$ErrorActionPreference = 'Stop'
$utf8 = New-Object Text.UTF8Encoding($false)
[Console]::OutputEncoding = $utf8
function Lire([string]$f) {
  # Les services peuvent encore écrire : lecture partagée
  $l = New-Object IO.StreamReader((New-Object IO.FileStream($f, 'Open', 'Read', 'ReadWrite, Delete')), [Text.Encoding]::UTF8)
  try { return $l.ReadToEnd() } finally { $l.Dispose() }
}

if (-not (Test-Path -LiteralPath (Join-Path $Racine 'essai-du-kit.txt'))) { Write-Host "Refusé : $Racine n'est pas un dossier du test."; exit 2 }
$back = Join-Path $Racine 'depots\wisal-backend'
$secrets = New-Object 'Collections.Generic.HashSet[string]'
$sources = @((Join-Path $back '.env'), (Join-Path $Racine 'donnees\avant\env')) | Where-Object { Test-Path -LiteralPath $_ }
if (Test-Path -LiteralPath (Join-Path $Racine 'sauvegardes')) {
  $sources = @($sources) + @([IO.Directory]::GetFiles((Join-Path $Racine 'sauvegardes'), '*.env', 'AllDirectories')) + @([IO.Directory]::GetFiles((Join-Path $Racine 'sauvegardes'), 'env.txt', 'AllDirectories'))
}
foreach ($f in $sources) {
  if ($f) { foreach ($m in [regex]::Matches((Lire $f), '(?m)^\s*\w*(?:SECRET|PEPPER|TOKEN|PASSWORD|_KEY)\w*\s*=\s*(\S{8,})\s*$')) { [void]$secrets.Add($m.Groups[1].Value) } }
}
# Mots de passe et clés TOTP des comptes d'exemple (« libellé : valeur »)
$demo = @(Join-Path $back 'comptes-demo.txt')
if (Test-Path -LiteralPath (Join-Path $Racine 'sauvegardes')) { $demo += [IO.Directory]::GetFiles((Join-Path $Racine 'sauvegardes'), 'comptes-demo.txt', 'AllDirectories') }
foreach ($f in $demo) {
  if (Test-Path -LiteralPath $f) { foreach ($m in [regex]::Matches((Lire $f), '(?im)(?:passe|TOTP)[^:\r\n]*:\s*(\S{8,})')) { [void]$secrets.Add($m.Groups[1].Value) } }
}
# Mots de passe inventés par le test
$inventes = Join-Path $Racine 'essai\secrets-essai.txt'
if (Test-Path -LiteralPath $inventes) { foreach ($l in (Lire $inventes) -split '\r?\n') { if ($l.Length -ge 8) { [void]$secrets.Add($l) } } }
# Codes de connexion : tout nombre isolé d'exactement six chiffres
$codeSix = '(?<![\w:-]|\d\.)\d{6}(?![\w:-]|\.\d)'
if ($Masquer) { foreach ($s in $secrets) { Write-Host "::add-mask::$s" }; Write-Host "$($secrets.Count) valeur(s) masquée(s)"; exit 0 }

if (-not $Vers) { Write-Host 'Indiquez -Vers <dossier neuf>.'; exit 2 }
[void][IO.Directory]::CreateDirectory($Vers)
$copies = @()
foreach ($f in @(Get-ChildItem -LiteralPath (Join-Path $Racine 'journaux') -File -ErrorAction SilentlyContinue) + @(Get-ChildItem -LiteralPath (Join-Path $Racine 'essai') -File -ErrorAction SilentlyContinue | Where-Object { $_.Name -in 'sorties.log', 'autre-base.log', 'admin.txt' })) {
  $t = Lire $f.FullName
  foreach ($s in $secrets) { $t = $t.Replace($s, '***') }
  $t = $t -replace 'eyJ[\w-]+\.[\w-]+\.[\w-]+', '***' -replace '(?i)\b[0-9a-f]{64,}\b', '***'
  $t = $t -replace '(?im)^(.*"?(?:cookie|set-cookie|authorization|x-csrf-token)"?\s*[:=]\s*)\S.*$', '$1***'
  $t = $t -replace $codeSix, '******'
  $copie = Join-Path $Vers ($f.Name -replace '\.log\.1$', '.precedent.log')
  [IO.File]::WriteAllText($copie, $t, $utf8); $copies += $copie
}
foreach ($c in $copies) {
  $t = Lire $c
  if (@($secrets | Where-Object { $t.Contains($_) }).Count -or $t -match $codeSix) {
    foreach ($x in $copies) { [IO.File]::Delete($x) }
    Write-Host 'Un secret restait dans une copie : aucun journal gardé.'; exit 1
  }
}
Write-Host "JOURNAUX_OK : $($copies.Count) fichier(s), $($secrets.Count) secret(s) masqué(s)"
exit 0
