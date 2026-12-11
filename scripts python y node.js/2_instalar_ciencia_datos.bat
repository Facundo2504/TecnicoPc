@echo off
setlocal EnableExtensions DisableDelayedExpansion
chcp 65001 >nul

rem ==============================================================================
rem TecnicoPc - Instalador Modular de Entornos de Ciencia e Ingenieria de Datos
rem ==============================================================================

where python.exe >nul 2>nul
if %ERRORLEVEL% neq 0 (
    echo [-] Error: Python no se encuentra instalado en este equipo o no esta en el PATH.
    echo     Descargue e instale Python desde https://www.python.org/
    if "%~1"=="" pause
    exit /b 1
)

set "INSTALLER_SCRIPT=%~dp0python\ds_installer.py"
if not exist "%INSTALLER_SCRIPT%" (
    echo [-] Error: No se encontro el instalador de ciencia de datos: %INSTALLER_SCRIPT%
    if "%~1"=="" pause
    exit /b 2
)

rem Si se invoca sin argumentos, ejecutar el instalador interactivo
if "%~1"=="" (
    python.exe "%INSTALLER_SCRIPT%"
    set "EXIT_CODE=%ERRORLEVEL%"
    echo.
    if not defined TECNICOPC_NO_PAUSE pause
    exit /b %EXIT_CODE%
)

rem Si se invoca con argumentos, delegar parametros sin pausar
python.exe "%INSTALLER_SCRIPT%" %*
exit /b %ERRORLEVEL%
