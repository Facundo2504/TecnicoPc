# TecnicoPc — Guía Práctica de Decisión Operativa
## Cuándo y Cómo Utilizar Cada Comando del Toolkit y la Suite de Ciencia de Datos

---

## 1. Árbol de Decisión Rápido por Síntoma

### A. Lentitud o inestabilidad general del equipo
1. **Paso 1**: Ejecutar `Scripts\01-system-info.bat` para conocer hardware, SO y estado inicial.
2. **Paso 2**: Ejecutar `Scripts\02-health-report.bat` para verificar espacio en disco, reinicios pendientes y eventos de error recientes.
3. **Paso 3**: Ejecutar `Scripts\03-disk-check-readonly.bat` para descartar corrupción lógica de volumen sin estrés.
4. **Paso 4**: Ejecutar `Scripts\12-startup-diagnostics.bat` para auditar procesos en segundo plano y programas de inicio.
5. **Paso 5 (Opcional)**: `Scripts\10-defender-scan.bat` si se sospecha de malware o actividad anómala.

### B. Sin Internet, cortes, lentitud de red o fallas de resolución DNS
1. **Paso 1 (No invasivo)**: `Scripts\08-network-repair.bat -DiagnoseOnly`
   - Diagnostica por capas: Enlace físico -> DHCP/IP -> Gateway -> DNS -> Salida Internet -> HTTPS -> Nombre.
2. **Paso 2 (Aislar interfaz si hay varias)**: `Scripts\08-network-repair.bat -DiagnoseOnly -InterfaceAlias "Wi-Fi"`
3. **Paso 3 (Reparación conservadora)**: `Scripts\08-network-repair.bat -Repair`
   - Aplica únicamente la intervención requerida según la capa que falló (renovación DHCP, flush DNS, etc.).
   - *Nota*: Si la sesión es remota (RDP/SSH), las acciones disruptivas se bloquean por seguridad.

### C. Errores del sistema operativo, DLLs corruptas o tras un corte de energía
1. **Paso 1 (Diagnóstico)**: `Scripts\04-sfc-verify.bat` y `Scripts\05-dism-scan.bat`.
2. **Paso 2 (Reparación orientada a evidencia)**:
   - Si DISM reporta `Repairable`: `Scripts\07-dism-restorehealth.bat`.
   - Luego, si SFC reporta `Repairable`: `Scripts\06-sfc-repair.bat`.
   - Si se requiere un flujo integral seguro de una sola pasada: `Scripts\99-full-safe-repair.bat`.
   - *Nota*: Si el script devuelve el código `3010`, es obligatorio reiniciar el equipo para consolidar los cambios.

### D. Windows Update no descarga, da error o se queda congelado
1. **Paso 1**: Recolectar evidencia con `Scripts\01-system-info.bat` y `Scripts\13-eventlog-export.bat`.
2. **Paso 2**: Ejecutar `Scripts\09-windows-update-repair.bat`.
   - Realiza un reseteo transaccional de servicios (`wuauserv`, `bits`, `cryptsvc`), limpia cachés `SoftwareDistribution` y `catroot2` preservando backups con rollback automático ante errores.

### E. Pantallazos azules (BSOD) o sospecha de hardware / memoria
1. **Paso 1**: Recolectar logs nativos con `Scripts\13-eventlog-export.bat` (preservar minidumps).
2. **Paso 2**: Ejecutar `Scripts\15-ram-test-launcher.bat` para coordinar el Diagnóstico de Memoria de Windows en el próximo reinicio.
3. **Paso 3**: Si hay sospecha en el disco y se cuenta con respaldo: `Scripts\14-disk-repair-scheduled.bat`.

### F. Paquetes Python desactualizados, conflictos de dependencias o auditoría CVE
1. **Para solo comprobar sin modificar**: `scripts python y node.js\1_actualizar_paquetes.bat --check`
2. **Para simular la actualización (dry-run)**: `scripts python y node.js\1_actualizar_paquetes.bat --dry-run`
3. **Para auditar vulnerabilidades de seguridad**: `scripts python y node.js\1_actualizar_paquetes.bat --audit`
4. **Para actualizar todos los paquetes de forma atómica y segura**: Doble clic en `1_actualizar_paquetes.bat`.

### G. Montar o aprovisionar un entorno de Ciencia de Datos / ML / Deep Learning
1. **Modo interactivo**: Doble clic en `scripts python y node.js\2_instalar_ciencia_datos.bat`.
2. **Elegir perfil según la necesidad**:
   - `core-ds` (1): Análisis tabular, JupyterLab, Polars, DuckDB, Pandas.
   - `data-engineering` (2): Pipelines, Parquet, validación con Pydantic/Pandera, SQL.
   - `ml-statistical` (3): Scikit-Learn, XGBoost, LightGBM, CatBoost, Optuna.
   - `deep-learning-cpu` (4) / `deep-learning-cuda` (5): PyTorch, HuggingFace, ONNX.
   - `full-stack` (8): Entorno completo integral.
3. **Creación automática de entorno virtual**: Acepta la creación de `./.venv` para registrar el kernel automáticamente en Jupyter sin contaminar el Python global.

### H. Mantenimiento, actualización y optimización de Node.js
1. **Para verificar y actualizar Node.js + Corepack + PNPM**: Doble clic en `scripts python y node.js\3_actualizar_nodejs.bat`.
2. **Para diagnosticar memoria heap V8 y optimizar hilos**: `scripts python y node.js\4_diagnostico_entorno.bat`.
3. **Para medir velocidad de procesamiento**: `scripts python y node.js\5_benchmark_rendimiento.bat`.

---

## 2. Matriz de Scripts de Soporte Windows (`Scripts/`)

| Script | Propósito Principal | Cuándo Utilizar | Elevación UAC | Impacto / Riesgo |
|---|---|---|:---:|:---:|
| `01-system-info.bat` | Inventario completo de hardware, SO y red | Al iniciar cualquier sesión de soporte para documentar el estado. | No | Bajo (Lectura) |
| `02-health-report.bat` | Chequeo de espacio, reinicio pendiente y eventos | Para una evaluación rápida de salud general del sistema. | No | Bajo (Lectura) |
| `03-disk-check-readonly.bat` | Comprobación lógica del volumen sin reparación | Sospecha de errores de filesystem sin someter el disco a estrés. | Sí | Bajo (Lectura) |
| `04-sfc-verify.bat` | Verificación de integridad de archivos de sistema | Sospecha de archivos DLL o componentes corruptos. | Sí | Bajo (Lectura) |
| `05-dism-scan.bat` | Escaneo del almacén de componentes de Windows | Antes de cualquier reparación con DISM. | Sí | Bajo (Lectura) |
| `06-sfc-repair.bat` | Reparación de archivos protegidos con SFC | Solo cuando `04-sfc-verify` arrojó `Repairable`. | Sí | Medio (Modificación) |
| `07-dism-restorehealth.bat` | Reparación de la imagen de Windows con DISM | Solo cuando `05-dism-scan` arrojó `Repairable`. | Sí | Medio (Modificación) |
| `08-network-repair.bat` | Diagnóstico y reparación escalonada de red | Lentitud, desconexiones, DNS degradado o fallas DHCP. | Para reparar | Variable por acción |
| `09-windows-update-repair.bat` | Mantenimiento transaccional de Windows Update | Errores persistentes al descargar o instalar actualizaciones. | Sí | Medio (Disruptiva) |
| `10-defender-scan.bat` | Análisis exhaustivo con Microsoft Defender | Sospecha de infección, troyanos o scripts maliciosos. | Sí | Bajo (Escaneo) |
| `11-temp-clean-safe.bat` | Limpieza no elevada de temporales antiguos (>24h) | Liberar espacio en perfil de usuario sin tocar archivos del SO. | **No** | Bajo (Conservador) |
| `12-startup-diagnostics.bat` | Inventario de arranque, servicios y procesos | Arranque lento, sobrecarga de RAM o procesos desconocidos. | No | Bajo (Lectura) |
| `13-eventlog-export.bat` | Exportación de eventos de Sistema y Aplicación a EVTX | Análisis forense o diagnóstico de cuelgues/crashes. | Sí | Bajo (Lectura) |
| `14-disk-repair-scheduled.bat` | Agendamiento de Autochk en el próximo reinicio | Tras confirmar backup y persistir errores lógicos de disco. | Sí | Medio (Avanzada) |
| `15-ram-test-launcher.bat` | Lanzador del Diagnóstico de Memoria de Windows | Pantallazos azules con stop codes de memoria (`MEMORY_MANAGEMENT`). | No | Medio (Requiere reinicio) |
| `99-full-safe-repair.bat` | Flujo secuencial seguro de diagnóstico y reparación | Mantenimiento profundo garantizando evidencia previa por paso. | Sí | Medio (Secuencial) |

---

## 3. Matriz de la Suite de Ciencia e Ingeniería de Datos (`scripts python y node.js/`)

| Script / Herramienta | Parámetros Clave | Escenario de Uso Recomendado |
|---|---|---|
| **`1_actualizar_paquetes.bat`** | `--check`<br>`--dry-run`<br>`--audit`<br>`--allow-global`<br>`--export-lock [file]` | Mantenimiento periódico de librerías Python; previene roturas de dependencias y detecta CVEs de seguridad. |
| **`2_instalar_ciencia_datos.bat`** | `--profile [1-8]`<br>`--venv [path]`<br>`--global`<br>`--no-uv`<br>`--skip-verification` | Setup rápido de nuevas estaciones de trabajo para Data Science, Data Engineering, ML o Deep Learning. |
| **`3_actualizar_nodejs.bat`** | `--check`<br>`--audit-only` | Mantenimiento del runtime Node.js, activación de Corepack/PNPM y verificación de caché para desarrollo JS/TS. |
| **`4_diagnostico_entorno.bat`** | `--export-json [file]` | Evaluación de capacidades de aceleración por hardware (AVX2, CUDA, VRAM, RAM) y optimización de hilos OpenMP/MKL. |
| **`5_benchmark_rendimiento.bat`** | `--quick`<br>`--full`<br>`--rows [N]` | Medición y comparación de rendimiento real de procesamiento analítico (Polars vs DuckDB vs Pandas vs NumPy y Node.js). |
| **`Invoke-DataScienceToolkit.ps1`** | `-Action [Diagnose\|UpdatePython\|InstallDataScience\|UpdateNode\|Benchmark\|All]` | Integración en tareas programadas de Windows, scripts de provisioning o pipelines CI/CD. |

---

## 4. Códigos de Retorno del Toolkit

- `0`: Operación completada con evidencia técnica favorable.
- `1`: Falló al menos una operación requerida.
- `2`: Parámetro, acción o requisito no disponible.
- `3`: Operación cancelada por el operador (incluye rechazar UAC).
- `4`: Resultado parcial o evidencia que requiere otra intervención.
- `5`: Requiere elevación administrativa.
- `10`: Red operativa pero con degradación detectada.
- `20`: Falla de red no resuelta.
- `23`: Reparación exitosa con verificación pendiente tras reiniciar.
- `3010`: Operación exitosa que requiere reinicio obligatorio para efectivizarse.
