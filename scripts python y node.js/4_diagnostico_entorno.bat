@echo off
setlocal DisableDelayedExpansion
chcp 65001 >nul

rem ==============================================================================
rem TecnicoPc - Diagnostico Integral de Entorno (Python, Node.js, Hardware y BLAS)
rem ==============================================================================

echo ==============================================================================
echo  TECNICOPC - DIAGNOSTICO COMPLETO DE CIENCIA DE DATOS Y ENTORNO
echo ==============================================================================
echo.

where python.exe >nul 2>nul
if %ERRORLEVEL% equ 0 (
    python.exe "%~dp0python\hardware_diag.py"
) else (
    echo [!] Python no detectado en PATH.
)

echo.
where node.exe >nul 2>nul
if %ERRORLEVEL% equ 0 (
    node.exe "%~dp0node\diagnose_node_env.js"
) else (
    echo [!] Node.js no detectado en PATH.
)

echo.
if "%~1"=="" (
    if not defined TECNICOPC_NO_PAUSE pause
)
exit /b 0
