#!/usr/bin/env python3
"""OTA-safe app-only flash. Supplements horw/esp-mcp which only does full flash.

Reads build/flasher_args.json, locates the app partition, and writes ONLY that
region with esptool — leaves bootloader / partition-table / otadata untouched.

If the project has no OTA partitions, falls back to a hint: use horw
`flash_esp_project` for full flash.
"""
from __future__ import annotations

import argparse
import json
import os
import shutil
import subprocess
import sys
from pathlib import Path

from rich.console import Console

console = Console()


def has_ota(build_dir: Path) -> bool:
    ptable = build_dir / "partition_table" / "partition-table.csv"
    if not ptable.exists():
        return False
    return "ota_0" in ptable.read_text() or "ota_1" in ptable.read_text()


def find_app_entry(flasher_args: dict) -> tuple[str, str] | None:
    """Return (offset_hex, bin_path) for the app partition."""
    # flasher_args.json contains 'app' key with offset/file
    app = flasher_args.get("app")
    if isinstance(app, dict) and "offset" in app and "file" in app:
        return (app["offset"], app["file"])
    # Older layout: scan flash_files
    flash_files = flasher_args.get("flash_files", {})
    for off, fname in flash_files.items():
        if "app" in fname.lower() or fname.endswith(".bin") and "bootloader" not in fname and "partition" not in fname:
            return (off, fname)
    return None


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--port", required=False)
    ap.add_argument("--project", default=".")
    ap.add_argument("--baud", default="460800")
    args = ap.parse_args()

    project = Path(args.project).resolve()
    build = project / "build"
    fa_path = build / "flasher_args.json"
    if not fa_path.exists():
        console.print(f"[red]{fa_path} not found — build the project first.[/red]")
        return 1

    if not has_ota(build):
        console.print(
            "[yellow]No OTA partitions detected. Use horw `flash_esp_project` "
            "(full flash) instead — there's no benefit to app-only flash here.[/yellow]"
        )
        return 2

    fa = json.loads(fa_path.read_text())
    entry = find_app_entry(fa)
    if not entry:
        console.print(f"[red]Could not locate app partition in {fa_path}.[/red]")
        return 1
    offset, app_bin = entry
    app_bin_path = build / app_bin if not Path(app_bin).is_absolute() else Path(app_bin)
    if not app_bin_path.exists():
        console.print(f"[red]App binary not found at {app_bin_path}.[/red]")
        return 1

    chip = fa.get("extra_esptool_args", {}).get("chip") or fa.get("chip", "auto")
    esptool = shutil.which("esptool.py") or shutil.which("esptool")
    if not esptool:
        console.print(
            "[red]esptool.py not found in PATH.[/red] Activate ESP-IDF first "
            "(source $IDF_PATH/export.sh) or let horw MCP handle it."
        )
        return 1

    port = args.port or os.environ.get("ESPPORT")
    cmd = [esptool, "--chip", chip]
    if port:
        cmd += ["--port", port]
    cmd += ["--baud", args.baud, "write_flash", offset, str(app_bin_path)]

    console.print(f"[cyan]$ {' '.join(cmd)}[/cyan]")
    rc = subprocess.run(cmd).returncode
    if rc == 0:
        console.print("[green]App partition flashed.[/green] Bootloader & partition table left intact.")
    return rc


if __name__ == "__main__":
    sys.exit(main())
