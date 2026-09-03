@echo off
setlocal EnableExtensions DisableDelayedExpansion
echo [ADVERTENCIA] Lanzador heredado: se usara el flujo protegido DiskRepairScheduled.
echo CHKDSK /r no se automatiza; respalde datos y descarte falla fisica primero.
echo.
set "TECNICOPC_ACTION=DiskRepairScheduled"
@"%~dp0Scripts\_run-toolkit.bat" %*
