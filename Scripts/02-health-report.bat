@echo off
setlocal EnableExtensions DisableDelayedExpansion
set "TECNICOPC_ACTION=HealthReport"
@"%~dp0_run-toolkit.bat" %*
