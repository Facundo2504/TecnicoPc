@echo off
setlocal EnableExtensions DisableDelayedExpansion
chcp 65001 >nul

rem ==============================================================================
rem TecnicoPc - Diagnostico Integral de Entorno (Python, Node.js, Hardware y BLAS)
rem ==============================================================================

echo ==============================================================================
echo  TECNICOPC - DIAGNOSTICO COMPLETO DE CIENCIA DE DATOS Y ENTORNO
echo ==============================================================================
echo.

set "FINAL_RC=0"

where python.exe >nul 2>nul
if %ERRORLEVEL% equ 0 (
    if exist "%~dp0python\hardware_diag.py" (
        python.exe "%~dp0python\hardware_diag.py" %*
        if errorlevel 1 set "FINAL_RC=%ERRORLEVEL%"
    ) else (
        echo [-] Error: No se encontro "%~dp0python\hardware_diag.py"
        set "FINAL_RC=2"
    )
) else (
    echo [!] Python no detectado en PATH.
)

echo.
where node.exe >nul 2>nul
if %ERRORLEVEL% equ 0 (
    if exist "%~dp0node\diagnose_node_env.js" (
        rem Si se pasa --export-json, solo hardware_diag.py escribe en esa ruta para no sobrescribirla.
        node.exe "%~dp0node\diagnose_node_env.js"
        if errorlevel 1 if "%FINAL_RC%"=="0" set "FINAL_RC=%ERRORLEVEL%"
    ) else (
        echo [-] Error: No se encontro "%~dp0node\diagnose_node_env.js"
        if "%FINAL_RC%"=="0" set "FINAL_RC=2"
    )
) else (
    echo [!] Node.js no detectado en PATH.
)

echo.
if "%~1"=="" (
    if not defined TECNICOPC_NO_PAUSE pause
)
exit /b %FINAL_RC%
