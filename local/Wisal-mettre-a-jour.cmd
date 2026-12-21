@echo off
rem Wisal en local : mettre-a-jour (double-cliquer ce fichier)
if not exist "%~dp0wisal-local.ps1" (
  echo.
  echo Le fichier wisal-local.ps1 est introuvable a cote de ce raccourci.
  echo Vous avez probablement ouvert ce fichier directement depuis le ZIP.
  echo Faites un clic droit sur Wisal-local.zip, puis "Extraire tout...", puis relancez ce fichier depuis le dossier extrait.
  echo.
  pause
  exit /b 1
)
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0wisal-local.ps1" mettre-a-jour
echo.
pause
