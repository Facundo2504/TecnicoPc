# TecnicoPc
# PC Repair Toolkit

Conjunto de scripts para diagnóstico y reparación básica de equipos Windows.

## Uso

Ejecutar los scripts como administrador.

Orden recomendado:

1. `01-system-info.bat`
2. `03-disk-check-readonly.bat`
3. `04-sfc-verify.bat`
4. `05-dism-scan.bat`
5. `07-dism-restorehealth.bat`
6. `06-sfc-repair.bat`
7. `10-defender-scan.bat`
8. Reiniciar

## Advertencia

Estos scripts están diseñados para diagnóstico y reparación segura.
No reemplazan una revisión técnica presencial si existe daño físico, fallas eléctricas, disco con ruidos, sobrecalentamiento severo o pérdida de datos.

## Niveles de riesgo

- Bajo: diagnóstico o reparación reversible.
- Medio: puede cambiar configuración del sistema.
- Alto: riesgo de pérdida de datos o fallo de arranque.

## Requisitos

- Windows 10 / Windows 11
- Ejecutar como administrador
- Conexión a internet recomendada para DISM y Windows Update
