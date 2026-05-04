@echo off
call "%~dp000-admin-check.bat"

mkdir "%~dp0..\logs" 2>nul

echo Analizando disco C: en modo solo lectura...
chkdsk C: > "%~dp0..\logs\chkdsk-readonly.txt"

echo Resultado guardado en logs\chkdsk-readonly.txt
pause