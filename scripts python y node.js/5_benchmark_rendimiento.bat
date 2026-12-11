@echo off
setlocal EnableExtensions DisableDelayedExpansion
chcp 65001 >nul

rem ==============================================================================
rem TecnicoPc - Suite de Benchmark de Rendimiento (Python & Node.js)
rem ==============================================================================

set "FINAL_RC=0"

where python.exe >nul 2>nul
if %ERRORLEVEL% equ 0 (
    if exist "%~dp0python\benchmark_engine.py" (
        python.exe "%~dp0python\benchmark_engine.py" %*
        if errorlevel 1 set "FINAL_RC=%ERRORLEVEL%"
    ) else (
        echo [-] Error: No se encontro "%~dp0python\benchmark_engine.py"
        set "FINAL_RC=2"
    )
) else (
    echo [!] Python no detectado en PATH.
)

echo.
where node.exe >nul 2>nul
if %ERRORLEVEL% equ 0 (
    if exist "%~dp0node\benchmark_node_data.js" (
        node.exe "%~dp0node\benchmark_node_data.js" %*
        if errorlevel 1 if "%FINAL_RC%"=="0" set "FINAL_RC=%ERRORLEVEL%"
    ) else (
        echo [-] Error: No se encontro "%~dp0node\benchmark_node_data.js"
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
