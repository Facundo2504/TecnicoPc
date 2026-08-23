@echo off
setlocal EnableExtensions DisableDelayedExpansion
set "TECNICOPC_ACTION=SystemInfo"
@"%~dp0_run-toolkit.bat" %*
