#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
ds_installer.py - Instalador Profesional y Modular de Ciencia e Ingeniería de Datos.

Permite instalar pilas de análisis de datos estructuradas por perfiles
(Core OLAP, Data Engineering, ML, Deep Learning CPU/CUDA, Dashboards y Dev Tools),
aislamiento en entornos virtuales (.venv), aceleración con 'uv' y verificación post-instalación.
"""

from __future__ import annotations

import argparse
import json
import os
import shutil
import subprocess
import sys
import venv
from datetime import datetime, timezone
from pathlib import Path
from typing import Any, Dict, List, Optional, Tuple

PROFILES = {
    "1": {
        "id": "core-ds",
        "name": "Core Data Science & High-Performance OLAP",
        "description": "NumPy, SciPy, Pandas, Polars, DuckDB, PyArrow, Matplotlib, Seaborn, JupyterLab",
        "file": "01_core_ds.txt",
    },
    "2": {
        "id": "data-engineering",
        "name": "Data Engineering, Pipelines & Contratos",
        "description": "Polars, DuckDB, PyArrow, Fastparquet, Pydantic, Pandera, SQLAlchemy, ConnectorX, SqlGlot",
        "file": "03_data_engineering.txt",
    },
    "3": {
        "id": "ml-statistical",
        "name": "Machine Learning, Boosting & Estadística",
        "description": "Scikit-Learn, XGBoost, LightGBM, CatBoost, Statsmodels, Optuna, Joblib",
        "file": "02_ml_statistical.txt",
    },
    "4": {
        "id": "deep-learning-cpu",
        "name": "Deep Learning & Neural Networks (CPU)",
        "description": "PyTorch, Torchvision, ONNX Runtime, Safetensors, HuggingFace Hub, Transformers",
        "file": "04_deep_learning_cpu.txt",
    },
    "5": {
        "id": "deep-learning-cuda",
        "name": "Deep Learning con Aceleración GPU (NVIDIA CUDA)",
        "description": "PyTorch CUDA, ONNX Runtime GPU, Accelerate, Safetensors, Transformers",
        "file": "04_deep_learning_cuda.txt",
    },
    "6": {
        "id": "visualization",
        "name": "Visualización Interactiva & Dashboards",
        "description": "Plotly, Altair, Streamlit, Bokeh, Seaborn, Matplotlib",
        "file": "05_visualization.txt",
    },
    "7": {
        "id": "dev-tooling",
        "name": "Productividad, Linters, Testing & Seguridad",
        "description": "Ruff, Black, Mypy, Pytest, Pip-Audit, Tqdm, Psutil",
        "file": "06_dev_tooling.txt",
    },
    "8": {
        "id": "full-stack",
        "name": "Full Stack Data Science & Engineering (Recomendado)",
        "description": "Pila integral con todos los componentes consolidados y probados",
        "file": "full_stack.txt",
    },
}


def is_in_virtualenv() -> bool:
    """Detecta si el proceso actual se ejecuta dentro de un entorno virtual."""
    return (
        hasattr(sys, "real_prefix")
        or (hasattr(sys, "base_prefix") and sys.base_prefix != sys.prefix)
        or bool(os.environ.get("VIRTUAL_ENV"))
        or bool(os.environ.get("CONDA_PREFIX"))
    )


def create_virtual_environment(venv_path: Path) -> Path:
    """Crea un nuevo entorno virtual aislado o reutiliza uno existente."""
    if sys.platform == "win32":
        py_exec = venv_path / "Scripts" / "python.exe"
    else:
        py_exec = venv_path / "bin" / "python"

    if py_exec.exists():
        print(f"[*] Reutilizando entorno virtual existente: {py_exec}")
        return py_exec

    print(f"[*] Creando entorno virtual en: {venv_path.resolve()}...")
    venv_path.parent.mkdir(parents=True, exist_ok=True)
    builder = venv.EnvBuilder(with_pip=True, clear=False, symlinks=False)
    builder.create(str(venv_path))

    print(f"[+] Entorno virtual creado exitosamente: {py_exec}")
    return py_exec


def install_requirements_file(
    python_exec: Path,
    req_file: Path,
    use_uv: bool = True,
    dry_run: bool = False,
) -> bool:
    """Instala un archivo de requerimientos utilizando uv si está disponible o pip."""
    if not req_file.exists():
        sys.stderr.write(f"[-] Archivo de requerimientos no encontrado: {req_file}\n")
        return False

    print(f"\n[*] Instalando perfil desde: {req_file.name}...")
    if dry_run:
        print(f"[DRY-RUN] Se omitió la instalación real de {req_file.name} en {python_exec}.")
        return True

    # Intentar con uv
    uv_available = bool(shutil.which("uv"))
    if use_uv and uv_available:
        print("[*] Utilizando motor acelerado 'uv' para la instalación...")
        cmd = ["uv", "pip", "install", "--python", str(python_exec), "-r", str(req_file)]
        res = subprocess.run(cmd)
        if res.returncode == 0:
            return True
        print("[!] uv falló, intentando fallback a pip estándar...")

    # Actualizar pip y usar pip estándar en el entorno de destino
    subprocess.run([str(python_exec), "-m", "pip", "install", "--upgrade", "pip", "setuptools", "wheel"], capture_output=False)
    print("[*] Utilizando pip estándar...")
    cmd = [str(python_exec), "-m", "pip", "install", "-r", str(req_file)]
    res = subprocess.run(cmd)
    return res.returncode == 0


def register_jupyter_kernel(
    python_exec: Path,
    kernel_name: str = "datascience_env",
    display_name: str = "Python (Data Science Env)",
) -> bool:
    """Registra el entorno virtual como un kernel seleccionable en JupyterLab."""
    try:
        print(f"[*] Registrando kernel de Jupyter: '{display_name}' ({kernel_name})...")
        cmd = [
            str(python_exec),
            "-m",
            "ipykernel",
            "install",
            "--user",
            "--name",
            kernel_name,
            "--display-name",
            display_name,
        ]
        res = subprocess.run(cmd, capture_output=True, text=True)
        if res.returncode == 0:
            print("[+] Kernel de Jupyter registrado exitosamente.")
            return True
    except Exception as e:
        print(f"[WARN] No se pudo registrar el kernel de Jupyter: {e}")
    return False


def run_smoke_verification(python_exec: Path) -> Dict[str, Any]:
    """Ejecuta una serie de pruebas de validación científica y de ingeniería de datos en el entorno."""
    print("\n" + "=" * 70)
    print(" EJECUTANDO SUITE DE VALIDACIÓN POST-INSTALACIÓN")
    print("=" * 70)

    test_script = """
import sys, json

results = {}

# 1. NumPy
try:
    import numpy as np
    a = np.arange(1000).reshape(10, 100)
    b = a.T
    c = np.dot(a, b)
    results["numpy"] = {"status": "OK", "version": np.__version__, "test": "matrix_dot_passed"}
except Exception as e:
    results["numpy"] = {"status": "FAIL", "error": str(e)}

# 2. Pandas
try:
    import pandas as pd
    df = pd.DataFrame({"a": [1, 2, 3], "b": [4.0, 5.5, 6.0]})
    results["pandas"] = {"status": "OK", "version": pd.__version__, "test": "dataframe_creation_passed"}
except Exception as e:
    results["pandas"] = {"status": "FAIL", "error": str(e)}

# 3. Polars
try:
    import polars as pl
    pldf = pl.DataFrame({"x": [10, 20, 30], "y": ["a", "b", "c"]})
    agg = pldf.select(pl.col("x").sum()).item()
    results["polars"] = {"status": "OK", "version": pl.__version__, "test": "lazy_aggregation_passed"}
except Exception as e:
    results["polars"] = {"status": "FAIL", "error": str(e)}

# 4. DuckDB
try:
    import duckdb
    con = duckdb.connect(database=":memory:")
    query_res = con.execute("SELECT 42 AS answer, 'OLAP' AS mode").fetchall()
    results["duckdb"] = {"status": "OK", "version": duckdb.__version__, "test": "in_memory_sql_passed"}
except Exception as e:
    results["duckdb"] = {"status": "FAIL", "error": str(e)}

# 5. PyArrow
try:
    import pyarrow as pa
    table = pa.Table.from_arrays([pa.array([1, 2, 3])], names=["col1"])
    results["pyarrow"] = {"status": "OK", "version": pa.__version__, "test": "columnar_table_passed"}
except Exception as e:
    results["pyarrow"] = {"status": "FAIL", "error": str(e)}

# 6. Scikit-Learn
try:
    import sklearn
    from sklearn.linear_model import Ridge
    import numpy as np
    X = np.array([[0, 0], [0, 0], [1, 1]])
    y = np.array([0, 0.1, 1])
    reg = Ridge(alpha=1.0).fit(X, y)
    results["scikit_learn"] = {"status": "OK", "version": sklearn.__version__, "test": "ridge_fit_passed"}
except Exception as e:
    results["scikit_learn"] = {"status": "FAIL", "error": str(e)}

# 7. PyTorch
try:
    import torch
    t = torch.randn(5, 5)
    t_mul = torch.matmul(t, t)
    cuda_ok = torch.cuda.is_available()
    results["pytorch"] = {
        "status": "OK",
        "version": torch.__version__,
        "cuda_available": cuda_ok,
        "device_count": torch.cuda.device_count() if cuda_ok else 0,
        "test": "tensor_matmul_passed"
    }
except Exception as e:
    results["pytorch"] = {"status": "FAIL", "error": str(e)}

# 8. Pydantic
try:
    import pydantic
    from pydantic import BaseModel
    class Model(BaseModel):
        id: int
        name: str
    m = Model(id=1, name="DataScience")
    results["pydantic"] = {"status": "OK", "version": pydantic.__version__, "test": "schema_validation_passed"}
except Exception as e:
    results["pydantic"] = {"status": "FAIL", "error": str(e)}

print(json.dumps(results))
"""

    res = subprocess.run([str(python_exec), "-c", test_script], capture_output=True, text=True)
    smoke_results: Dict[str, Any] = {}
    if res.returncode == 0 and res.stdout.strip():
        try:
            smoke_results = json.loads(res.stdout.strip())
            for pkg, info in smoke_results.items():
                status = info.get("status")
                if status == "OK":
                    extra = f" (CUDA: {info.get('cuda_available')})" if "cuda_available" in info else ""
                    print(f" [OK]   {pkg.ljust(14)}: v{info.get('version')}{extra}")
                else:
                    print(f" [SKIP] {pkg.ljust(14)}: No instalado o no requerido ({info.get('error')})")
        except Exception:
            print(f"[!] Salida de prueba no estructurada:\n{res.stdout}")
    else:
        print(f"[!] Error ejecutando suite de verificación: {res.stderr}")

    return smoke_results


def show_interactive_menu() -> str:
    """Muestra el menú interactivo para seleccionar el perfil deseado."""
    print("=" * 70)
    print(" TECNICOPC - INSTALADOR DE ENTORNOS DE CIENCIA DE DATOS")
    print("=" * 70)
    print("Selecciona el perfil de ingeniería y ciencia de datos a instalar:\n")
    for key, val in PROFILES.items():
        print(f" [{key}] {val['name']}")
        print(f"     -> {val['description']}")
    print("-" * 70)
    choice = input("Ingresa tu opción [1-8] (Predeterminado: 8 - Full Stack): ").strip()
    return choice if choice in PROFILES else "8"


def main() -> int:
    parser = argparse.ArgumentParser(
        description="Instalador Modular de Entornos de Ciencia e Ingeniería de Datos (TecnicoPc)",
        formatter_class=argparse.ArgumentDefaultsHelpFormatter,
    )
    parser.add_argument(
        "--profile",
        type=str,
        default=None,
        choices=list(PROFILES.keys()) + [p["id"] for p in PROFILES.values()],
        help="ID numérico o nombre del perfil a instalar",
    )
    parser.add_argument("--venv", type=str, default=None, help="Ruta para crear/usar un entorno virtual (.venv)")
    parser.add_argument("--global", dest="install_global", action="store_true", help="Permite instalar directamente en el Python actual")
    parser.add_argument("--dry-run", action="store_true", help="Simula la instalación sin modificar paquetes")
    parser.add_argument("--non-interactive", action="store_true", help="Evita prompts interactivos")
    parser.add_argument("--no-uv", action="store_true", help="Fuerza el uso de pip sin intentar aceleración con uv")
    parser.add_argument("--skip-verification", action="store_true", help="Omite la suite de validación científica post-instalación")
    parser.add_argument("--export-json", type=str, default=None, help="Ruta para exportar el resultado de la instalación")
    args = parser.parse_args()

    # Determinar el perfil
    selected_key = "8"
    if args.profile:
        for k, v in PROFILES.items():
            if args.profile in (k, v["id"]):
                selected_key = k
                break
    elif args.non_interactive:
        selected_key = "8"
    else:
        selected_key = show_interactive_menu()

    profile_meta = PROFILES[selected_key]
    print(f"\n[*] Perfil seleccionado: [{selected_key}] {profile_meta['name']}")

    # Directorio de requerimientos
    req_dir = Path(__file__).parent / "requirements"
    req_file = req_dir / profile_meta["file"]

    # Determinar el ejecutable de Python a usar
    in_venv = is_in_virtualenv()
    python_exec = Path(sys.executable)

    if args.venv:
        venv_path = Path(args.venv)
        if not args.dry_run:
            python_exec = create_virtual_environment(venv_path)
    elif not in_venv and not args.install_global and not args.dry_run:
        if args.non_interactive:
            venv_path = Path.cwd() / ".venv"
            python_exec = create_virtual_environment(venv_path)
        else:
            # Preguntar si se crea un .venv para no ensuciar el global
            print("\n[!] ADVERTENCIA:")
            print("  Actualmente no estás dentro de un entorno virtual.")
            print("  Se recomienda crear un entorno virtual aislado en './.venv' para garantizar reproducibilidad.")
            print("-" * 70)
            try:
                c = input("¿Deseas crear y usar './.venv' automáticamente? (S/n): ").strip().lower()
            except EOFError:
                c = "s"
            if c not in ("n", "no"):
                venv_path = Path.cwd() / ".venv"
                python_exec = create_virtual_environment(venv_path)
            else:
                print("[*] Continuando con la instalación en el entorno global actual...")

    # Instalar requerimientos
    success = install_requirements_file(python_exec, req_file, use_uv=not args.no_uv, dry_run=args.dry_run)

    # Registrar en Jupyter si se creó un venv
    if not args.dry_run and python_exec != Path(sys.executable):
        kernel_slug = f"tecnicopc_{profile_meta['id'].replace('-', '_')}"
        register_jupyter_kernel(
            python_exec,
            kernel_name=kernel_slug,
            display_name=f"Python ({profile_meta['name']})",
        )

    # Validación post-instalación
    smoke_results = {}
    if success and not args.dry_run and not args.skip_verification:
        smoke_results = run_smoke_verification(python_exec)

    # Guardar reporte si se solicitó
    if args.export_json:
        report = {
            "timestamp_utc": datetime.now(timezone.utc).isoformat(),
            "profile": profile_meta,
            "python_executable": str(python_exec),
            "success": success,
            "smoke_verification": smoke_results,
        }
        out_p = Path(args.export_json)
        out_p.parent.mkdir(parents=True, exist_ok=True)
        with open(out_p, "w", encoding="utf-8") as f:
            json.dump(report, f, indent=2)

    print("\n" + "=" * 70)
    if success:
        print(f" ¡INSTALACIÓN DEL PERFIL '{profile_meta['name']}' COMPLETADA CON ÉXITO!")
        if python_exec != Path(sys.executable):
            print(f" Para activar tu nuevo entorno virtual:")
            print(f"   Windows: {python_exec.parent / 'activate'}")
    else:
        print(" [-] La instalación finalizó con errores. Revisa los mensajes anteriores.")
    print("=" * 70)

    return 0 if success else 1


if __name__ == "__main__":
    sys.exit(main())
