@echo off
setlocal EnableExtensions DisableDelayedExpansion
set "TECNICOPC_ACTION=DiskCheckReadOnly"
@"%~dp0_run-toolkit.bat" %*
