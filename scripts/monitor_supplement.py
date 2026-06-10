#!/usr/bin/env python3
"""Capture serial monitor logs and analyze for crashes / success markers.

Supplements horw/esp-mcp which (as of this writing) has no `monitor` tool.
When horw adds monitor, this script can be retired and the workflow doc
re-routed to the MCP tool.

Outputs JSON to stdout (suitable for agent consumption).
"""
from __future__ import annotations

import argparse
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import time
from pathlib import Path

CRASH_PATTERNS = [
    r"Guru Meditation Error",
    r"Task watchdog got triggered",
    r"Stack overflow",
    r"abort\(\) was called",
    r"CORRUPT HEAP",
    r"LoadProhibited",
    r"StoreProhibited",
    r"IllegalInstruction",
    r"Rebooting\.\.\.",
]


def run_monitor(port: str | None, project: Path, timeout: int, log_path: Path) -> int:
    idf = shutil.which("idf.py")
    if not idf:
        print(json.dumps({"error": "idf.py not in PATH; source $IDF_PATH/export.sh first"}))
        return 127
    cmd = [idf, "-C", str(project), "monitor"]
    if port:
        cmd += ["-p", port]
    env = os.environ.copy()
    env["PYTHONUNBUFFERED"] = "1"

    with open(log_path, "wb") as fout:
        # idf.py monitor needs a TTY; use script -q to allocate a pty
        if shutil.which("script"):
            wrapped = ["script", "-q", "-c", " ".join(cmd), "/dev/null"]
        else:
            wrapped = cmd
        proc = subprocess.Popen(wrapped, stdout=fout, stderr=subprocess.STDOUT, env=env)
        start = time.time()
        try:
            while time.time() - start < timeout:
                if proc.poll() is not None:
                    break
                time.sleep(0.5)
        finally:
            if proc.poll() is None:
                proc.terminate()
                try:
                    proc.wait(timeout=3)
                except subprocess.TimeoutExpired:
                    proc.kill()
    return proc.returncode if proc.returncode is not None else 0


def analyze(log_path: Path, success_re: str | None) -> dict:
    text = log_path.read_text(errors="replace")
    crash_hits = [p for p in CRASH_PATTERNS if re.search(p, text)]
    success_matched = bool(success_re and re.search(success_re, text))
    return {
        "logfile": str(log_path),
        "log_bytes": log_path.stat().st_size,
        "crash_found": bool(crash_hits),
        "crash_patterns": crash_hits,
        "success_re": success_re,
        "success_matched": success_matched,
    }


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--port")
    ap.add_argument("--project", default=".")
    ap.add_argument("--timeout", type=int, default=30)
    ap.add_argument("--success-re", help="regex marking functional success")
    ap.add_argument("--logfile", help="path to write log (default: tempfile)")
    args = ap.parse_args()

    log = Path(args.logfile) if args.logfile else Path(
        tempfile.NamedTemporaryFile(prefix="esp_monitor_", suffix=".log", delete=False).name
    )
    run_monitor(args.port, Path(args.project).resolve(), args.timeout, log)
    result = analyze(log, args.success_re)
    result["exit_code"] = 1 if result["crash_found"] else 0
    print(json.dumps(result, indent=2))
    return result["exit_code"]


if __name__ == "__main__":
    sys.exit(main())
