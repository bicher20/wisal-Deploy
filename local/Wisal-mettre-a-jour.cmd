@echo off
rem Wisal en local : mettre-a-jour (double-cliquer ce fichier)
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0wisal-local.ps1" mettre-a-jour
echo.
pause
