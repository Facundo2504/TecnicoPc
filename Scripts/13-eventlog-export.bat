@echo off
setlocal EnableExtensions DisableDelayedExpansion
set "TECNICOPC_ACTION=EventLogExport"
@"%~dp0_run-toolkit.bat" %*
