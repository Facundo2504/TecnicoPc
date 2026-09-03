@echo off
setlocal EnableExtensions DisableDelayedExpansion
rem __APPDIR__ es una variable dinamica de cmd.exe que apunta a System32.
rem Se limpia cualquier valor heredado para no confiar en SystemRoot ni PATH.
set "__APPDIR__="
for %%I in ("%__APPDIR__%..") do set "CANONICAL_WINDOWS=%%~fI"
set "SystemRoot=%CANONICAL_WINDOWS%"
set "windir=%CANONICAL_WINDOWS%"
for %%I in ("%CANONICAL_WINDOWS%") do set "SystemDrive=%%~dI"
set "ComSpec=%__APPDIR__%cmd.exe"
set "PATH=%__APPDIR__%;%CANONICAL_WINDOWS%;%__APPDIR__%Wbem;%__APPDIR__%WindowsPowerShell\v1.0"
set "SHOULD_PAUSE=0"
if "%~1"=="" set "SHOULD_PAUSE=1"
if defined TECNICOPC_NO_PAUSE set "SHOULD_PAUSE=0"
if not defined TECNICOPC_ACTION (
    echo [ERROR] No se especifico una accion del toolkit.
    set "RC=2"
    goto :finish
)
title TecnicoPc Support Toolkit - %TECNICOPC_ACTION%
set "TOOLKIT=%~dp0..\PowerShell\Invoke-SupportToolkit.ps1"
set "POWERSHELL=%__APPDIR__%WindowsPowerShell\v1.0\powershell.exe"
if not exist "%TOOLKIT%" (
    echo [ERROR] No se encontro el motor del toolkit: "%TOOLKIT%"
    set "RC=2"
    goto :finish
)
if not exist "%POWERSHELL%" (
    echo [ERROR] No se encontro Windows PowerShell 5.1.
    set "RC=2"
    goto :finish
)
rem ExecutionPolicy Bypass afecta solo este proceso y permite ejecutar el script local del toolkit.
"%POWERSHELL%" -NoLogo -NoProfile -ExecutionPolicy Bypass -File "%TOOLKIT%" -Action "%TECNICOPC_ACTION%" %*
set "RC=%ERRORLEVEL%"
:finish
if "%RC%"=="0" echo [OK] Accion completada. Revise el resumen de la sesion.
if "%RC%"=="2" echo [ERROR] Accion o requisito no disponible. Revise la evidencia.
if "%RC%"=="3" echo [INFO] Accion cancelada por el operador.
if "%RC%"=="4" echo [ADVERTENCIA] Resultado parcial o no concluyente. Revise outcomes y evidencia.
if "%RC%"=="5" echo [ERROR] La accion requiere elevacion de administrador.
if "%RC%"=="3010" echo [ADVERTENCIA] Se requiere reiniciar; la verificacion posterior sigue pendiente.
if not "%RC%"=="0" if not "%RC%"=="2" if not "%RC%"=="3" if not "%RC%"=="4" if not "%RC%"=="5" if not "%RC%"=="3010" echo [ERROR] La accion termino con codigo %RC%.
if "%SHOULD_PAUSE%"=="1" pause
endlocal & exit /b %RC%
