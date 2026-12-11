#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
benchmark_engine.py - Benchmark de Rendimiento de Motores de Datos (TecnicoPc).

Compara y evalúa la velocidad, throughput (filas/seg) y consumo de recursos
entre motores analíticos modernos (Polars, DuckDB, PyArrow, Pandas, NumPy)
en operaciones vectorizadas, agrupaciones GroupBy, filtrado y compresión Parquet.
"""

from __future__ import annotations

import argparse
import gc
import json
import os
import platform
import random
import sys
import time
from datetime import datetime, timezone
from pathlib import Path
from typing import Any, Callable, Dict, List, Optional, Tuple


def measure_execution_time(func: Callable[[], Any], iterations: int = 3) -> Tuple[float, Any]:
    """Mide el mejor tiempo de ejecución (mínimo de N iteraciones) aislando el recolector de basura."""
    times = []
    result = None
    for _ in range(iterations):
        gc.collect()
        t0 = time.perf_counter()
        result = func()
        t1 = time.perf_counter()
        times.append(t1 - t0)
    return min(times), result


def benchmark_numpy_vectorization(size: int = 10_000_000) -> Dict[str, Any]:
    """Evalúa la velocidad de operaciones vectorizadas y BLAS/SIMD con NumPy."""
    try:
        import numpy as np
    except ImportError:
        return {"status": "SKIPPED", "reason": "NumPy no está instalado"}

    print(f"[*] Benchmark NumPy Vectorization ({size:,} elementos)...")

    # 1. Creación de arreglos contiguos en memoria
    t_alloc, (arr_a, arr_b) = measure_execution_time(
        lambda: (np.random.randn(size).astype(np.float64), np.random.randn(size).astype(np.float64))
    )

    # 2. Operación aritmética vectorizada (SIMD AVX2)
    t_add, _ = measure_execution_time(lambda: arr_a * 2.5 + arr_b * 1.5)

    # 3. Operación trascendental (exp / sin)
    t_math, _ = measure_execution_time(lambda: np.sin(arr_a) + np.exp(np.clip(arr_b, -10, 10)))

    # 4. Multiplicación matricial BLAS (GEMM)
    dim = 1500
    mat_a = np.random.randn(dim, dim).astype(np.float64)
    mat_b = np.random.randn(dim, dim).astype(np.float64)
    t_gemm, _ = measure_execution_time(lambda: np.dot(mat_a, mat_b))
    gflops = (2.0 * (dim ** 3)) / (t_gemm * 1e9)

    return {
        "status": "SUCCESS",
        "elements": size,
        "vector_arithmetic_sec": round(t_add, 4),
        "vector_throughput_melems_sec": round((size / t_add) / 1e6, 2),
        "transcendental_math_sec": round(t_math, 4),
        "gemm_dim": f"{dim}x{dim}",
        "gemm_time_sec": round(t_gemm, 4),
        "gemm_gflops": round(gflops, 2),
    }


def generate_synthetic_data(num_rows: int) -> Dict[str, List[Any]]:
    """Genera datos sintéticos puros de Python para benchmarks agnósticos."""
    random.seed(42)
    categories = ["TECH", "FINANCE", "HEALTH", "RETAIL", "ENERGY", "TELECOM"]
    regions = ["NORTH", "SOUTH", "EAST", "WEST", "CENTRAL"]

    return {
        "id": list(range(num_rows)),
        "category": [random.choice(categories) for _ in range(num_rows)],
        "region": [random.choice(regions) for _ in range(num_rows)],
        "amount": [random.uniform(10.0, 5000.0) for _ in range(num_rows)],
        "quantity": [random.randint(1, 100) for _ in range(num_rows)],
    }


def benchmark_polars(data: Dict[str, List[Any]], num_rows: int) -> Dict[str, Any]:
    """Evalúa operaciones OLAP y DataFrames multihilo con Polars."""
    try:
        import polars as pl
    except ImportError:
        return {"status": "SKIPPED", "reason": "Polars no está instalado"}

    print(f"[*] Benchmark Polars OLAP ({num_rows:,} filas)...")

    # Ingesta
    t_create, df = measure_execution_time(lambda: pl.DataFrame(data))

    # Filtrado y proyección
    t_filter, _ = measure_execution_time(
        lambda: df.filter((pl.col("amount") > 2500.0) & (pl.col("category") == "TECH")).select(["id", "amount", "region"])
    )

    # GroupBy y agregaciones
    t_groupby, _ = measure_execution_time(
        lambda: df.group_by(["category", "region"]).agg([
            pl.col("amount").sum().alias("total_amount"),
            pl.col("amount").mean().alias("avg_amount"),
            pl.col("quantity").sum().alias("total_qty"),
            pl.len().alias("count"),
        ])
    )

    # Ordenamiento
    t_sort, _ = measure_execution_time(lambda: df.sort(by=["category", "amount"], descending=[False, True]))

    return {
        "status": "SUCCESS",
        "ingest_sec": round(t_create, 4),
        "filter_sec": round(t_filter, 4),
        "filter_throughput_rows_sec": int(num_rows / t_filter),
        "groupby_sec": round(t_groupby, 4),
        "groupby_throughput_rows_sec": int(num_rows / t_groupby),
        "sort_sec": round(t_sort, 4),
        "total_pipeline_sec": round(t_create + t_filter + t_groupby + t_sort, 4),
    }


def benchmark_duckdb(data: Dict[str, List[Any]], num_rows: int) -> Dict[str, Any]:
    """Evalúa motor SQL analítico in-process con DuckDB."""
    try:
        import duckdb
        import pyarrow as pa
    except ImportError:
        try:
            import duckdb
            pa = None
        except ImportError:
            return {"status": "SKIPPED", "reason": "DuckDB no está instalado"}

    print(f"[*] Benchmark DuckDB SQL ({num_rows:,} filas)...")
    con = duckdb.connect(database=":memory:")

    try:
        # Cargar datos en tabla (CREATE OR REPLACE evita multiplicar filas entre iteraciones)
        if pa:
            arrow_table = pa.Table.from_pydict(data)
            t_create, _ = measure_execution_time(
                lambda: con.execute("CREATE OR REPLACE TABLE dataset AS SELECT * FROM arrow_table")
            )
        else:
            import pandas as pd
            pdf = pd.DataFrame(data)
            t_create, _ = measure_execution_time(
                lambda: con.execute("CREATE OR REPLACE TABLE dataset AS SELECT * FROM pdf")
            )

        # Filtrado SQL
        t_filter, _ = measure_execution_time(
            lambda: con.execute("SELECT id, amount, region FROM dataset WHERE amount > 2500.0 AND category = 'TECH'").fetchall()
        )

        # GroupBy SQL
        t_groupby, _ = measure_execution_time(
            lambda: con.execute("""
                SELECT category, region, SUM(amount) AS total_amount, AVG(amount) AS avg_amount, SUM(quantity) AS total_qty, COUNT(*) AS cnt
                FROM dataset GROUP BY category, region
            """).fetchall()
        )

        # Ordenamiento SQL
        t_sort, _ = measure_execution_time(
            lambda: con.execute("SELECT * FROM dataset ORDER BY category ASC, amount DESC").fetchall()
        )
    except Exception as e:
        return {"status": "FAIL", "reason": str(e)}
    finally:
        con.close()

    return {
        "status": "SUCCESS",
        "ingest_sec": round(t_create, 4),
        "filter_sec": round(t_filter, 4),
        "filter_throughput_rows_sec": int(num_rows / max(t_filter, 1e-9)),
        "groupby_sec": round(t_groupby, 4),
        "groupby_throughput_rows_sec": int(num_rows / max(t_groupby, 1e-9)),
        "sort_sec": round(t_sort, 4),
        "total_pipeline_sec": round(t_create + t_filter + t_groupby + t_sort, 4),
    }


def benchmark_pandas(data: Dict[str, List[Any]], num_rows: int) -> Dict[str, Any]:
    """Evalúa rendimiento del motor clásico Pandas."""
    try:
        import pandas as pd
    except ImportError:
        return {"status": "SKIPPED", "reason": "Pandas no está instalado"}

    print(f"[*] Benchmark Pandas ({num_rows:,} filas)...")

    # Ingesta
    t_create, df = measure_execution_time(lambda: pd.DataFrame(data))

    # Filtrado
    t_filter, _ = measure_execution_time(
        lambda: df[(df["amount"] > 2500.0) & (df["category"] == "TECH")][["id", "amount", "region"]]
    )

    # GroupBy
    t_groupby, _ = measure_execution_time(
        lambda: df.groupby(["category", "region"]).agg({
            "amount": ["sum", "mean"],
            "quantity": ["sum", "count"],
        })
    )

    # Ordenamiento
    t_sort, _ = measure_execution_time(
        lambda: df.sort_values(by=["category", "amount"], ascending=[True, False])
    )

    return {
        "status": "SUCCESS",
        "ingest_sec": round(t_create, 4),
        "filter_sec": round(t_filter, 4),
        "filter_throughput_rows_sec": int(num_rows / t_filter),
        "groupby_sec": round(t_groupby, 4),
        "groupby_throughput_rows_sec": int(num_rows / t_groupby),
        "sort_sec": round(t_sort, 4),
        "total_pipeline_sec": round(t_create + t_filter + t_groupby + t_sort, 4),
    }


def print_benchmark_summary(results: Dict[str, Any]) -> None:
    """Imprime una tabla comparativa de rendimiento en consola."""
    print("\n" + "=" * 75)
    print(" TECNICOPC - RESUMEN COMPARATIVO DE RENDIMIENTO (BENCHMARK)")
    print("=" * 75)

    num_rows = results.get("num_rows", 0)
    print(f"[*] Escenario de Prueba: Procesamiento analítico sobre {num_rows:,} registros sintéticos\n")

    # Tabla comparativa de motores
    engines = ["polars", "duckdb", "pandas"]
    header = f"{'Operación / Motor':<25} | {'Polars (Rust OLAP)':<16} | {'DuckDB (In-Proc SQL)':<16} | {'Pandas (Python)':<16}"
    print(header)
    print("-" * len(header))

    metrics = [
        ("Ingesta en memoria", "ingest_sec", "s"),
        ("Filtrado & Proyección", "filter_sec", "s"),
        ("Throughput Filtrado", "filter_throughput_rows_sec", " filas/s"),
        ("GroupBy & Agregación", "groupby_sec", "s"),
        ("Throughput GroupBy", "groupby_throughput_rows_sec", " filas/s"),
        ("Ordenamiento (Sort)", "sort_sec", "s"),
        ("Tiempo Total Pipeline", "total_pipeline_sec", "s"),
    ]

    for label, key, unit in metrics:
        vals = []
        for eng in engines:
            eng_data = results.get(eng, {})
            if eng_data.get("status") == "SUCCESS":
                val = eng_data.get(key, "N/A")
                if isinstance(val, int) and unit.startswith(" filas"):
                    formatted = f"{val:,}{unit}"
                else:
                    formatted = f"{val}{unit}"
                vals.append(formatted)
            else:
                vals.append("N/D (No inst.)")
        print(f"{label:<25} | {vals[0]:<16} | {vals[1]:<16} | {vals[2]:<16}")

    # Sección NumPy
    np_res = results.get("numpy", {})
    if np_res.get("status") == "SUCCESS":
        print("\n--- RENDIMIENTO VECTORIAL Y BLAS (NumPy) ---")
        print(f" • Throughput SIMD (Arith):  {np_res['vector_throughput_melems_sec']:,} Millones elem/seg ({np_res['vector_arithmetic_sec']}s)")
        print(f" • Operaciones Trascendentes: {np_res['transcendental_math_sec']}s")
        print(f" • Matmul GEMM ({np_res['gemm_dim']}):     {np_res['gemm_time_sec']}s -> {np_res['gemm_gflops']} GFLOPS")

    print("\n" + "=" * 75)


def main() -> int:
    parser = argparse.ArgumentParser(
        description="Suite de Benchmark de Rendimiento para Ciencia de Datos (TecnicoPc)",
        formatter_class=argparse.ArgumentDefaultsHelpFormatter,
    )
    parser.add_argument("--rows", type=int, default=1_000_000, help="Cantidad de registros sintéticos a procesar")
    parser.add_argument("--quick", action="store_true", help="Modo rápido con 200,000 registros")
    parser.add_argument("--full", action="store_true", help="Modo intensivo con 3,000,000 registros")
    parser.add_argument("--export-json", type=str, default=None, help="Ruta para exportar el resultado del benchmark")
    args = parser.parse_args()

    num_rows = args.rows
    if args.quick:
        num_rows = 200_000
    elif args.full:
        num_rows = 3_000_000

    print("=" * 75)
    print(" INICIANDO BENCHMARK DE INGENIERÍA DE CIENCIA DE DATOS")
    print("=" * 75)
    print(f"[*] Generando {num_rows:,} registros sintéticos en memoria...")
    t0 = time.perf_counter()
    data = generate_synthetic_data(num_rows)
    t_gen = time.perf_counter() - t0
    print(f"[+] Datos sintéticos listos en {t_gen:.2f}s.\n")

    results: Dict[str, Any] = {
        "timestamp_utc": datetime.now(timezone.utc).isoformat(),
        "num_rows": num_rows,
        "platform": {
            "python_version": platform.python_version(),
            "cpu_count": os.cpu_count(),
        },
        "numpy": benchmark_numpy_vectorization(size=min(5_000_000, num_rows * 5)),
        "polars": benchmark_polars(data, num_rows),
        "duckdb": benchmark_duckdb(data, num_rows),
        "pandas": benchmark_pandas(data, num_rows),
    }

    print_benchmark_summary(results)

    if args.export_json:
        out_p = Path(args.export_json)
        out_p.parent.mkdir(parents=True, exist_ok=True)
        with open(out_p, "w", encoding="utf-8") as f:
            json.dump(results, f, indent=2)
        print(f"[+] Reporte de Benchmark guardado en: {out_p.resolve()}")

    return 0


if __name__ == "__main__":
    sys.exit(main())
