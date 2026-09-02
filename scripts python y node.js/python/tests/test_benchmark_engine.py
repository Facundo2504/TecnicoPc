#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
test_benchmark_engine.py - Pruebas unitarias para benchmark_engine.py
"""

import sys
import unittest
from pathlib import Path

# Agregar directorio python al sys.path
sys.path.insert(0, str(Path(__file__).parent.parent))

from benchmark_engine import (
    generate_synthetic_data,
    measure_execution_time,
)


class TestBenchmarkEngine(unittest.TestCase):
    def test_generate_synthetic_data(self):
        data = generate_synthetic_data(100)
        self.assertIn("id", data)
        self.assertIn("category", data)
        self.assertIn("region", data)
        self.assertIn("amount", data)
        self.assertIn("quantity", data)
        self.assertEqual(len(data["id"]), 100)
        self.assertEqual(len(data["amount"]), 100)

    def test_measure_execution_time(self):
        t, res = measure_execution_time(lambda: sum(range(1000)), iterations=2)
        self.assertGreater(t, 0.0)
        self.assertEqual(res, 499500)


if __name__ == "__main__":
    unittest.main()
