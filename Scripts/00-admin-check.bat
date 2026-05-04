@echo off
net session >nul 2>&1
if %errorlevel% neq 0 (
    echo Este script necesita ejecutarse como administrador.
    echo Clic derecho ^> Ejecutar como administrador.
    pause
    exit /b
)