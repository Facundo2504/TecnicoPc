@echo off
call "%~dp000-admin-check.bat"

echo Limpiando temporales del usuario...
del /q /f /s "%TEMP%\*" 2>nul

echo Limpiando temporales de Windows...
del /q /f /s "C:\Windows\Temp\*" 2>nul

echo Limpieza segura completada.
pause