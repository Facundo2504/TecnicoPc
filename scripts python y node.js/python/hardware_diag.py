#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
hardware_diag.py - Diagnóstico de Hardware y Aceleración para Ciencia de Datos.

Analiza CPU (SIMD/AVX), memoria RAM, aceleración GPU (NVIDIA CUDA / DirectML),
librerías matemáticas (BLAS/LAPACK) y recomienda variables de entorno para
optimizar el rendimiento en cargas analíticas masivas (NumPy, Polars, DuckDB, PyTorch).
"""

from __future__ import annotations

import argparse
import contextlib
import ctypes
import io
import json
import os
import platform
import shutil
import subprocess
import sys
from datetime import datetime, timezone
from pathlib import Path
from typing import Any, Dict, List, Optional


class MEMORYSTATUSEX(ctypes.Structure):
    _fields_ = [
        ("dwLength", ctypes.c_ulong),
        ("dwMemoryLoad", ctypes.c_ulong),
        ("ullTotalPhys", ctypes.c_ulonglong),
        ("ullAvailPhys", ctypes.c_ulonglong),
        ("ullTotalPageFile", ctypes.c_ulonglong),
        ("ullAvailPageFile", ctypes.c_ulonglong),
        ("ullTotalVirtual", ctypes.c_ulonglong),
        ("ullAvailVirtual", ctypes.c_ulonglong),
        ("ullAvailExtendedVirtual", ctypes.c_ulonglong),
    ]


def get_memory_info() -> Dict[str, Any]:
    """Obtiene información detallada de memoria RAM física y virtual en Windows."""
    if sys.platform == "win32":
        try:
            stat = MEMORYSTATUSEX()
            stat.dwLength = ctypes.sizeof(MEMORYSTATUSEX)
            if ctypes.windll.kernel32.GlobalMemoryStatusEx(ctypes.byref(stat)):
                total_gb = stat.ullTotalPhys / (1024 ** 3)
                avail_gb = stat.ullAvailPhys / (1024 ** 3)
                used_gb = total_gb - avail_gb
                return {
                    "total_bytes": stat.ullTotalPhys,
                    "total_gb": round(total_gb, 2),
                    "available_gb": round(avail_gb, 2),
                    "used_gb": round(used_gb, 2),
                    "memory_load_percent": stat.dwMemoryLoad,
                    "pagefile_total_gb": round(stat.ullTotalPageFile / (1024 ** 3), 2),
                    "pagefile_avail_gb": round(stat.ullAvailPageFile / (1024 ** 3), 2),
                }
        except Exception:
            pass

    # Fallback genérico
    return {
        "total_gb": 0.0,
        "available_gb": 0.0,
        "used_gb": 0.0,
        "memory_load_percent": 0,
    }


def detect_cpu_features() -> Dict[str, Any]:
    """Detecta características de la CPU: núcleos, frecuencia e instrucciones SIMD (AVX, AVX2, AVX512)."""
    logical_cores = os.cpu_count() or 1
    cpu_info: Dict[str, Any] = {
        "processor_name": platform.processor() or "Unknown",
        "architecture": platform.machine(),
        "logical_cores": logical_cores,
        "physical_cores": max(1, logical_cores // 2) if logical_cores > 1 else 1,
        "avx_supported": False,
        "avx2_supported": False,
        "avx512_supported": False,
    }

    # Consulta en Windows mediante PowerShell CIM para obtener nombre del modelo exacto y cores físicos
    if sys.platform == "win32":
        try:
            cmd = [
                "powershell.exe",
                "-NoProfile",
                "-ExecutionPolicy",
                "Bypass",
                "-Command",
                "Get-CimInstance Win32_Processor | Select-Object -First 1 Name, NumberOfCores, NumberOfLogicalProcessors | ConvertTo-Json",
            ]
            proc = subprocess.run(cmd, capture_output=True, text=True, timeout=5)
            if proc.returncode == 0 and proc.stdout.strip():
                data = json.loads(proc.stdout)
                if isinstance(data, dict):
                    raw_name = data.get("Name")
                    if isinstance(raw_name, str) and raw_name.strip():
                        cpu_info["processor_name"] = raw_name.strip()
                    cpu_info["physical_cores"] = data.get("NumberOfCores", cpu_info["physical_cores"]) or cpu_info["physical_cores"]
                    cpu_info["logical_cores"] = data.get("NumberOfLogicalProcessors", cpu_info["logical_cores"]) or cpu_info["logical_cores"]
        except Exception:
            pass

    # Comprobación de instrucciones vectoriales SIMD
    # En arquitecturas x86_64 modernas de Windows, podemos verificar extensiones
    try:
        if cpu_info["architecture"] in ("AMD64", "x86_64", "x86"):
            # Comprobación de banderas mediante introspección de ctypes o heurística segura
            # Windows API IsProcessorFeaturePresent
            # PF_AVX_INSTRUCTIONS_AVAILABLE = 17
            # PF_AVX2_INSTRUCTIONS_AVAILABLE = 40
            # PF_AVX512F_INSTRUCTIONS_AVAILABLE = 49
            if sys.platform == "win32":
                k32 = ctypes.windll.kernel32
                if hasattr(k32, "IsProcessorFeaturePresent"):
                    cpu_info["avx_supported"] = bool(k32.IsProcessorFeaturePresent(17))
                    cpu_info["avx2_supported"] = bool(k32.IsProcessorFeaturePresent(40))
                    # 49 está disponible a partir de Windows 10 build 1709+
                    try:
                        cpu_info["avx512_supported"] = bool(k32.IsProcessorFeaturePresent(49))
                    except Exception:
                        cpu_info["avx512_supported"] = False
    except Exception:
        pass

    return cpu_info


def detect_gpu_acceleration() -> Dict[str, Any]:
    """Detecta GPU NVIDIA (CUDA, drivers, VRAM) y aceleradores DirectML."""
    gpu_data: Dict[str, Any] = {
        "nvidia_gpu_detected": False,
        "cuda_available": False,
        "devices": [],
        "driver_version": None,
        "cuda_runtime_version": None,
        "directml_supported": sys.platform == "win32",
    }

    # Intento 1: Detección vía nvidia-smi CLI
    nvidia_smi_exe = shutil.which("nvidia-smi")
    if not nvidia_smi_exe and sys.platform == "win32":
        for candidate in (
            Path(os.environ.get("SystemRoot", r"C:\Windows")) / "System32" / "nvidia-smi.exe",
            Path(os.environ.get("ProgramFiles", r"C:\Program Files")) / "NVIDIA Corporation" / "NVSMI" / "nvidia-smi.exe",
        ):
            if candidate.exists():
                nvidia_smi_exe = str(candidate)
                break

    if nvidia_smi_exe:
        try:
            query_cmd = [
                nvidia_smi_exe,
                "--query-gpu=name,memory.total,memory.free,memory.used,driver_version,pstate,temperature.gpu",
                "--format=csv,noheader,nounits",
            ]
            res = subprocess.run(query_cmd, capture_output=True, text=True, timeout=5)
            if res.returncode == 0 and res.stdout.strip():
                lines = [line.strip() for line in res.stdout.strip().splitlines() if line.strip()]
                gpu_data["nvidia_gpu_detected"] = True
                for idx, line in enumerate(lines):
                    parts = [p.strip() for p in line.split(",")]
                    if len(parts) >= 5:
                        gpu_data["devices"].append({
                            "index": idx,
                            "name": parts[0],
                            "total_vram_mb": float(parts[1]),
                            "free_vram_mb": float(parts[2]),
                            "used_vram_mb": float(parts[3]),
                            "driver_version": parts[4],
                            "pstate": parts[5] if len(parts) > 5 else "N/A",
                            "temperature_c": float(parts[6]) if len(parts) > 6 and parts[6].replace(".", "", 1).isdigit() else None,
                        })
                        if not gpu_data["driver_version"]:
                            gpu_data["driver_version"] = parts[4]
        except (FileNotFoundError, subprocess.SubprocessError, Exception):
            pass

    # Intento 2: Detección vía PyTorch si ya está instalado en el entorno
    try:
        import torch  # type: ignore
        if hasattr(torch, "cuda") and torch.cuda.is_available():
            gpu_data["cuda_available"] = True
            gpu_data["cuda_runtime_version"] = torch.version.cuda
            if not gpu_data["devices"]:
                for i in range(torch.cuda.device_count()):
                    prop = torch.cuda.get_device_properties(i)
                    gpu_data["devices"].append({
                        "index": i,
                        "name": prop.name,
                        "total_vram_mb": round(prop.total_memory / (1024 ** 2), 2),
                        "compute_capability": f"{prop.major}.{prop.minor}",
                    })
    except ImportError:
        pass
    except Exception:
        pass

    return gpu_data


def detect_blas_lapack() -> Dict[str, Any]:
    """Inspecciona librerías matemáticas de bajo nivel (BLAS/LAPACK) y variables de entorno activas."""
    blas_info: Dict[str, Any] = {
        "numpy_installed": False,
        "numpy_version": None,
        "blas_library": "Unknown",
        "openmp_threads_env": os.environ.get("OMP_NUM_THREADS"),
        "mkl_threads_env": os.environ.get("MKL_NUM_THREADS"),
        "openblas_threads_env": os.environ.get("OPENBLAS_NUM_THREADS"),
        "numexpr_threads_env": os.environ.get("NUMEXPR_MAX_THREADS"),
        "polars_threads_env": os.environ.get("POLARS_MAX_THREADS"),
    }

    try:
        import numpy as np  # type: ignore
        blas_info["numpy_installed"] = True
        blas_info["numpy_version"] = np.__version__

        # Introspección de configuración BLAS sin contaminar stdout
        config_dict = getattr(np, "__config__", None)
        if config_dict:
            config_str = ""
            show_fn = getattr(config_dict, "show", None)
            if callable(show_fn):
                try:
                    config_obj = show_fn(mode="dicts")
                    config_str = json.dumps(config_obj, default=str)
                except TypeError:
                    buf = io.StringIO()
                    with contextlib.redirect_stdout(buf):
                        ret = show_fn()
                    config_str = buf.getvalue() or (str(ret) if ret is not None else "")
            if not config_str:
                config_str = str(config_dict)
            if "mkl" in config_str.lower():
                blas_info["blas_library"] = "Intel MKL"
            elif "openblas" in config_str.lower():
                blas_info["blas_library"] = "OpenBLAS"
            elif "blis" in config_str.lower():
                blas_info["blas_library"] = "BLIS"
            elif "accelerate" in config_str.lower():
                blas_info["blas_library"] = "Apple Accelerate"
            else:
                blas_info["blas_library"] = "Standard / Netlib BLAS"
    except ImportError:
        pass
    except Exception:
        pass

    return blas_info


def calculate_optimal_environment(cpu: Dict[str, Any], mem: Dict[str, Any]) -> Dict[str, str]:
    """
    Calcula la configuración óptima de variables de entorno para evitar
    sobre-suscripción de hilos (thread thrashing) en cargas de ingeniería y ciencia de datos.
    """
    physical_cores = max(1, cpu.get("physical_cores", 1))
    logical_cores = max(1, cpu.get("logical_cores", 1))

    # Regla de ingeniería: Para BLAS matricial (OpenBLAS/MKL), el rendimiento óptimo
    # se logra limitando los hilos a núcleos físicos para evitar contención de caché L1/L2/L3.
    blas_threads = str(physical_cores)

    # Para motores de consulta y DataFrames como Polars/DuckDB, se aprovechan todos los cores lógicos.
    engine_threads = str(logical_cores)

    return {
        "OMP_NUM_THREADS": blas_threads,
        "MKL_NUM_THREADS": blas_threads,
        "OPENBLAS_NUM_THREADS": blas_threads,
        "VECLIB_MAXIMUM_THREADS": blas_threads,
        "NUMEXPR_MAX_THREADS": blas_threads,
        "POLARS_MAX_THREADS": engine_threads,
        "DUCKDB_MAX_THREADS": engine_threads,
        "PYTHONUNBUFFERED": "1",
        "PYTHONUTF8": "1",
    }


def run_full_diagnostic() -> Dict[str, Any]:
    """Ejecuta el diagnóstico completo y consolida la telemetría."""
    mem = get_memory_info()
    cpu = detect_cpu_features()
    gpu = detect_gpu_acceleration()
    blas = detect_blas_lapack()
    optimal_env = calculate_optimal_environment(cpu, mem)

    in_venv = (
        hasattr(sys, "real_prefix")
        or (hasattr(sys, "base_prefix") and sys.base_prefix != sys.prefix)
        or bool(os.environ.get("VIRTUAL_ENV"))
    )

    return {
        "timestamp_utc": datetime.now(timezone.utc).isoformat(),
        "platform": {
            "os_name": platform.system(),
            "os_release": platform.release(),
            "os_version": platform.version(),
            "python_version": platform.python_version(),
            "python_executable": sys.executable,
            "in_virtual_environment": in_venv,
            "virtual_env_path": os.environ.get("VIRTUAL_ENV", sys.prefix if in_venv else None),
        },
        "cpu": cpu,
        "memory": mem,
        "gpu": gpu,
        "blas_lapack": blas,
        "optimal_environment_variables": optimal_env,
    }


def print_formatted_report(data: Dict[str, Any]) -> None:
    """Imprime un reporte estructurado y profesional en la consola."""
    print("=" * 70)
    print(" TECNICOPC - DIAGNÓSTICO DE HARDWARE Y ENTORNO DE CIENCIA DE DATOS")
    print("=" * 70)

    plat = data["platform"]
    print(f"[*] Sistema Operativo: {plat['os_name']} {plat['os_release']} (Build {plat['os_version']})")
    print(f"[*] Intérprete Python: {plat['python_version']} ({plat['python_executable']})")
    print(f"[*] Entorno Virtual:   {'Activo (' + str(plat['virtual_env_path']) + ')' if plat['in_virtual_environment'] else 'No activo (Entorno Global / Sistema)'}")

    print("\n--- [1] RECURSOS DE PROCESADOR (CPU & SIMD) ---")
    cpu = data["cpu"]
    print(f" • Modelo:           {cpu['processor_name']}")
    print(f" • Arquitectura:     {cpu['architecture']}")
    print(f" • Núcleos Físicos:  {cpu['physical_cores']}")
    print(f" • Hilos Lógicos:    {cpu['logical_cores']}")
    print(f" • Soporte AVX:      {'Sí' if cpu['avx_supported'] else 'No'}")
    print(f" • Soporte AVX2:     {'Sí (Aceleración vectorial habilitada)' if cpu['avx2_supported'] else 'No'}")
    print(f" • Soporte AVX-512:  {'Sí (Instrucciones ultra-vectorizadas)' if cpu['avx512_supported'] else 'No'}")

    print("\n--- [2] MEMORIA RAM & PAGINACIÓN ---")
    mem = data["memory"]
    print(f" • Memoria Total:    {mem['total_gb']} GB")
    print(f" • Memoria Usada:    {mem['used_gb']} GB ({mem['memory_load_percent']}%)")
    print(f" • Memoria Libre:    {mem['available_gb']} GB")
    if mem.get("pagefile_total_gb"):
        print(f" • Archivo de Paginación: {mem['pagefile_avail_gb']} GB libres de {mem['pagefile_total_gb']} GB")

    print("\n--- [3] ACELERACIÓN POR HARDWARE (GPU / CUDA / DIRECTML) ---")
    gpu = data["gpu"]
    if gpu["nvidia_gpu_detected"] and gpu["devices"]:
        print(" • GPU NVIDIA: Detectada")
        for dev in gpu["devices"]:
            print(f"   -> [{dev['index']}] {dev['name']}")
            print(f"      VRAM Total: {dev.get('total_vram_mb', 0)} MB | Libre: {dev.get('free_vram_mb', 0)} MB")
            if dev.get("driver_version"):
                print(f"      Driver: {dev['driver_version']}")
    else:
        print(" • GPU NVIDIA: No detectada o sin drivers propietarios activos.")

    print(f" • CUDA Runtime:     {'Disponible (' + str(gpu['cuda_runtime_version']) + ')' if gpu['cuda_available'] else 'No disponible vía PyTorch en este entorno'}")
    print(f" • Soporte DirectML: {'Sí (Aceleración en GPUs AMD/Intel/NVIDIA bajo Windows)' if gpu['directml_supported'] else 'No'}")

    print("\n--- [4] LIBRERÍAS MATEMÁTICAS & BLAS/LAPACK ---")
    blas = data["blas_lapack"]
    print(f" • NumPy Instalado:  {'Sí (v' + str(blas['numpy_version']) + ')' if blas['numpy_installed'] else 'No instalado'}")
    print(f" • Motor BLAS:       {blas['blas_library']}")

    print("\n--- [5] RECOMENDACIÓN DE CONFIGURACIÓN DE HILOS (DATA SCIENCE) ---")
    opt = data["optimal_environment_variables"]
    for k, v in opt.items():
        print(f" • set {k}={v}")

    print("\n" + "=" * 70)


def main() -> int:
    parser = argparse.ArgumentParser(
        description="Diagnóstico de Hardware y Aceleración para Ciencia de Datos (TecnicoPc)",
        formatter_class=argparse.ArgumentDefaultsHelpFormatter,
    )
    parser.add_argument("--export-json", type=str, default=None, help="Ruta de archivo para guardar el reporte JSON")
    parser.add_argument("--quiet", action="store_true", help="Suprime la salida visual formateada")
    args = parser.parse_args()

    try:
        report = run_full_diagnostic()

        if not args.quiet:
            print_formatted_report(report)

        if args.export_json:
            out_path = Path(args.export_json)
            out_path.parent.mkdir(parents=True, exist_ok=True)
            with open(out_path, "w", encoding="utf-8") as f:
                json.dump(report, f, indent=2, ensure_ascii=False)
            if not args.quiet:
                print(f"[+] Reporte exportado exitosamente a: {out_path.resolve()}")

        return 0
    except Exception as e:
        sys.stderr.write(f"[-] Error durante el diagnóstico de hardware: {e}\n")
        return 1


if __name__ == "__main__":
    sys.exit(main())
