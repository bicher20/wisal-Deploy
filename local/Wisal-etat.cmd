@echo off
rem Wisal en local : etat (double-cliquer ce fichier)
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0wisal-local.ps1" etat
echo.
pause
