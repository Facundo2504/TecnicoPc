@echo off
setlocal EnableExtensions DisableDelayedExpansion
echo [ADVERTENCIA] Lanzador heredado: se usara FullSafeRepair, con diagnostico previo.
echo DISM RestoreHealth y SFC ScanNow requieren evidencia y postcondiciones verificadas.
echo.
set "TECNICOPC_ACTION=FullSafeRepair"
@"%~dp0Scripts\_run-toolkit.bat" %*
