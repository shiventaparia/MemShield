#!/usr/bin/env python3
"""Mutation test suite for MemShield RTL.

Applies single realistic bugs to temporary copies of rtl/*.sv and verifies
that the Icarus verification suite kills every mutant (100% mutation score).
"""
from __future__ import annotations

import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent

MUTANTS = [
    (
        "ue_allows_writeback",
        "rtl/memshield_ctrl.sv",
        "            // Never write back on uncorrectable double-bit error\n            state_q <= ST_IDLE;",
        "            wb_data_q <= dec_data_o;\n            wb_addr_q <= sram_addr_q;\n            state_q   <= ST_DEMAND_WB;",
        "sys",
    ),
    (
        "drop_ce_counter_sat",
        "rtl/memshield_ctrl.sv",
        "            if (ce_cnt_q != 16'hFFFF) begin\n              ce_cnt_q <= ce_cnt_q + 16'd1;\n            end",
        "            ce_cnt_q <= ce_cnt_q + 16'd0;",
        "sys",
    ),
    (
        "skip_demand_scrub_wb",
        "rtl/memshield_ctrl.sv",
        "            if (demand_scrub_en_q) begin\n              wb_data_q <= dec_data_o;\n              wb_addr_q <= sram_addr_q;\n              state_q   <= ST_DEMAND_WB;\n            end",
        "            if (1'b0) begin\n              wb_data_q <= dec_data_o;\n              wb_addr_q <= sram_addr_q;\n              state_q   <= ST_DEMAND_WB;\n            end",
        "sys",
    ),
    (
        "break_wr_inj_disarm",
        "rtl/memshield_ctrl.sv",
        "            if (inj_wr_fire) begin\n              inj_arm_q <= 1'b0;",
        "            if (inj_wr_fire) begin\n              inj_arm_q <= 1'b1;",
        "sys",
    ),
    (
        "mbist_skip_m4_descent",
        "rtl/memshield_mbist.sv",
        "  wire dir_down   = (elem_q == ELEM_M3) || (elem_q == ELEM_M4);",
        "  wire dir_down   = 1'b0;",
        "mbist",
    ),
    (
        "mbist_ignore_mismatch",
        "rtl/memshield_mbist.sv",
        "  wire              has_err     = |mismatch;",
        "  wire              has_err     = 1'b0;",
        "mbist",
    ),
    (
        "drop_ue_counter_inc",
        "rtl/memshield_ctrl.sv",
        "            if (ue_cnt_q != 16'hFFFF) begin\n              ue_cnt_q <= ue_cnt_q + 16'd1;\n            end",
        "            ue_cnt_q <= ue_cnt_q + 16'd0;",
        "sys",
    ),
    (
        "break_rd_inj_disarm",
        "rtl/memshield_ctrl.sv",
        "          if (inj_rd_fire) begin\n            inj_arm_q <= 1'b0;",
        "          if (inj_rd_fire) begin\n            inj_arm_q <= 1'b1;",
        "sys",
    ),
    (
        "scrubber_drop_pass_done",
        "rtl/memshield_scrubber.sv",
        "            pass_done <= 1'b1;",
        "            pass_done <= 1'b0;",
        "sys",
    ),
    (
        "mbist_drop_m3_descent",
        "rtl/memshield_mbist.sv",
        "  wire dir_down   = (elem_q == ELEM_M3) || (elem_q == ELEM_M4);",
        "  wire dir_down   = (elem_q == ELEM_M4);",
        "mbist",
    ),
    (
        "mbist_drop_bg_pattern",
        "rtl/memshield_mbist.sv",
        "      2'b01:   bg_word = 39'h2A_AAAA_AAAA;",
        "      2'b01:   bg_word = 39'h00_0000_0000;",
        "mbist",
    ),
    (
        "break_sa_bit_valid",
        "rtl/memshield_ctrl.sv",
        "            inj_bit_valid_q  <= (req_wdata[29:24] < 6'd39);",
        "            inj_bit_valid_q  <= 1'b0;",
        "sys",
    ),
]


def run_suite(work: Path, suite: str) -> int:
    if suite == "mbist":
        srcs = ["rtl/memshield_mbist.sv", "tb/sram_fault_model.sv", "tb/mbist_faults_tb.sv"]
    else:
        srcs = [
            "rtl/prim_secded_39_32_enc.sv",
            "rtl/prim_secded_39_32_dec.sv",
            "rtl/memshield_mbist.sv",
            "rtl/memshield_scrubber.sv",
            "rtl/memshield_sram_ff.sv",
            "rtl/memshield_ctrl.sv",
            "rtl/memshield_top.sv",
            "tb/memshield_sys_tb.sv",
        ]
    vvp = work / "mut.vvp"
    comp = subprocess.run(
        ["iverilog", "-g2012", "-o", str(vvp), *srcs],
        cwd=work,
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
    )
    if comp.returncode != 0:
        return 1
    sim = subprocess.run(
        ["vvp", str(vvp)],
        cwd=work,
        stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT,
        text=True,
        timeout=30,
    )
    if sim.returncode != 0 or "FAIL:" in sim.stdout:
        return 1
    return 0


def main() -> None:
    killed = 0
    survived = 0
    for name, rel, old, new, suite in MUTANTS:
        with tempfile.TemporaryDirectory() as td:
            work = Path(td)
            shutil.copytree(ROOT / "rtl", work / "rtl")
            shutil.copytree(ROOT / "tb", work / "tb")
            target = work / rel
            src = target.read_text(encoding="utf-8")
            assert old in src, f"Mutant anchor not found for {name} in {rel}"
            # Replace only first occurrence to keep mutant minimal
            target.write_text(src.replace(old, new, 1), encoding="utf-8")
            rc = run_suite(work, suite)
            if rc != 0:
                killed += 1
                print(f"KILLED:   {name} ({suite})")
            else:
                survived += 1
                print(f"SURVIVED: {name} ({suite})")

    print(f"MUTATION SUMMARY: killed={killed}/{len(MUTANTS)} survived={survived}")
    sys.exit(0 if survived == 0 else 1)


if __name__ == "__main__":
    main()
