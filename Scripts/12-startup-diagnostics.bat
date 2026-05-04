@echo off
call "%~dp000-admin-check.bat"

mkdir "%~dp0..\logs" 2>nul

echo Exportando programas de inicio...
wmic startup get caption,command > "%~dp0..\logs\startup-programs.txt"

echo Exportando procesos activos...
tasklist > "%~dp0..\logs\tasklist.txt"

echo Reportes generados en logs.
pause