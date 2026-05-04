@echo off
call "%~dp000-admin-check.bat"

mkdir "%~dp0..\logs" 2>nul

echo Exportando eventos del sistema...
wevtutil epl System "%~dp0..\logs\system-events.evtx"

echo Exportando eventos de aplicacion...
wevtutil epl Application "%~dp0..\logs\application-events.evtx"

echo Logs exportados en formato EVTX.
pause