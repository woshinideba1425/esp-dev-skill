#!/usr/bin/env python3
"""Pre-flash safety gate. Run AFTER horw `list_esp_serial_ports`, BEFORE flash.

Checks:
  1. Serial port exists and is not held by another process (psutil)
  2. flasher_args.json `chip` matches sdkconfig CONFIG_IDF_TARGET

Exits non-zero with actionable advice on any failure. JSON output on --json.
"""
from __future__ import annotations

import argparse
import json
import re
import sys
from pathlib import Path

import psutil
from rich.console import Console
from serial.tools import list_ports

console = Console()


def find_port(explicit: str | None) -> str | None:
    if explicit:
        return explicit if Path(explicit).exists() else None
    for p in list_ports.comports():
        if "ACM" in p.device or "USB" in p.device:
            return p.device
    return None


def port_holder(port: str) -> str | None:
    for proc in psutil.process_iter(["pid", "name", "open_files"]):
        try:
            for f in proc.info["open_files"] or []:
                if f.path == port:
                    return f"PID {proc.info['pid']} ({proc.info['name']})"
        except (psutil.AccessDenied, psutil.NoSuchProcess):
            continue
    return None


def read_chip_from_flasher(build_dir: Path) -> str | None:
    fa = build_dir / "flasher_args.json"
    if not fa.exists():
        return None
    return json.loads(fa.read_text()).get("extra_esptool_args", {}).get("chip") \
        or json.loads(fa.read_text()).get("chip")


def read_chip_from_sdkconfig(project_dir: Path) -> str | None:
    sdk = project_dir / "sdkconfig"
    if not sdk.exists():
        return None
    m = re.search(r'^CONFIG_IDF_TARGET="([^"]+)"', sdk.read_text(), re.M)
    return m.group(1) if m else None


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--port", help="serial port; auto-detect if omitted")
    ap.add_argument("--project", default=".", help="ESP-IDF project root")
    ap.add_argument("--json", action="store_true", help="machine-readable output")
    args = ap.parse_args()

    project = Path(args.project).resolve()
    build_dir = project / "build"
    results: dict = {"ok": True, "errors": [], "warnings": []}

    port = find_port(args.port)
    results["port"] = port
    if not port:
        results["ok"] = False
        results["errors"].append("No /dev/ttyACM* or /dev/ttyUSB* found — plug in the device.")
    else:
        holder = port_holder(port)
        results["port_holder"] = holder
        if holder:
            results["ok"] = False
            results["errors"].append(f"{port} is held by {holder} — kill it and retry.")

    chip_flasher = read_chip_from_flasher(build_dir)
    chip_sdk = read_chip_from_sdkconfig(project)
    results["chip_flasher_args"] = chip_flasher
    results["chip_sdkconfig"] = chip_sdk
    if chip_flasher and chip_sdk and chip_flasher != chip_sdk:
        results["ok"] = False
        results["errors"].append(
            f"chip mismatch: flasher_args={chip_flasher} vs sdkconfig={chip_sdk}. Run idf.py set-target & rebuild."
        )
    elif not chip_flasher:
        results["warnings"].append(f"{build_dir}/flasher_args.json not found — build first.")

    if args.json:
        print(json.dumps(results, indent=2))
    else:
        console.print(json.dumps(results, indent=2))
        if results["errors"]:
            console.print("\n[red]FAIL[/red] — fix the errors above before flashing.")
        elif results["warnings"]:
            console.print("\n[yellow]PASS with warnings[/yellow]")
        else:
            console.print("\n[green]PASS[/green] — safe to flash.")

    return 0 if results["ok"] else 1


if __name__ == "__main__":
    sys.exit(main())
