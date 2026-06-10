#!/usr/bin/env python3
"""One-shot installer for the two ESP MCP servers used by this skill.

- Local Tools MCP: clones horw/esp-mcp and registers it in ~/.claude.json
- Remote Documentation MCP: prints guided steps (user must authenticate)

Idempotent. Use --dry-run to preview without writing.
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
from rich.panel import Panel

HORW_REPO = "https://github.com/horw/esp-mcp.git"
HORW_CLONE_DIR = Path.home() / "tools" / "esp-mcp"
CLAUDE_CONFIG = Path.home() / ".claude.json"
MCP_KEY = "esp-run"
DOC_MCP_NAME = "espressif-docs"
DOC_MCP_URL = "https://mcp.espressif.com/docs"

console = Console()


def check_uv() -> bool:
    if shutil.which("uv"):
        return True
    console.print("[red]uv not found in PATH.[/red] Install it first:")
    console.print("  curl -LsSf https://astral.sh/uv/install.sh | sh")
    return False


def detect_idf_path() -> str | None:
    """Best-effort IDF_PATH detection. Used once to seed the MCP env block."""
    if (p := os.environ.get("IDF_PATH")) and Path(p, "tools", "idf.py").exists():
        return p
    for candidate in [
        Path.home() / "esp" / "v5.5.2" / "esp-idf",
        Path("/opt/esp-idf"),
        Path("/usr/local/esp-idf"),
        Path.home() / ".espressif" / "esp-idf",
    ]:
        if (candidate / "tools" / "idf.py").exists():
            return str(candidate)
    return None


def clone_or_update(dry: bool) -> None:
    HORW_CLONE_DIR.parent.mkdir(parents=True, exist_ok=True)
    if HORW_CLONE_DIR.exists():
        console.print(f"[cyan]horw/esp-mcp already cloned at {HORW_CLONE_DIR} — pulling latest[/cyan]")
        if not dry:
            subprocess.run(["git", "-C", str(HORW_CLONE_DIR), "pull", "--ff-only"], check=False)
    else:
        console.print(f"[cyan]Cloning {HORW_REPO} → {HORW_CLONE_DIR}[/cyan]")
        if not dry:
            subprocess.run(["git", "clone", HORW_REPO, str(HORW_CLONE_DIR)], check=True)
    # Relax the exact-version pin: horw pins Python 3.11.0, but any 3.11.x works.
    pin_file = HORW_CLONE_DIR / ".python-version"
    if not dry and pin_file.exists() and pin_file.read_text().strip() == "3.11.0":
        pin_file.write_text("3.11\n")
        console.print("[cyan]Relaxed .python-version pin: 3.11.0 → 3.11[/cyan]")


def prepare_python_env(dry: bool) -> None:
    """Ensure uv can satisfy horw/esp-mcp's Python 3.11 requirement and prefetch deps."""
    console.print("[cyan]Ensuring Python 3.11 is available to uv...[/cyan]")
    if not dry:
        subprocess.run(["uv", "python", "install", "3.11"], check=False)
    console.print("[cyan]Pre-syncing horw/esp-mcp dependencies (one-time, ~30s)[/cyan]")
    if not dry:
        subprocess.run(["uv", "sync"], cwd=str(HORW_CLONE_DIR), check=False)


def patch_claude_config(idf_path: str | None, dry: bool) -> None:
    uv_path = shutil.which("uv") or "uv"
    block = {
        "command": uv_path,
        "args": [
            "--directory",
            str(HORW_CLONE_DIR),
            "run",
            "main.py",
        ],
        "env": {"IDF_PATH": idf_path or "<set-me>"},
    }
    if CLAUDE_CONFIG.exists():
        cfg = json.loads(CLAUDE_CONFIG.read_text())
    else:
        cfg = {}
    servers = cfg.setdefault("mcpServers", {})
    existing = servers.get(MCP_KEY)
    if existing == block:
        console.print(f"[green]mcpServers.{MCP_KEY} already up-to-date[/green]")
        return
    servers[MCP_KEY] = block
    console.print(Panel.fit(json.dumps({MCP_KEY: block}, indent=2), title="mcpServers patch"))
    if dry:
        console.print("[yellow]--dry-run: not writing ~/.claude.json[/yellow]")
        return
    CLAUDE_CONFIG.write_text(json.dumps(cfg, indent=2))
    console.print(f"[green]Wrote {CLAUDE_CONFIG}[/green]")


def doc_mcp_already_registered() -> bool:
    if not CLAUDE_CONFIG.exists():
        return False
    try:
        servers = json.loads(CLAUDE_CONFIG.read_text()).get("mcpServers", {})
    except json.JSONDecodeError:
        return False
    entry = servers.get(DOC_MCP_NAME)
    return bool(entry and entry.get("url") == DOC_MCP_URL)


def register_doc_mcp(dry: bool) -> None:
    """Register Documentation MCP via `claude mcp add`. OAuth is triggered later
    by the first tool call from inside a Claude Code session."""
    if not shutil.which("claude"):
        console.print(
            "[yellow]`claude` CLI not in PATH — skipping Documentation MCP auto-register.[/yellow]\n"
            f"  Run manually later: claude mcp add --transport http --scope user {DOC_MCP_NAME} {DOC_MCP_URL}"
        )
        return
    if doc_mcp_already_registered():
        console.print(f"[green]Documentation MCP `{DOC_MCP_NAME}` already registered[/green]")
        return
    cmd = ["claude", "mcp", "add", "--transport", "http", "--scope", "user",
           DOC_MCP_NAME, DOC_MCP_URL]
    console.print(f"[cyan]$ {' '.join(cmd)}[/cyan]")
    if dry:
        console.print("[yellow]--dry-run: not executing[/yellow]")
        return
    rc = subprocess.run(cmd).returncode
    if rc != 0:
        console.print(f"[red]claude mcp add failed (exit {rc}). Register manually:[/red]\n  {' '.join(cmd)}")


def guide_doc_mcp_auth() -> None:
    console.print(Panel.fit(
        "[bold]Documentation MCP — GitHub OAuth[/bold]\n"
        "The MCP is registered. OAuth happens on first tool use:\n\n"
        "  1. Restart Claude Code  (so it picks up the new MCP)\n"
        "  2. In the new session, ask:  \n"
        "       [italic]Refer to Espressif documentation: esp_log_level_set 怎么用?[/italic]\n"
        "  3. A browser tab opens → click [bold]Sign in with GitHub[/bold] → [bold]Authorize[/bold]\n"
        "  4. Close the tab; the token is auto-returned to Claude Code.\n\n"
        "Verify with: [cyan]uv run python scripts/mcp_doctor.py[/cyan]\n"
        "Skip OAuth and the skill falls back to WebFetch on docs.espressif.com.",
        title="Next step — finish auth in Claude Code",
    ))


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--dry-run", action="store_true", help="preview without modifying files")
    args = ap.parse_args()

    if not check_uv():
        return 1

    idf = detect_idf_path()
    if idf:
        console.print(f"[green]Detected IDF_PATH = {idf}[/green]")
    else:
        console.print("[yellow]IDF_PATH not auto-detected; will write placeholder. Edit ~/.claude.json afterwards.[/yellow]")

    clone_or_update(args.dry_run)
    prepare_python_env(args.dry_run)
    patch_claude_config(idf, args.dry_run)
    register_doc_mcp(args.dry_run)
    guide_doc_mcp_auth()
    console.print("\n[bold green]Done.[/bold green] Run [cyan]python scripts/mcp_doctor.py[/cyan] to verify.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
