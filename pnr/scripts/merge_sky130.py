#!/usr/bin/env python3
"""Prepare Innovus-ready SKY130 tech LEF and merged standard-cell LEF."""

import argparse
from pathlib import Path
import re
import sys

LEF_HEADER = """\
VERSION 5.7 ;
  NOWIREEXTENSIONATPIN ON ;
  DIVIDERCHAR "/" ;
  BUSBITCHARS "[]" ;

"""

LICON1_LAYER = """\
LAYER licon1
  TYPE CUT ;
  WIDTH 0.17 ;
  SPACING 0.17 ;
END licon1

"""


def extract_macros(text: str) -> str:
    """Keep only MACRO ... END <name> blocks, dropping per-file headers/footers."""
    out = []
    in_macro = False
    macro_name = None
    for line in text.splitlines(keepends=True):
        stripped = line.strip()
        if not in_macro:
            if stripped.startswith("MACRO "):
                in_macro = True
                macro_name = stripped.split()[1]
                out.append(line)
        else:
            out.append(line)
            if stripped == f"END {macro_name}":
                out.append("\n")
                in_macro = False
                macro_name = None
    return "".join(out)


def patch_tlef(text: str) -> str:
    """Insert a CUT layer (licon1) before li1 so Innovus accepts MASTERSLICE -> ROUTING."""
    if re.search(r"^\s*LAYER\s+licon1\b", text, re.MULTILINE):
        return text
    pattern = re.compile(r"(^\s*LAYER\s+li1\b)", re.MULTILINE)
    if not pattern.search(text):
        return text
    return pattern.sub(LICON1_LAYER + r"\1", text, count=1)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("pdk_hd_dir", help="Path to sky130_fd_sc_hd/latest directory")
    parser.add_argument("output_lef", help="Output merged cell LEF path")
    parser.add_argument("--tlef-out", help="Optional output path for Innovus-patched tech LEF")
    args = parser.parse_args()

    pdk_dir = Path(args.pdk_hd_dir)
    cells_dir = pdk_dir / "cells"
    if not cells_dir.is_dir():
        print(f"ERROR: cells directory not found: {cells_dir}", file=sys.stderr)
        return 1

    if args.tlef_out:
        tlef_in = pdk_dir / "tech" / "sky130_fd_sc_hd.tlef"
        if not tlef_in.is_file():
            print(f"ERROR: tech LEF not found: {tlef_in}", file=sys.stderr)
            return 1
        tlef_out = Path(args.tlef_out)
        tlef_out.parent.mkdir(parents=True, exist_ok=True)
        tlef_out.write_text(patch_tlef(tlef_in.read_text(encoding="utf-8")), encoding="utf-8")
        print(f"Patched tech LEF -> {tlef_out}")

    lef_files = sorted(
        p for p in cells_dir.glob("*/*.lef") if not p.name.endswith(".magic.lef")
    )
    if not lef_files:
        print(f"ERROR: no non-magic .lef files found under {cells_dir}", file=sys.stderr)
        return 1

    out_path = Path(args.output_lef)
    out_path.parent.mkdir(parents=True, exist_ok=True)

    macro_count = 0
    with out_path.open("w", encoding="utf-8") as fh:
        fh.write(LEF_HEADER)
        for p in lef_files:
            body = extract_macros(p.read_text(encoding="utf-8"))
            if body:
                fh.write(body)
                macro_count += body.count("\nMACRO ") + (1 if body.startswith("MACRO ") else 0)
        fh.write("END LIBRARY\n")

    print(f"Merged {len(lef_files)} LEF files ({macro_count} macros) -> {out_path}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
