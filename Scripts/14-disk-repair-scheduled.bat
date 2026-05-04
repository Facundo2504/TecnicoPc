@echo off
call "%~dp000-admin-check.bat"

echo ADVERTENCIA:
echo Este proceso puede tardar mucho tiempo.
echo En discos danados fisicamente puede aumentar el estres del disco.
echo Si hay ruidos, congelamientos graves o errores SMART, respalda datos primero.
echo.

choice /c SN /m "Deseas programar CHKDSK C: /f /r para el proximo reinicio?"
if errorlevel 2 exit /b

echo S|chkdsk C: /f /r

echo CHKDSK fue programado.
echo Reinicia el equipo para iniciar el chequeo.
pause