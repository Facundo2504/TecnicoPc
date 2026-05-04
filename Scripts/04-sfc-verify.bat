@echo off
call "%~dp000-admin-check.bat"

mkdir "%~dp0..\logs" 2>nul

echo Verificando archivos del sistema sin reparar...
sfc /verifyonly > "%~dp0..\logs\sfc-verify.txt"

echo Resultado guardado en logs\sfc-verify.txt
pause