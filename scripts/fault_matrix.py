#!/usr/bin/env python3
"""Run MemShield 1-BG vs 4-BG vs 7-BG fault coverage matrix and save JSON."""
from __future__ import annotations

import json
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent


def main() -> None:
    build = ROOT / "build"
    build.mkdir(exist_ok=True)
    vvp = build / "mbist_fault_matrix.vvp"
    comp = subprocess.run(
        [
            "iverilog", "-g2012", "-o", str(vvp),
            "rtl/memshield_mbist.sv", "tb/sram_fault_model.sv", "tb/mbist_fault_matrix_tb.sv",
        ],
        cwd=ROOT,
        capture_output=True,
        text=True,
    )
    if comp.returncode != 0:
        sys.exit(f"iverilog failed:\n{comp.stderr}")
    sim = subprocess.run(["vvp", str(vvp)], cwd=ROOT, capture_output=True, text=True, timeout=180)
    if sim.returncode != 0:
        sys.exit(f"vvp failed:\n{sim.stdout}\n{sim.stderr}")

    rows = []
    for line in sim.stdout.splitlines():
        if line.startswith("FMX "):
            _, cls, inj, d1, d4, d7 = line.split()
            inj_i, d1_i, d4_i, d7_i = int(inj), int(d1), int(d4), int(d7)
            rows.append({
                "fault_class": cls,
                "injected": inj_i,
                "bg1_detected": d1_i,
                "bg1_escaped": inj_i - d1_i,
                "bg4_detected": d4_i,
                "bg4_escaped": inj_i - d4_i,
                "bg7_detected": d7_i,
                "bg7_escaped": inj_i - d7_i,
                "unsupported": 0,
            })

    # Verify exact mathematical expectation: 7-BG catches ALL 741/741 intra-word CFid1 pairs!
    by_cls = {r["fault_class"]: r for r in rows}
    cfid = by_cls["CF_ID_intra_all741"]
    assert cfid["injected"] == 741 and cfid["bg7_detected"] == 741, f"Unexpected CF_ID_intra result: {cfid}"

    # Verify non-modeled/theoretical disclaimer in JSON
    out = {
        "depth_words": 8,
        "data_bits": 39,
        "backgrounds_tested": {"bg1": [0], "bg4": [0, 1, 2, 3], "bg7": [0, 1, 2, 3, 4, 5, 6]},
        "unsupported_models_note": "Data retention faults (DRF) and dynamic open/resistive timing faults require pause/voltage/speed testing beyond March C-.",
        "rows": rows,
    }
    (build / "fault_matrix.json").write_text(json.dumps(out, indent=2) + "\n", encoding="utf-8")

    hdr = f"{'Fault Class':<22} {'Inj':>5} {'1-BG':>10} {'4-BG':>10} {'7-BG':>10} {'7-BG Esc':>9}"
    print(hdr)
    print("-" * len(hdr))
    for r in rows:
        print(
            f"{r['fault_class']:<22} {r['injected']:>5} "
            f"{r['bg1_detected']:>4}/{r['injected']:<5} "
            f"{r['bg4_detected']:>4}/{r['injected']:<5} "
            f"{r['bg7_detected']:>4}/{r['injected']:<5} "
            f"{r['bg7_escaped']:>9}"
        )
    print("PASS: fault_matrix written to build/fault_matrix.json (CF_ID_intra 741/741 detected by 7-BG!)")


if __name__ == "__main__":
    main()
