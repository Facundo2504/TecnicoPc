@echo off
setlocal EnableExtensions DisableDelayedExpansion
set "__APPDIR__="
for %%I in ("%__APPDIR__%..") do set "CANONICAL_WINDOWS=%%~fI"
set "SystemRoot=%CANONICAL_WINDOWS%"
set "windir=%CANONICAL_WINDOWS%"
for %%I in ("%CANONICAL_WINDOWS%") do set "SystemDrive=%%~dI"
"%__APPDIR__%fltmc.exe" >nul 2>&1
if errorlevel 1 (
    echo [ERROR] Se requieren privilegios de administrador.
    endlocal & exit /b 5
)
endlocal & exit /b 0
