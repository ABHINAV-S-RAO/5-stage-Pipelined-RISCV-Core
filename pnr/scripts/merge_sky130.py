#!/usr/bin/env python3
"""Merge per-cell skywater-pdk LEFs into a single Innovus-ready cell LEF."""

import argparse
from pathlib import Path
import sys

LEF_HEADER = """\
VERSION 5.7 ;
  NOWIREEXTENSIONATPIN ON ;
  DIVIDERCHAR "/" ;
  BUSBITCHARS "[]" ;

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


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("pdk_hd_dir", help="Path to sky130_fd_sc_hd/latest directory")
    parser.add_argument("output_lef", help="Output merged cell LEF path")
    args = parser.parse_args()

    cells_dir = Path(args.pdk_hd_dir) / "cells"
    if not cells_dir.is_dir():
        print(f"ERROR: cells directory not found: {cells_dir}", file=sys.stderr)
        return 1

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
