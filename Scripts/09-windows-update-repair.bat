@echo off
call "%~dp000-admin-check.bat"

echo Deteniendo servicios de Windows Update...
net stop wuauserv
net stop bits
net stop cryptsvc

echo Renombrando carpetas de cache...
ren C:\Windows\SoftwareDistribution SoftwareDistribution.old
ren C:\Windows\System32\catroot2 catroot2.old

echo Reiniciando servicios...
net start wuauserv
net start bits
net start cryptsvc

echo Reparacion basica de Windows Update completada.
pause