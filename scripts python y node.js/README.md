# TecnicoPc — Suite Profesional de Ingeniería y Ciencia de Datos (Python & Node.js)

Herramientas avanzadas de grado industrial para la gestión, optimización, diagnóstico, benchmarking e instalación de entornos analíticos de alto rendimiento en **Python** y **Node.js**.

---

## Índice de Scripts Ejecutables

| Script Ejecutable | Función Principal | Motor Subyacente | Modos de Uso |
|---|---|---|---|
| **`1_actualizar_paquetes.bat`** | Verificación y actualización atómica y segura de paquetes Python. | `python/env_manager.py` | Doble clic (interactivo), `--dry-run`, `--audit`, `--check`, `--clean-cache`. |
| **`2_instalar_ciencia_datos.bat`** | Instalador modular por perfiles con soporte para aceleración SIMD/CUDA, venv y validación. | `python/ds_installer.py` | Doble clic (menú interactivo), `--profile [1-8]`, `--venv [path]`, `--global`. |
| **`3_actualizar_nodejs.bat`** | Verificador de versión Node.js, auto-actualización vía Winget, configuración de Corepack/PNPM y auditoría. | `node/manage_node_env.js` | Doble clic (auto-update), `--check`, `--audit-only`. |
| **`4_diagnostico_entorno.bat`** | Diagnóstico unificado de Hardware (CPU AVX, RAM, GPU CUDA, BLAS/LAPACK, V8 Heap). | `hardware_diag.py` & `diagnose_node_env.js` | Doble clic, exportación JSON con `--export-json`. |
| **`5_benchmark_rendimiento.bat`** | Suite de micro-benchmarks comparativos (Polars vs DuckDB vs Pandas vs NumPy y Node TypedArrays). | `benchmark_engine.py` & `benchmark_node_data.js` | Doble clic, `--quick`, `--full`. |
| **`powershell/Invoke-DataScienceToolkit.ps1`** | Módulo de automatización y orquestación para pipelines CI/CD y administración Windows. | PowerShell 5.1 | `-Action [Diagnose\|UpdatePython\|InstallDataScience\|UpdateNode\|Benchmark\|DockerCheck\|DockerSetup\|All]`. |

---

## 1. Verificador y Actualizador de Paquetes Python (`1_actualizar_paquetes.bat`)

A diferencia de los scripts tradicionales que iteran ciegamente sobre `pip freeze` (lo que rompe árboles de dependencias y mezcla paquetes transitivos), este módulo utiliza un **grafo de dependencias atómico**:

- **Aceleración con `uv`**: Detecta automáticamente si el motor ultra-rápido en Rust `uv` está instalado para acelerar las operaciones hasta 100x; en caso contrario, utiliza `pip` con resolución segura.
- **Auditoría CVE Integrada**: Permite escanear paquetes en busca de vulnerabilidades de seguridad conocidas mediante `pip-audit`.
- **Protección de Entornos**: Identifica si se ejecuta en un entorno virtual (`.venv` / Conda) o en el Python global del sistema, solicitando confirmación o flags explícitos para evitar contaminar el sistema operativo.

### Comandos de Ejemplo:
```bat
rem Comprobar paquetes desactualizados sin modificar nada
1_actualizar_paquetes.bat --check

rem Simular la actualizacion (dry-run)
1_actualizar_paquetes.bat --dry-run

rem Ejecutar auditoria de seguridad de vulnerabilidades
1_actualizar_paquetes.bat --audit

rem Exportar un lockfile reproducible
1_actualizar_paquetes.bat --export-lock "requirements.lock.txt"
```

---

## 2. Instalador de Entornos de Ciencia de Datos (`2_instalar_ciencia_datos.bat`)

Permite instalar pilas de análisis de datos estructuradas y probadas para evitar conflictos de versiones:

### Perfiles Disponibles:
1. **`core-ds`**: NumPy, SciPy, Pandas, Polars, DuckDB, PyArrow, Matplotlib, Seaborn, JupyterLab, IPyKernel, Rich.
2. **`data-engineering`**: Polars, DuckDB, PyArrow, Fastparquet, Pydantic, Pandera, SQLAlchemy, ConnectorX, SqlGlot, FsSpec, OpenPyXL.
3. **`ml-statistical`**: Scikit-Learn, XGBoost, LightGBM, CatBoost, Statsmodels, Optuna, Joblib, Imbalanced-Learn.
4. **`deep-learning-cpu`**: PyTorch, Torchvision, ONNX Runtime, Safetensors, HuggingFace Hub, Transformers, Timm.
5. **`deep-learning-cuda`**: PyTorch CUDA (con índices oficiales de NVIDIA), ONNX Runtime GPU, Accelerate, Safetensors.
6. **`visualization`**: Plotly, Altair, Streamlit, Bokeh, Seaborn, Matplotlib.
7. **`dev-tooling`**: Ruff, Black, Mypy, Pytest, Pip-Audit, Tqdm, Psutil.
8. **`full-stack`**: Pila integral completa con todos los componentes consolidados.

### Aislamiento en Entorno Virtual Automático:
Al ejecutar el script, si no estás dentro de un entorno virtual, te ofrecerá crear automáticamente un entorno en `./.venv` e **instalar y registrar el kernel en JupyterLab** para que aparezca en el menú de notebooks sin configuración adicional.

### Comandos de Ejemplo:
```bat
rem Instalacion interactiva (muestra menu)
2_instalar_ciencia_datos.bat

rem Instalacion directa del perfil Data Engineering en un venv especifico
2_instalar_ciencia_datos.bat --profile data-engineering --venv "C:\envs\de_env"

rem Instalacion del perfil Full Stack en el Python actual
2_instalar_ciencia_datos.bat --profile full-stack --global
```

---

## 3. Verificador y Actualizador de Node.js (`3_actualizar_nodejs.bat`)

Monitorea la versión activa de Node.js contra el registro oficial de lanzamientos:

- **Comparación Inteligente**: Detecta si la versión local es LTS o Current.
- **Actualización Automática**: Ejecuta `winget upgrade OpenJS.NodeJS` de forma transparente.
- **Gestores Modernos**: Habilita `corepack` y comprueba la disponibilidad de `pnpm` para gestionar paquetes con almacenamiento optimizado por contenido.
- **Mantenimiento**: Ejecuta `npm cache verify` para corregir posibles corrupciones de caché en el disco.
- **Ecosistema de Datos JS**: Opcionalmente instala librerías como Apache Arrow JS, DuckDB Node, Arquero y Danfo.js ejecutando `node node/setup_node_datascience.js`.

### Comandos de Ejemplo:
```bat
rem Verificacion y actualizacion automatica
3_actualizar_nodejs.bat

rem Solo comprobar version sin modificar el sistema
3_actualizar_nodejs.bat --check

rem Solo ejecutar auditoria y comprobacion de paquetes globales
3_actualizar_nodejs.bat --audit-only
```

---

## 4. Diagnóstico de Hardware y Configuración de Hilos (`4_diagnostico_entorno.bat`)

Para maximizar el rendimiento de librerías como NumPy, Polars, DuckDB y PyTorch, el script analiza la topología de la CPU y memoria RAM para recomendar la configuración óptima de variables de entorno:

- **Instrucciones SIMD**: AVX, AVX2, AVX-512.
- **Regla de Hilos**: Limita `OMP_NUM_THREADS` y `MKL_NUM_THREADS` a los núcleos físicos reales de la máquina para evitar la contención de caché L1/L2/L3 (thread thrashing), mientras asigna todos los núcleos lógicos a motores multihilo basados en chunks como `POLARS_MAX_THREADS` y `DUCKDB_MAX_THREADS`.
- **Memoria V8**: Configura `NODE_OPTIONS=--max-old-space-size=8192` para permitir a Node.js procesar datasets masivos en RAM sin desbordar el heap predeterminado de 1.4 GB.

---

## 5. Suite de Benchmarking (`5_benchmark_rendimiento.bat`)

Mide el throughput y la latencia real en tu máquina procesando millones de registros sintéticos:

- **NumPy**: Rendimiento GFLOPS en multiplicación matricial GEMM y throughput SIMD en millones de elementos/segundo.
- **Polars vs DuckDB vs Pandas**: Comparativa en tiempo real de ingesta, filtrado con predicados, agregaciones GroupBy y ordenamiento.
- **Node.js V8**: Throughput de procesamiento Map-Reduce, buffers binarios `TypedArray` y serialización de flujos JSON.

---

## Automatización en PowerShell (`Invoke-DataScienceToolkit.ps1`)

Para administradores de sistemas e integración continua:

```powershell
# Diagnostico completo exportando reporte JSON
.\powershell\Invoke-DataScienceToolkit.ps1 -Action Diagnose -ExportJson "..\logs\ds-diagnostic.json"

# Actualizar paquetes con simulacion
.\powershell\Invoke-DataScienceToolkit.ps1 -Action UpdatePython -DryRun

# Instalar perfil de Data Engineering
.\powershell\Invoke-DataScienceToolkit.ps1 -Action InstallDataScience -Profile data-engineering -VenvPath ".\.venv"

# Ejecutar suite de benchmarks
.\powershell\Invoke-DataScienceToolkit.ps1 -Action Benchmark
```

---

## Estructura del Módulo

```
scripts python y node.js/
├── 1_actualizar_paquetes.bat         # Launcher: Actualizador de paquetes Python
├── 2_instalar_ciencia_datos.bat     # Launcher: Instalador modular Data Science
├── 3_actualizar_nodejs.bat          # Launcher: Actualizador de Node.js
├── 4_diagnostico_entorno.bat        # Launcher: Diagnóstico unificado
├── 5_benchmark_rendimiento.bat      # Launcher: Suite de benchmark
├── README.md                        # Esta documentación
├── python/                          # Motor Python de Ciencia de Datos
│   ├── env_manager.py               # Gestor inteligente de dependencias y CVEs
│   ├── ds_installer.py              # Instalador modular con perfiles y validación
│   ├── hardware_diag.py             # Diagnóstico de CPU AVX, GPU CUDA, RAM y BLAS
│   ├── benchmark_engine.py          # Benchmark comparativo Polars/DuckDB/Pandas/NumPy
│   ├── requirements/                # Archivos de requerimientos modulares
│   │   ├── 01_core_ds.txt
│   │   ├── 02_ml_statistical.txt
│   │   ├── 03_data_engineering.txt
│   │   ├── 04_deep_learning_cpu.txt
│   │   ├── 04_deep_learning_cuda.txt
│   │   ├── 05_visualization.txt
│   │   ├── 06_dev_tooling.txt
│   │   └── full_stack.txt
│   └── tests/                       # Suite de pruebas unitarias Python
│       ├── test_hardware_diag.py
│       ├── test_env_manager.py
│       ├── test_ds_installer.py
│       └── test_benchmark_engine.py
├── node/                            # Motor Node.js de Ciencia de Datos
│   ├── package.json                 # Configuración de paquete Node
│   ├── manage_node_env.js           # Verificación y actualización de Node.js
│   ├── setup_node_datascience.js    # Instalador de librerías analíticas JS
│   ├── diagnose_node_env.js         # Diagnóstico de memoria heap V8
│   ├── benchmark_node_data.js       # Benchmark de streams y TypedArrays
│   └── tests/                       # Suite de pruebas unitarias Node.js
│       └── test_node_scripts.test.js
└── powershell/                      # Automatización PowerShell
    └── Invoke-DataScienceToolkit.ps1
```
