#!/usr/bin/env python3
"""Vendor syscall signatures from a frida-core checkout into a committed JSON.

frida-core parses the kernel headers offline and commits the result as glue
tables; this reads those tables (no kernel tree needed) and writes the JSON
that generate-sources.sh turns into Generated/SyscallSignatures.swift. Rerun
when the syscall set changes.
"""

from __future__ import annotations

import argparse
import json
import re
from pathlib import Path
from typing import Dict, List

ROW = re.compile(r'^\s*\{\s*(-?\d+),\s*"([^"]*)",\s*\d+,\s*\{(.*)\}\s*\},?\s*$')
ARG = re.compile(r'\{\s*"([^"]*)",\s*"([^"]*)"\s*\}')


def read_array(glue: str, name: str) -> List[dict]:
    opener = re.compile(r"\b" + re.escape(name) + r"\[\]\s*=\s*$", re.MULTILINE)
    start = opener.search(glue)
    if start is None:
        raise SystemExit(f"array {name} not found")
    rows: List[dict] = []
    for line in glue[start.end():].splitlines():
        if line.startswith("}"):
            break
        row = ROW.match(line)
        if row is None:
            continue
        rows.append({
            "nr": int(row.group(1)),
            "name": row.group(2),
            "args": [{"type": t, "name": n} for t, n in ARG.findall(row.group(3))],
        })
    return rows


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--frida-core", type=Path, default=Path.home() / "src" / "frida-core")
    ap.add_argument("--out", type=Path, required=True)
    args = ap.parse_args()

    base = args.frida_core / "lib" / "base"
    xnu = (base / "xnu-syscalls" / "xnu-syscalls-glue.c").read_text()
    tables: Dict[str, object] = {
        "darwin": {
            "machTraps": read_array(xnu, "frida_xnu_mach_traps"),
            "bsd": read_array(xnu, "frida_xnu_bsd_syscalls"),
        },
    }
    for table, glue in {"linux-x64": "x86_64", "linux-arm64": "arm64"}.items():
        text = (base / "linux-syscalls" / f"{glue}-glue.c").read_text()
        tables[table] = read_array(text, "frida_syscall_signatures")

    args.out.write_text(json.dumps({"tables": tables}, indent=1) + "\n")
    counts = {k: (len(v["machTraps"]) + len(v["bsd"]) if isinstance(v, dict) else len(v)) for k, v in tables.items()}
    print(f"wrote {args.out} ({counts})")


if __name__ == "__main__":
    main()
