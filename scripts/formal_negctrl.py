#!/usr/bin/env python3
"""Formal negative-control suite for MemShield.

Injects deliberate RTL faults into temporary copies and verifies that the
formal BMC harnesses catch and FAIL every single mutant (including the M4
write-pattern corruption previously missed by depth-25 ADDR_W=4 BMC).
"""
from __future__ import annotations

import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent

# (name, target_file, old_text, new_text, yosys_script, smt2_path, mode_args)
FORMAL_MUTANTS = [
    (
        "mbist_m4_write_corrupt",
        "rtl/memshield_mbist.sv",
        "  wire write_one  = (elem_q == ELEM_M1) || (elem_q == ELEM_M3);",
        "  wire write_one  = (elem_q == ELEM_M1) || (elem_q == ELEM_M3) || (elem_q == ELEM_M4);",
        "formal/mbist_induct_bmc.ys",
        "build/mbist_induct_formal.smt2",
        ["-i", "-t", "2"],
    ),
    (
        "mbist_m3_drop_descent",
        "rtl/memshield_mbist.sv",
        "  wire dir_down   = (elem_q == ELEM_M3) || (elem_q == ELEM_M4);",
        "  wire dir_down   = (elem_q == ELEM_M4);",
        "formal/mbist_induct_bmc.ys",
        "build/mbist_induct_formal.smt2",
        ["-i", "-t", "2"],
    ),
    (
        "mbist_clr_nonzero",
        "rtl/memshield_mbist.sv",
        "  wire [DATA_W-1:0] write_word  = (elem_q == ELEM_CLR) ? {DATA_W{1'b0}}",
        "  wire [DATA_W-1:0] write_word  = (elem_q == ELEM_CLR) ? {{(DATA_W-1){1'b0}}, 1'b1}",
        "formal/mbist_induct_bmc.ys",
        "build/mbist_induct_formal.smt2",
        ["-i", "-t", "2"],
    ),
    (
        "mbist_abort_drop_clr",
        "rtl/memshield_mbist.sv",
        "      if (elem_q == ELEM_CLR) begin",
        "      if (elem_q != ELEM_CLR) begin state_q <= BIST_IDLE; end else if (elem_q == ELEM_CLR) begin",
        "formal/mbist_induct_bmc.ys",
        "build/mbist_induct_formal.smt2",
        ["-i", "-t", "2"],
    ),
    (
        "scrubber_drop_force_req",
        "rtl/memshield_scrubber.sv",
        "  assign force_req = rd_req && (defer_cnt_q >= MAX_WAIT_LP);",
        "  assign force_req = 1'b0;",
        "formal/scrubber_bmc.ys",
        "build/scrubber_formal.smt2",
        ["-t", "16"],
    ),
    (
        "bisr_allow_untested_spare",
        "rtl/memshield_bisr.sv",
        "          if (!free_found && spares_tested_q && spare_ok_q[bi] &&",
        "          if (!free_found &&",
        "formal/bisr_bmc.ys",
        "build/bisr_formal.smt2",
        ["-t", "8"],
    ),
    (
        "bisr_allow_dup_addr",
        "rtl/memshield_bisr.sv",
        "            if (dup_found) begin",
        "            if (1'b0) begin",
        "formal/bisr_bmc.ys",
        "build/bisr_formal.smt2",
        ["-t", "8"],
    ),
    (
        "axil_drop_0x1040_guard",
        "rtl/memshield_axil.sv",
        "                   (addr[AXI_ADDR_W-1:6] == ((1 << (CSR_BIT-6)) + 2)));",
        "                   (addr[AXI_ADDR_W-1:6] >= (1 << (CSR_BIT-6))));",
        "formal/axil_bmc.ys",
        "build/axil_formal.smt2",
        ["-t", "10"],
    ),
]


def run_formal_mutant(name: str, rel: str, old: str, new: str, ys: str, smt2: str, mode_args: list[str], solver: str) -> bool:
    with tempfile.TemporaryDirectory() as td:
        work = Path(td)
        shutil.copytree(ROOT / "rtl", work / "rtl")
        shutil.copytree(ROOT / "formal", work / "formal")
        (work / "build").mkdir()
        target = work / rel
        src = target.read_text(encoding="utf-8")
        if old not in src:
            sys.exit(f"Anchor missing for {name} in {rel}")
        target.write_text(src.replace(old, new, 1), encoding="utf-8")
        gen = subprocess.run(["yosys", "-q", "-s", ys], cwd=work, capture_output=True, text=True)
        if gen.returncode != 0:
            sys.exit(f"{name}: yosys failed (exit {gen.returncode})\n{gen.stderr}")
        bmc = subprocess.run(
            ["yosys-smtbmc", "-s", solver, "--unroll", "--noprogress", *mode_args, smt2],
            cwd=work,
            capture_output=True,
            text=True,
            timeout=120,
        )
        out = bmc.stdout + bmc.stderr
        if "Status: FAILED" in out:
            return True
        if bmc.returncode == 0 and "Status: PASSED" in out:
            return False
        sys.exit(f"{name}: unexpected smtbmc outcome (exit {bmc.returncode})\n{out}")


def main() -> None:
    solver = "yices" if shutil.which("yices-smt2") else "z3"
    killed = 0
    survived = 0
    for item in FORMAL_MUTANTS:
        ok = run_formal_mutant(*item, solver=solver)
        if ok:
            killed += 1
            print(f"KILLED (formal):   {item[0]}")
        else:
            survived += 1
            print(f"SURVIVED (formal): {item[0]}")
    print(f"FORMAL NEGCTRL SUMMARY: killed={killed}/{len(FORMAL_MUTANTS)} survived={survived}")
    sys.exit(0 if survived == 0 else 1)


if __name__ == "__main__":
    main()
