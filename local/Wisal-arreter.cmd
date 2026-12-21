@echo off
rem Wisal en local : arreter (double-cliquer ce fichier)
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0wisal-local.ps1" arreter
echo.
pause
