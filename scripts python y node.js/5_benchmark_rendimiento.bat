@echo off
setlocal DisableDelayedExpansion
chcp 65001 >nul

rem ==============================================================================
rem TecnicoPc - Suite de Benchmark de Rendimiento (Python & Node.js)
rem ==============================================================================

where python.exe >nul 2>nul
if %ERRORLEVEL% equ 0 (
    python.exe "%~dp0python\benchmark_engine.py" %*
) else (
    echo [!] Python no detectado en PATH.
)

echo.
where node.exe >nul 2>nul
if %ERRORLEVEL% equ 0 (
    node.exe "%~dp0node\benchmark_node_data.js"
) else (
    echo [!] Node.js no detectado en PATH.
)

echo.
if "%~1"=="" (
    if not defined TECNICOPC_NO_PAUSE pause
)
exit /b 0
