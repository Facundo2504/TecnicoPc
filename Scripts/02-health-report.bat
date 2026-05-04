@echo off
call "%~dp000-admin-check.bat"

echo Abriendo Monitor de confiabilidad...
start perfmon /rel

echo Generando informe de rendimiento...
perfmon /report

pause