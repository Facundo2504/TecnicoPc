@echo off
setlocal EnableExtensions DisableDelayedExpansion
set "TECNICOPC_ACTION=DefenderScan"
@"%~dp0_run-toolkit.bat" %*
