import os
import re
import subprocess
from concurrent.futures import ThreadPoolExecutor, as_completed
from datetime import datetime, timezone
from pathlib import Path

TRIAGE_SH = Path(os.getenv("TRIAGE_SH_PATH", "../triage.sh")).resolve()
SCAN_TIMEOUT = int(os.getenv("SCAN_TIMEOUT", "120"))

LAYERS = ["control-plane", "nodes", "workloads", "network"]

_OK_RE   = re.compile(r"\[OK\]")
_WARN_RE = re.compile(r"\[WARN\]")
_CRIT_RE = re.compile(r"\[CRIT\]")
_LIVE_RE = re.compile(r"\[INFO\].*Connected to cluster")

# Simple in-memory cache
_cache: dict = {}


def run_layer(layer: str, namespace: str | None = None) -> dict:
    cmd = ["bash", str(TRIAGE_SH), f"--layer={layer}", "--no-color"]
    if namespace:
        cmd.append(f"--namespace={namespace}")

    try:
        proc = subprocess.run(
            cmd,
            capture_output=True,
            text=True,
            timeout=SCAN_TIMEOUT,
        )
        text = proc.stdout
    except subprocess.TimeoutExpired:
        text = f"[CRIT] triage.sh timed out after {SCAN_TIMEOUT}s"
    except FileNotFoundError:
        text = f"[CRIT] triage.sh not found at {TRIAGE_SH}"

    ok   = len(_OK_RE.findall(text))
    warn = len(_WARN_RE.findall(text))
    crit = len(_CRIT_RE.findall(text))
    live = bool(_LIVE_RE.search(text))

    # Extract top CRIT and WARN lines for Slack summary (max 3 each)
    crit_lines = [l.strip() for l in text.splitlines() if "[CRIT]" in l][:3]
    warn_lines = [l.strip() for l in text.splitlines() if "[WARN]" in l][:3]

    return {
        "layer": layer,
        "ok": ok,
        "warn": warn,
        "crit": crit,
        "text": text,
        "crit_lines": crit_lines,
        "warn_lines": warn_lines,
        "live_mode": live,
        "ran_at": datetime.now(timezone.utc).isoformat(),
    }


def run_summary(namespace: str | None = None) -> dict:
    """Run the summary-only scan (no --layer flag = all, but we just want top-level counts)."""
    cmd = ["bash", str(TRIAGE_SH), "--layer=all", "--no-color"]
    if namespace:
        cmd.append(f"--namespace={namespace}")
    try:
        proc = subprocess.run(cmd, capture_output=True, text=True, timeout=SCAN_TIMEOUT)
        text = proc.stdout
    except (subprocess.TimeoutExpired, FileNotFoundError) as e:
        text = f"[CRIT] {e}"

    # Parse summary section only (between first and second ━━━ block)
    lines = text.splitlines()
    summary_lines = []
    in_summary = False
    section_count = 0
    for line in lines:
        if "━━━" in line:
            section_count += 1
            if section_count == 2:
                in_summary = True
            elif section_count == 4:
                break
        elif in_summary:
            summary_lines.append(line)

    return "\n".join(summary_lines)


def run_all(namespace: str | None = None) -> dict:
    """Run all layers in parallel, return combined result."""
    results = {}
    with ThreadPoolExecutor(max_workers=4) as executor:
        futures = {executor.submit(run_layer, layer, namespace): layer for layer in LAYERS}
        for future in as_completed(futures):
            layer = futures[future]
            results[layer] = future.result()

    total_ok   = sum(r["ok"]   for r in results.values())
    total_warn = sum(r["warn"] for r in results.values())
    total_crit = sum(r["crit"] for r in results.values())
    live_mode  = any(r["live_mode"] for r in results.values())

    all_crit = [l for r in results.values() for l in r["crit_lines"]][:5]
    all_warn = [l for r in results.values() for l in r["warn_lines"]][:5]

    scan = {
        "summary": {
            "ok":        total_ok,
            "warn":      total_warn,
            "crit":      total_crit,
            "live_mode": live_mode,
            "ran_at":    datetime.now(timezone.utc).isoformat(),
            "crit_lines": all_crit,
            "warn_lines": all_warn,
        },
        "layers": results,
    }

    _cache["last"] = scan
    _cache["fetched_at"] = datetime.now(timezone.utc).isoformat()
    return scan


def get_cache() -> dict | None:
    return _cache.get("last")
