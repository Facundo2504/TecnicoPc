@echo off
setlocal EnableExtensions DisableDelayedExpansion
chcp 65001 >nul

rem ==============================================================================
rem TecnicoPc - Verificador y Actualizador de Paquetes Python
rem ==============================================================================

where python.exe >nul 2>nul
if %ERRORLEVEL% neq 0 (
    echo [-] Error: Python no se encuentra instalado en este equipo o no esta en el PATH.
    echo     Descargue e instale Python desde https://www.python.org/
    if "%~1"=="" pause
    exit /b 1
)

set "PYTHON_SCRIPT=%~dp0python\env_manager.py"
if not exist "%PYTHON_SCRIPT%" (
    echo [-] Error: No se encontro el script de gestion: %PYTHON_SCRIPT%
    if "%~1"=="" pause
    exit /b 2
)

rem Si se invoca sin argumentos, ejecutar de forma interactiva respetando la proteccion global
if "%~1"=="" (
    python.exe "%PYTHON_SCRIPT%"
    set "EXIT_CODE=%ERRORLEVEL%"
    echo.
    if not defined TECNICOPC_NO_PAUSE pause
    exit /b %EXIT_CODE%
)

rem Si se invoca con argumentos, pasar parametros sin pausar
python.exe "%PYTHON_SCRIPT%" %*
exit /b %ERRORLEVEL%
