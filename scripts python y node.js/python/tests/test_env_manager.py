#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
test_env_manager.py - Pruebas unitarias para env_manager.py
"""

import sys
import unittest
from pathlib import Path

# Agregar directorio python al sys.path
sys.path.insert(0, str(Path(__file__).parent.parent))

from env_manager import (
    detect_package_managers,
    is_virtual_environment,
    run_security_audit,
)


class TestEnvManager(unittest.TestCase):
    def test_detect_package_managers(self):
        managers = detect_package_managers()
        self.assertIsInstance(managers, dict)
        self.assertIn("uv_available", managers)
        self.assertIn("pip_available", managers)
        self.assertIn("preferred_engine", managers)
        self.assertIn(managers["preferred_engine"], ("uv", "pip", "conda"))

    def test_is_virtual_environment(self):
        in_venv = is_virtual_environment()
        self.assertIsInstance(in_venv, bool)

    def test_security_audit_structure(self):
        audit = run_security_audit()
        self.assertIsInstance(audit, dict)
        self.assertIn("tool", audit)
        self.assertIn("available", audit)
        self.assertIn("vulnerabilities_found", audit)


if __name__ == "__main__":
    unittest.main()
