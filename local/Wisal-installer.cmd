@echo off
rem Wisal en local : installer (double-cliquer ce fichier)
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0wisal-local.ps1" installer
echo.
pause
