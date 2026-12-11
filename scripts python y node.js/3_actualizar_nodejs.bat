@echo off
setlocal EnableExtensions DisableDelayedExpansion
chcp 65001 >nul

rem ==============================================================================
rem TecnicoPc - Verificador y Actualizador de Node.js y Entorno JS/TS
rem ==============================================================================

where node.exe >nul 2>nul
if %ERRORLEVEL% neq 0 (
    echo [!] Node.js no parece estar instalado o no esta en el PATH del sistema.
    echo [*] Intentando instalar la ultima version oficial mediante Winget...
    where winget.exe >nul 2>nul
    if %ERRORLEVEL% equ 0 (
        winget.exe install OpenJS.NodeJS -e --accept-package-agreements --accept-source-agreements
        set "EXIT_CODE=%ERRORLEVEL%"
        if not "%EXIT_CODE%"=="0" (
            echo [-] Winget finalizo con codigo %EXIT_CODE%.
            if "%~1"=="" if not defined TECNICOPC_NO_PAUSE pause
            exit /b %EXIT_CODE%
        )
        echo [+] Node.js instalado. Reinicie la terminal para actualizar PATH y volver a ejecutar este script.
        if "%~1"=="" if not defined TECNICOPC_NO_PAUSE pause
        exit /b 0
    ) else (
        echo [-] Winget no disponible. Por favor instale Node.js manualmente desde https://nodejs.org/
        if "%~1"=="" if not defined TECNICOPC_NO_PAUSE pause
        exit /b 1
    )
)

set "NODE_SCRIPT=%~dp0node\manage_node_env.js"
if not exist "%NODE_SCRIPT%" (
    echo [-] Error: No se encontro el script de gestion de Node: %NODE_SCRIPT%
    if "%~1"=="" pause
    exit /b 2
)

rem Si se invoca sin argumentos, ejecutar de forma interactiva
if "%~1"=="" (
    node.exe "%NODE_SCRIPT%"
    set "EXIT_CODE=%ERRORLEVEL%"
    echo.
    if not defined TECNICOPC_NO_PAUSE pause
    exit /b %EXIT_CODE%
)

rem Si se invoca con argumentos, delegar parametros sin pausar
node.exe "%NODE_SCRIPT%" %*
exit /b %ERRORLEVEL%
