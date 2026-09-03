@echo off
setlocal EnableExtensions DisableDelayedExpansion
set "TECNICOPC_ACTION=RamTest"
@"%~dp0_run-toolkit.bat" %*
