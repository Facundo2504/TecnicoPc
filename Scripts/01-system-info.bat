@echo off
call "%~dp000-admin-check.bat"

mkdir "%~dp0..\logs" 2>nul

echo Generando informacion del sistema...
systeminfo > "%~dp0..\logs\systeminfo.txt"
wmic cpu get name > "%~dp0..\logs\cpu.txt"
wmic memorychip get capacity,speed,manufacturer > "%~dp0..\logs\ram.txt"
wmic diskdrive get model,size,status > "%~dp0..\logs\disks.txt"
ipconfig /all > "%~dp0..\logs\network.txt"

echo Reportes generados en la carpeta logs.
pause