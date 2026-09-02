#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
test_ds_installer.py - Pruebas unitarias para ds_installer.py
"""

import sys
import unittest
from pathlib import Path

# Agregar directorio python al sys.path
sys.path.insert(0, str(Path(__file__).parent.parent))

from ds_installer import PROFILES, is_in_virtualenv


class TestDsInstaller(unittest.TestCase):
    def test_profiles_dictionary(self):
        self.assertGreaterEqual(len(PROFILES), 8)
        req_dir = Path(__file__).parent.parent / "requirements"
        for key, p in PROFILES.items():
            self.assertIn("id", p)
            self.assertIn("name", p)
            self.assertIn("description", p)
            self.assertIn("file", p)
            req_file = req_dir / p["file"]
            self.assertTrue(req_file.exists(), f"El archivo de requerimientos no existe: {req_file}")

    def test_is_in_virtualenv_type(self):
        res = is_in_virtualenv()
        self.assertIsInstance(res, bool)


if __name__ == "__main__":
    unittest.main()
