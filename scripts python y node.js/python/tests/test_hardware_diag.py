#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
test_hardware_diag.py - Pruebas unitarias para hardware_diag.py
"""

import os
import sys
import unittest
from pathlib import Path

# Agregar directorio python al sys.path
sys.path.insert(0, str(Path(__file__).parent.parent))

from hardware_diag import (
    calculate_optimal_environment,
    detect_blas_lapack,
    detect_cpu_features,
    detect_gpu_acceleration,
    get_memory_info,
    run_full_diagnostic,
)


class TestHardwareDiag(unittest.TestCase):
    def test_get_memory_info_structure(self):
        mem = get_memory_info()
        self.assertIsInstance(mem, dict)
        self.assertIn("total_gb", mem)
        self.assertIn("available_gb", mem)
        self.assertIn("memory_load_percent", mem)
        self.assertGreaterEqual(mem["total_gb"], 0.0)

    def test_detect_cpu_features_structure(self):
        cpu = detect_cpu_features()
        self.assertIsInstance(cpu, dict)
        self.assertIn("logical_cores", cpu)
        self.assertIn("physical_cores", cpu)
        self.assertIn("avx_supported", cpu)
        self.assertIn("avx2_supported", cpu)
        self.assertGreater(cpu["logical_cores"], 0)
        self.assertGreater(cpu["physical_cores"], 0)

    def test_detect_gpu_acceleration_structure(self):
        gpu = detect_gpu_acceleration()
        self.assertIsInstance(gpu, dict)
        self.assertIn("nvidia_gpu_detected", gpu)
        self.assertIn("cuda_available", gpu)
        self.assertIn("devices", gpu)
        self.assertIsInstance(gpu["devices"], list)

    def test_detect_blas_lapack_structure(self):
        blas = detect_blas_lapack()
        self.assertIsInstance(blas, dict)
        self.assertIn("numpy_installed", blas)
        self.assertIn("blas_library", blas)

    def test_calculate_optimal_environment(self):
        cpu = {"physical_cores": 6, "logical_cores": 12}
        mem = {"total_gb": 16.0}
        env = calculate_optimal_environment(cpu, mem)
        self.assertEqual(env["OMP_NUM_THREADS"], "6")
        self.assertEqual(env["MKL_NUM_THREADS"], "6")
        self.assertEqual(env["OPENBLAS_NUM_THREADS"], "6")
        self.assertEqual(env["POLARS_MAX_THREADS"], "12")
        self.assertEqual(env["DUCKDB_MAX_THREADS"], "12")
        self.assertEqual(env["PYTHONUNBUFFERED"], "1")
        self.assertEqual(env["PYTHONUTF8"], "1")

    def test_run_full_diagnostic(self):
        diag = run_full_diagnostic()
        self.assertIsInstance(diag, dict)
        self.assertIn("timestamp_utc", diag)
        self.assertIn("platform", diag)
        self.assertIn("cpu", diag)
        self.assertIn("memory", diag)
        self.assertIn("gpu", diag)
        self.assertIn("optimal_environment_variables", diag)


if __name__ == "__main__":
    unittest.main()
