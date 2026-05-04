@echo off
title PC Repair Toolkit - Reparacion segura
call "%~dp000-admin-check.bat"

mkdir "%~dp0..\logs" 2>nul

echo ==========================================
echo PC REPAIR TOOLKIT - REPARACION SEGURA
echo ==========================================
echo.

echo [1/9] Informacion del sistema...
systeminfo > "%~dp0..\logs\systeminfo.txt"

echo [2/9] Configuracion de red...
ipconfig /all > "%~dp0..\logs\network.txt"

echo [3/9] Chequeo de disco solo lectura...
chkdsk C: > "%~dp0..\logs\chkdsk-readonly.txt"

echo [4/9] Verificacion SFC sin reparar...
sfc /verifyonly > "%~dp0..\logs\sfc-verify.txt"

echo [5/9] Analisis DISM...
DISM /Online /Cleanup-Image /CheckHealth > "%~dp0..\logs\dism-checkhealth.txt"
DISM /Online /Cleanup-Image /ScanHealth > "%~dp0..\logs\dism-scanhealth.txt"

echo [6/9] Reparacion DISM...
DISM /Online /Cleanup-Image /RestoreHealth > "%~dp0..\logs\dism-restorehealth.txt"

echo [7/9] Reparacion SFC...
sfc /scannow > "%~dp0..\logs\sfc-scannow.txt"

echo [8/9] Limpieza DNS...
ipconfig /flushdns > "%~dp0..\logs\dns-flush.txt"

echo [9/9] Exportando eventos...
wevtutil epl System "%~dp0..\logs\system-events.evtx"
wevtutil epl Application "%~dp0..\logs\application-events.evtx"

echo.
echo Reparacion segura finalizada.
echo Revisa la carpeta logs.
echo Se recomienda reiniciar el equipo.
pause