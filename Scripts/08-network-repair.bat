@echo off
setlocal EnableExtensions DisableDelayedExpansion
rem Resolver System32 mediante la variable dinamica de cmd.exe, despues de
rem descartar cualquier valor __APPDIR__ heredado por el proceso llamador.
set "__APPDIR__="
for %%I in ("%__APPDIR__%..") do set "CANONICAL_WINDOWS=%%~fI"
set "SystemRoot=%CANONICAL_WINDOWS%"
set "windir=%CANONICAL_WINDOWS%"
for %%I in ("%CANONICAL_WINDOWS%") do set "SystemDrive=%%~dI"
set "ComSpec=%__APPDIR__%cmd.exe"
set "PATH=%__APPDIR__%;%CANONICAL_WINDOWS%;%__APPDIR__%Wbem;%__APPDIR__%WindowsPowerShell\v1.0"

rem Lanzador seguro para Repair-NetworkStack.ps1.
rem -ExecutionPolicy Bypass se aplica SOLO a este proceso de powershell.exe y permite
rem ejecutar el archivo local aun cuando la politica de usuario bloquee scripts.
rem No cambia la politica persistente del equipo.

set "PS_SCRIPT=%~dp0..\PowerShell\Repair-NetworkStack.ps1"
set "POWERSHELL_EXE=%__APPDIR__%WindowsPowerShell\v1.0\powershell.exe"
set "EXIT_CODE=30"
set "SHOULD_PAUSE=0"

rem La invocacion sin argumentos es el flujo interactivo (incluye doble clic) y pausa.
rem Las invocaciones con modo explicito son aptas para consola/automatizacion y no pausan.
if "%~1"=="" set "SHOULD_PAUSE=1"
if /I "%TECNICOPC_NO_PAUSE%"=="1" set "SHOULD_PAUSE=0"
if /I "%~1"=="-NoPause" set "SHOULD_PAUSE=0"

if not exist "%POWERSHELL_EXE%" (
    echo [ERROR] No se encontro Windows PowerShell.
    echo Este kit requiere Windows PowerShell 5.1 de Windows 10/11.
    set "EXIT_CODE=30"
    goto :finish
)

if not exist "%PS_SCRIPT%" (
    echo [ERROR] No se encontro el script:
    echo         "%PS_SCRIPT%"
    set "EXIT_CODE=30"
    goto :finish
)

rem Sin argumentos, el acceso directo conserva la intencion historica: reparacion
rem interactiva segura. Para automatizar, usar -DiagnoseOnly o -NonInteractive.
if "%~1"=="" goto :run_default
if /I "%~1"=="-NoPause" if "%~2"=="" goto :run_default_no_pause

"%POWERSHELL_EXE%" -NoLogo -NoProfile -ExecutionPolicy Bypass -File "%PS_SCRIPT%" %*
goto :capture_exit

:run_default
"%POWERSHELL_EXE%" -NoLogo -NoProfile -ExecutionPolicy Bypass -File "%PS_SCRIPT%" -Repair
goto :capture_exit

:run_default_no_pause
"%POWERSHELL_EXE%" -NoLogo -NoProfile -ExecutionPolicy Bypass -File "%PS_SCRIPT%" -Repair -NoPause

:capture_exit
set "RAW_EXIT_CODE=%ERRORLEVEL%"
set "EXIT_CODE=30"
for %%C in (0 10 20 21 22 23 30) do if "%%C"=="%RAW_EXIT_CODE%" set "EXIT_CODE=%%C"
if not "%RAW_EXIT_CODE%"=="%EXIT_CODE%" echo [ERROR] PowerShell devolvio un codigo fuera del contrato: %RAW_EXIT_CODE%. Se normaliza a 30.

:finish
echo.
echo Codigo de salida: %EXIT_CODE%
if "%SHOULD_PAUSE%"=="1" (
    echo Presiona una tecla para cerrar...
    pause >nul
)

endlocal & exit /b %EXIT_CODE%
