#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
env_manager.py - Gestor Profesional y Seguro de Paquetes Python para Ciencia de Datos.

Reemplaza los bucles destructivos de 'pip freeze' por un motor de resolución
de dependencias atómico, detección y aceleración mediante 'uv' (10-100x más rápido),
auditoría de seguridad (CVEs) y protección de entornos del sistema.
"""

from __future__ import annotations

import argparse
import json
import os
import shutil
import subprocess
import sys
from datetime import datetime, timezone
from pathlib import Path
from typing import Any, Dict, List, Optional, Tuple


def is_virtual_environment() -> bool:
    """Verifica si el proceso actual se ejecuta dentro de un entorno virtual (venv, virtualenv, conda)."""
    return (
        hasattr(sys, "real_prefix")
        or (hasattr(sys, "base_prefix") and sys.base_prefix != sys.prefix)
        or bool(os.environ.get("VIRTUAL_ENV"))
        or bool(os.environ.get("CONDA_PREFIX"))
    )


def detect_package_managers() -> Dict[str, Any]:
    """Detecta la disponibilidad y versiones de gestores de paquetes (uv, pip, conda)."""
    managers = {
        "uv_available": False,
        "uv_version": None,
        "pip_available": False,
        "pip_version": None,
        "conda_available": False,
        "conda_version": None,
        "preferred_engine": "pip",
    }

    # Comprobación de uv
    uv_path = shutil.which("uv")
    if uv_path:
        try:
            res = subprocess.run([uv_path, "--version"], capture_output=True, text=True, timeout=5)
            if res.returncode == 0:
                managers["uv_available"] = True
                managers["uv_version"] = res.stdout.strip()
                managers["preferred_engine"] = "uv"
        except Exception:
            pass

    # Comprobación de pip
    try:
        res = subprocess.run([sys.executable, "-m", "pip", "--version"], capture_output=True, text=True, timeout=5)
        if res.returncode == 0:
            managers["pip_available"] = True
            managers["pip_version"] = res.stdout.strip()
    except Exception:
        pass

    # Comprobación de conda
    conda_path = shutil.which("conda")
    if conda_path:
        try:
            res = subprocess.run([conda_path, "--version"], capture_output=True, text=True, timeout=5)
            if res.returncode == 0:
                managers["conda_available"] = True
                managers["conda_version"] = res.stdout.strip()
        except Exception:
            pass

    return managers


def get_outdated_packages(use_uv: bool = False) -> List[Dict[str, str]]:
    """Obtiene la lista de paquetes desactualizados usando JSON estructurado."""
    outdated: List[Dict[str, str]] = []

    if use_uv and shutil.which("uv"):
        try:
            # uv pip list --outdated con intérprete objetivo explícito
            cmd = ["uv", "pip", "list", "--python", sys.executable, "--outdated", "--format=json"]
            res = subprocess.run(cmd, capture_output=True, text=True, timeout=30)
            if res.returncode == 0 and res.stdout.strip():
                data = json.loads(res.stdout)
                if isinstance(data, list):
                    for item in data:
                        outdated.append({
                            "name": item.get("name", ""),
                            "current_version": item.get("version", ""),
                            "latest_version": item.get("latest_version", ""),
                        })
                    return outdated
        except Exception:
            pass  # Fallback a pip

    try:
        cmd = [sys.executable, "-m", "pip", "list", "--outdated", "--format=json"]
        res = subprocess.run(cmd, capture_output=True, text=True, timeout=45)
        if res.returncode == 0 and res.stdout.strip():
            data = json.loads(res.stdout)
            if isinstance(data, list):
                for item in data:
                    outdated.append({
                        "name": item.get("name", ""),
                        "current_version": item.get("version", ""),
                        "latest_version": item.get("latest_version", ""),
                    })
    except Exception as e:
        sys.stderr.write(f"[WARN] Error consultando paquetes desactualizados: {e}\n")

    return outdated


def run_security_audit() -> Dict[str, Any]:
    """Ejecuta una auditoría de seguridad buscando vulnerabilidades conocidas (CVEs)."""
    audit_result = {
        "tool": "pip-audit",
        "available": False,
        "vulnerabilities_found": 0,
        "vulnerabilities": [],
        "raw_output": None,
    }

    pip_audit_path = shutil.which("pip-audit")
    has_pip_audit = bool(pip_audit_path)
    if not has_pip_audit:
        try:
            has_pip_audit = (
                subprocess.run([sys.executable, "-m", "pip_audit", "--version"], capture_output=True, timeout=10).returncode == 0
            )
        except Exception:
            has_pip_audit = False

    if has_pip_audit:
        audit_result["available"] = True
        try:
            cmd = [sys.executable, "-m", "pip_audit", "--format=json"]
            res = subprocess.run(cmd, capture_output=True, text=True, timeout=60)
            if res.stdout.strip():
                try:
                    data = json.loads(res.stdout)
                    deps = data.get("dependencies", []) if isinstance(data, dict) else (data if isinstance(data, list) else [])
                    audit_result["vulnerabilities"] = deps
                    audit_result["vulnerabilities_found"] = len([
                        dep for dep in deps if isinstance(dep, dict) and dep.get("vulns")
                    ])
                except json.JSONDecodeError:
                    audit_result["raw_output"] = res.stdout
        except Exception as e:
            audit_result["raw_output"] = f"Error ejecutando pip-audit: {e}"

    return audit_result


def upgrade_pip_bootstrap(use_uv: bool = False) -> bool:
    """Actualiza pip o instala uv si está disponible."""
    print("[*] Actualizando gestor base pip a la versión más reciente...")
    cmd = [sys.executable, "-m", "pip", "install", "--upgrade", "pip", "setuptools", "wheel"]
    res = subprocess.run(cmd, capture_output=False)
    return res.returncode == 0


def upgrade_all_packages(
    outdated: List[Dict[str, str]],
    use_uv: bool = False,
    dry_run: bool = False,
) -> Tuple[bool, List[str]]:
    """
    Actualiza los paquetes desactualizados en una única resolución atómica
    para no romper el grafo de dependencias de Data Science.
    """
    if not outdated:
        print("[+] Todos los paquetes del entorno están al día.")
        return True, []

    package_names = [p["name"] for p in outdated if p["name"]]
    print(f"[*] Se encontraron {len(package_names)} paquetes desactualizados:")
    for p in outdated:
        print(f"  • {p['name']}: {p['current_version']} -> {p['latest_version']}")

    if dry_run:
        print("\n[DRY-RUN] Modo simulación activo. No se realizaron cambios.")
        return True, package_names

    print(f"\n[*] Ejecutando resolución atómica de dependencias...")
    if use_uv and shutil.which("uv"):
        print("[*] Utilizando motor acelerado 'uv'...")
        cmd = ["uv", "pip", "install", "--python", sys.executable, "--upgrade"] + package_names
    else:
        print("[*] Utilizando 'pip' con resolución estándar...")
        cmd = [sys.executable, "-m", "pip", "install", "--upgrade"] + package_names

    res = subprocess.run(cmd)
    return res.returncode == 0, package_names


def export_lockfile(output_path: Path, use_uv: bool = False) -> bool:
    """Genera un archivo de bloqueo reproducible (lockfile)."""
    try:
        output_path.parent.mkdir(parents=True, exist_ok=True)
        if use_uv and shutil.which("uv"):
            cmd = ["uv", "pip", "freeze", "--python", sys.executable]
        else:
            cmd = [sys.executable, "-m", "pip", "freeze"]

        res = subprocess.run(cmd, capture_output=True, text=True, check=True)
        with open(output_path, "w", encoding="utf-8") as f:
            f.write(f"# Lockfile generado por TecnicoPc EnvManager: {datetime.now(timezone.utc).isoformat()}\n")
            f.write(res.stdout)
        print(f"[+] Lockfile exportado exitosamente a: {output_path.resolve()}")
        return True
    except Exception as e:
        sys.stderr.write(f"[-] Error exportando lockfile: {e}\n")
        return False


def clean_package_cache() -> None:
    """Limpia el caché de pip y uv para liberar espacio en disco."""
    print("[*] Purgando caché de paquetes...")
    subprocess.run([sys.executable, "-m", "pip", "cache", "purge"], capture_output=True)
    if shutil.which("uv"):
        subprocess.run(["uv", "cache", "clean"], capture_output=True)
    print("[+] Caché purgado.")


def write_json_report(path_str: str, payload: Dict[str, Any]) -> None:
    """Guarda un reporte JSON creando los directorios padre si no existen."""
    out_path = Path(path_str)
    out_path.parent.mkdir(parents=True, exist_ok=True)
    with open(out_path, "w", encoding="utf-8") as f:
        json.dump(payload, f, indent=2, ensure_ascii=False)


def main() -> int:
    parser = argparse.ArgumentParser(
        description="Gestor Profesional de Entorno y Paquetes Python (TecnicoPc)",
        formatter_class=argparse.ArgumentDefaultsHelpFormatter,
    )
    parser.add_argument("--check", action="store_true", help="Comprueba paquetes desactualizados sin instalar")
    parser.add_argument("--dry-run", action="store_true", help="Simula la actualización sin realizar cambios")
    parser.add_argument("--audit", action="store_true", help="Ejecuta auditoría de seguridad de dependencias")
    parser.add_argument("--allow-global", action="store_true", help="Permite actualizar el Python global/sistema")
    parser.add_argument("--non-interactive", action="store_true", help="Evita prompts interactivos")
    parser.add_argument("--force-pip", action="store_true", help="Fuerza el uso de pip en lugar de uv")
    parser.add_argument("--clean-cache", action="store_true", help="Limpia el caché de ruedas y paquetes")
    parser.add_argument("--export-lock", type=str, default=None, help="Ruta para exportar un requirements.lock.txt")
    parser.add_argument("--export-json", type=str, default=None, help="Ruta para exportar el reporte JSON")
    args = parser.parse_args()

    print("=" * 70)
    print(" TECNICOPC - GESTOR DE PAQUETES Y ENTORNO PYTHON")
    print("=" * 70)

    in_venv = is_virtual_environment()
    managers = detect_package_managers()

    print(f"[*] Python: {sys.executable} (v{sys.version.split()[0]})")
    print(f"[*] Entorno Virtual: {'Activo' if in_venv else 'No activo (Python Global)'}")
    print(f"[*] Motor preferido: {managers['preferred_engine']} (uv disponible: {managers['uv_available']})")

    if not in_venv and not args.allow_global and not args.check and not args.dry_run:
        print("\n[!] ADVERTENCIA DE INGENIERÍA:")
        print("  Estás ejecutando la actualización en el entorno global de Python.")
        print("  Para evitar conflictos de librerías en el sistema operativo, se recomienda:")
        print("    1. Usar un entorno virtual (.venv) o Conda.")
        print("    2. O pasar la bandera --allow-global para confirmar la modificación global.")
        print("-" * 70)
        if args.non_interactive:
            print("[-] Operación cancelada: --non-interactive requiere entorno virtual o --allow-global.")
            return 3
        try:
            user_choice = input("¿Deseas continuar en el entorno global de todas formas? (s/N): ").strip().lower()
        except EOFError:
            user_choice = ""
        if user_choice not in ("s", "si", "y", "yes"):
            print("[-] Operación cancelada por el usuario.")
            return 3

    use_uv = managers["uv_available"] and not args.force_pip

    # 1. Auditoría si se solicita
    audit_data = None
    if args.audit:
        print("\n[*] Ejecutando auditoría de vulnerabilidades...")
        audit_data = run_security_audit()
        if audit_data["available"]:
            print(f" • Vulnerabilidades detectadas: {audit_data['vulnerabilities_found']}")
        else:
            print(" • pip-audit no está instalado. Instálalo con 'pip install pip-audit' para habilitar escaneos CVE.")

    # 2. Comprobación de paquetes desactualizados
    print("\n[*] Analizando paquetes desactualizados...")
    outdated = get_outdated_packages(use_uv=use_uv)

    report_payload: Dict[str, Any] = {
        "timestamp_utc": datetime.now(timezone.utc).isoformat(),
        "python_executable": sys.executable,
        "is_virtual_environment": in_venv,
        "managers": managers,
        "outdated_count": len(outdated),
        "outdated_packages": outdated,
        "security_audit": audit_data,
    }

    if args.check:
        print(f"\n[+] Análisis completado. {len(outdated)} paquetes desactualizados.")
        if args.export_json:
            write_json_report(args.export_json, report_payload)
        return 0

    # 3. Actualización de pip base (solo cuando pip está activo)
    if not args.dry_run and not use_uv and managers["pip_available"]:
        upgrade_pip_bootstrap(use_uv=use_uv)

    # 4. Actualización atómica
    success, upgraded = upgrade_all_packages(outdated, use_uv=use_uv, dry_run=args.dry_run)

    if args.clean_cache and not args.dry_run:
        clean_package_cache()

    if args.export_lock and not args.dry_run:
        export_lockfile(Path(args.export_lock), use_uv=use_uv)

    if args.export_json:
        report_payload["upgraded_packages"] = upgraded
        report_payload["success"] = success
        write_json_report(args.export_json, report_payload)

    print("\n" + "=" * 70)
    print(" ¡PROCESO DE ACTUALIZACIÓN FINALIZADO CON ÉXITO!" if success else " [!] PROCESO FINALIZADO CON ADVERTENCIAS")
    print("=" * 70)

    return 0 if success else 1


if __name__ == "__main__":
    sys.exit(main())
