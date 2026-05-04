@echo off
call "%~dp000-admin-check.bat"

echo Iniciando analisis completo con Microsoft Defender...
powershell -ExecutionPolicy Bypass -Command "Start-MpScan -ScanType FullScan"

pause