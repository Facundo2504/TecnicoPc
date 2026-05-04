@echo off
call "%~dp000-admin-check.bat"

mkdir "%~dp0..\logs" 2>nul

echo Comprobando estado rapido de la imagen de Windows...
DISM /Online /Cleanup-Image /CheckHealth > "%~dp0..\logs\dism-checkhealth.txt"

echo Analizando imagen de Windows...
DISM /Online /Cleanup-Image /ScanHealth > "%~dp0..\logs\dism-scanhealth.txt"

echo Resultados guardados en logs.
pause