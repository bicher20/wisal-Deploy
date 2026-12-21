@echo off
rem Wisal en local : admin (double-cliquer ce fichier)
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0wisal-local.ps1" admin
echo.
pause
