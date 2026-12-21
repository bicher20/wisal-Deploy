@echo off
rem Wisal en local : demarrer (double-cliquer ce fichier)
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0wisal-local.ps1" demarrer
echo.
pause
