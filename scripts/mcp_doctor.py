#!/usr/bin/env python3
"""Health check for the ESP MCP setup.

Validates: uv, horw/esp-mcp clone, ~/.claude.json mcpServers entry,
Documentation MCP registration, IDF_PATH usability.
"""
from __future__ import annotations

import json
import re
import shutil
import subprocess
import sys
from pathlib import Path

from rich.console import Console
from rich.table import Table

HORW_CLONE_DIR = Path.home() / "tools" / "esp-mcp"
CLAUDE_CONFIG = Path.home() / ".claude.json"
MCP_KEY = "esp-run"

console = Console()


def status(ok: bool | None) -> str:
    return {True: "[green]✓[/green]", False: "[red]✗[/red]", None: "[yellow]⚠[/yellow]"}[ok]


def check_uv():
    p = shutil.which("uv")
    return (bool(p), p or "install: curl -LsSf https://astral.sh/uv/install.sh | sh")


def check_horw_clone():
    if not HORW_CLONE_DIR.exists():
        return (False, f"missing — run scripts/setup_mcp.py")
    main_py = HORW_CLONE_DIR / "main.py"
    if not main_py.exists():
        return (False, f"{main_py} not found — re-clone")
    try:
        head = subprocess.check_output(
            ["git", "-C", str(HORW_CLONE_DIR), "rev-parse", "--short", "HEAD"],
            text=True,
        ).strip()
        return (True, f"{HORW_CLONE_DIR} @ {head}")
    except subprocess.CalledProcessError:
        return (True, str(HORW_CLONE_DIR))


def check_claude_config():
    if not CLAUDE_CONFIG.exists():
        return (False, f"{CLAUDE_CONFIG} missing — run setup_mcp.py")
    try:
        cfg = json.loads(CLAUDE_CONFIG.read_text())
    except json.JSONDecodeError as e:
        return (False, f"invalid JSON: {e}")
    servers = cfg.get("mcpServers", {})
    if MCP_KEY not in servers:
        return (False, f"mcpServers.{MCP_KEY} missing — run setup_mcp.py")
    entry = servers[MCP_KEY]
    idf_path = entry.get("env", {}).get("IDF_PATH", "")
    if not idf_path or idf_path == "<set-me>":
        return (None, "registered but IDF_PATH placeholder — edit ~/.claude.json")
    return (True, f"esp-run → IDF_PATH={idf_path}")


def check_doc_mcp():
    """Heuristic: look for any mcpServers entry whose name or URL hints Documentation MCP."""
    if not CLAUDE_CONFIG.exists():
        return (None, "skip (no claude.json)")
    try:
        servers = json.loads(CLAUDE_CONFIG.read_text()).get("mcpServers", {})
    except json.JSONDecodeError:
        return (None, "skip (invalid claude.json)")
    for name, entry in servers.items():
        blob = json.dumps(entry).lower()
        if "espressif" in name.lower() or "espressif.com" in blob or "mcp.espressif" in blob:
            return (True, f"detected: {name}")
    return (None, "not configured — skill will fall back to WebFetch")


def check_horw_liveness():
    """Actually spawn horw/esp-mcp and verify it speaks MCP. This catches Python-pin
    failures and missing deps that pure config inspection misses (the kind that
    surface as `MCP error -32000: Connection closed` in the client)."""
    if not HORW_CLONE_DIR.exists():
        return (None, "skip (not cloned)")
    if not shutil.which("uv"):
        return (None, "skip (no uv)")
    probe = (
        '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{'
        '"protocolVersion":"2024-11-05","capabilities":{},'
        '"clientInfo":{"name":"mcp_doctor","version":"0.1"}}}\n'
    )
    try:
        proc = subprocess.Popen(
            ["uv", "run", "main.py"],
            cwd=str(HORW_CLONE_DIR),
            stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
            text=True,
        )
        try:
            out, err = proc.communicate(input=probe, timeout=20)
        except subprocess.TimeoutExpired:
            proc.kill()
            return (False, "MCP did not respond to initialize within 20s")
    except Exception as e:
        return (False, f"failed to spawn: {e}")
    if '"result"' in out and "serverInfo" in out:
        # extract version if present
        m = re.search(r'"name":"([^"]+)","version":"([^"]+)"', out)
        tag = f" ({m.group(1)} {m.group(2)})" if m else ""
        return (True, f"MCP handshake OK{tag}")
    snippet = (err or out).strip().splitlines()[-1] if (err or out).strip() else "no output"
    return (False, f"handshake failed: {snippet[:120]}")


def check_idf_path():
    if not CLAUDE_CONFIG.exists():
        return (None, "skip")
    try:
        entry = json.loads(CLAUDE_CONFIG.read_text())["mcpServers"][MCP_KEY]
    except (KeyError, json.JSONDecodeError):
        return (None, "skip")
    p = entry.get("env", {}).get("IDF_PATH")
    if not p or p == "<set-me>":
        return (False, "IDF_PATH not set in mcp env block")
    idf_py = Path(p) / "tools" / "idf.py"
    if not idf_py.exists():
        return (False, f"idf.py not found at {idf_py}")
    return (True, f"{idf_py}")


def main() -> int:
    checks = [
        ("uv installed", *check_uv()),
        ("horw/esp-mcp cloned", *check_horw_clone()),
        ("Local Tools MCP registered", *check_claude_config()),
        ("Local Tools MCP liveness", *check_horw_liveness()),
        ("Documentation MCP registered", *check_doc_mcp()),
        ("IDF_PATH usable", *check_idf_path()),
    ]
    table = Table(title="ESP MCP Doctor", show_header=True)
    table.add_column("Check")
    table.add_column("Status", justify="center")
    table.add_column("Detail")
    fail = 0
    for name, ok, detail in checks:
        if ok is False:
            fail += 1
        table.add_row(name, status(ok), detail)
    console.print(table)
    if fail:
        console.print(f"\n[red]{fail} check(s) failed.[/red] Fix the items above, then re-run.")
        return 1
    console.print("\n[green]All required checks passed.[/green]")
    return 0


if __name__ == "__main__":
    sys.exit(main())
