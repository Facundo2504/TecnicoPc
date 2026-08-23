@echo off
setlocal EnableExtensions DisableDelayedExpansion
set "TECNICOPC_ACTION=DiskRepairScheduled"
@"%~dp0_run-toolkit.bat" %*
