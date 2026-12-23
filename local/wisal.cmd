@echo off
rem Wisal en local : "wisal start", "wisal stop", "wisal help"... (dans PowerShell : ".\wisal start")
if not exist "%~dp0wisal-local.ps1" (
  echo Le fichier wisal-local.ps1 est introuvable a cote de wisal.cmd : decompressez tout le dossier.
  exit /b 1
)
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0wisal-local.ps1" %*
exit /b %errorlevel%
