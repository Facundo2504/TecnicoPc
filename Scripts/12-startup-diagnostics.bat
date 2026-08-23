@echo off
setlocal EnableExtensions DisableDelayedExpansion
set "TECNICOPC_ACTION=StartupDiagnostics"
@"%~dp0_run-toolkit.bat" %*
