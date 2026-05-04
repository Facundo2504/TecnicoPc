@echo off
call "%~dp000-admin-check.bat"

mkdir "%~dp0..\logs" 2>nul

echo Reparando imagen de Windows...
DISM /Online /Cleanup-Image /RestoreHealth > "%~dp0..\logs\dism-restorehealth.txt"

echo Resultado guardado en logs\dism-restorehealth.txt
pause