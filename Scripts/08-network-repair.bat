@echo off
call "%~dp000-admin-check.bat"

mkdir "%~dp0..\logs" 2>nul

echo Guardando configuracion de red actual...
ipconfig /all > "%~dp0..\logs\network-before-repair.txt"

echo Limpiando cache DNS...
ipconfig /flushdns

echo Renovando IP...
ipconfig /release
ipconfig /renew

echo Restableciendo Winsock...
netsh winsock reset

echo Restableciendo pila TCP/IP...
netsh int ip reset "%~dp0..\logs\netsh-ip-reset.txt"

echo Reparacion de red completada.
echo Se recomienda reiniciar el equipo.
pause