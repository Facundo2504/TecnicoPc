@echo off
call "%~dp000-admin-check.bat"

mkdir "%~dp0..\logs" 2>nul

echo Ejecutando reparacion SFC...
sfc /scannow > "%~dp0..\logs\sfc-scannow.txt"

echo Resultado guardado en logs\sfc-scannow.txt
pause