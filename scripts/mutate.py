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
        "            if (ue_cnt_q != 16'hFFFF) begin\n              ue_cnt_q <= ue_cnt_q + 16'd1;\n            end\n            // Never write back on uncorrectable double-bit error\n            state_q <= ST_IDLE;\n          end else begin\n            state_q <= ST_IDLE;\n          end",
        "            if (ue_cnt_q != 16'hFFFF) begin\n              ue_cnt_q <= ue_cnt_q + 16'd1;\n            end\n            wb_data_q <= dec_data_o;\n            wb_addr_q <= sram_addr_q;\n            state_q   <= ST_DEMAND_WB;\n          end else begin\n            state_q <= ST_IDLE;\n          end",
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
        "            if (demand_scrub_en_q) begin\n              wb_data_q   <= dec_data_o;\n              wb_addr_q   <= sram_addr_q;\n              wb_is_fix_q <= 1'b1;\n              state_q     <= ST_DEMAND_WB;\n            end",
        "            if (1'b0) begin\n              wb_data_q   <= dec_data_o;\n              wb_addr_q   <= sram_addr_q;\n              wb_is_fix_q <= 1'b1;\n              state_q     <= ST_DEMAND_WB;\n            end",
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
        "        ST_HOST_RD_WAIT: begin\n          rsp_valid <= 1'b1;\n          rsp_rdata <= dec_data_o;\n          rsp_err   <= dec_err_o;\n\n          if (inj_rd_fire) begin\n            inj_arm_q <= 1'b0;",
        "        ST_HOST_RD_WAIT: begin\n          rsp_valid <= 1'b1;\n          rsp_rdata <= dec_data_o;\n          rsp_err   <= dec_err_o;\n\n          if (inj_rd_fire) begin\n            inj_arm_q <= 1'b1;",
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
        "        3'd1:    bg_word[bi] = bi[0];",
        "        3'd1:    bg_word[bi] = 1'b0;",
        "mbist",
    ),
    (
        "break_sa_bit_valid",
        "rtl/memshield_ctrl.sv",
        "            inj_bit_valid_q  <= (req_wdata[29:24] < 6'd39);",
        "            inj_bit_valid_q  <= 1'b0;",
        "sys",
    ),
    (
        "mbist_skip_zero_clr",
        "rtl/memshield_mbist.sv",
        "                elem_q  <= ELEM_CLR;\n                addr_q  <= min_addr_q;\n                state_q <= BIST_WRITE;",
        "                elem_q  <= ELEM_M0;\n                addr_q  <= ZERO_ADDR;\n                state_q <= BIST_IDLE;\n                done_q  <= 1'b1;\n                bg_last_done_q <= bg_sel_q;\n                bg_all_done_q  <= all_bg_q;\n                all_bg_q       <= 1'b0;",
        "sys",
    ),
    (
        "mbist_abort_skip_clr",
        "rtl/memshield_mbist.sv",
        "        state_q <= BIST_WRITE;\n        elem_q  <= ELEM_CLR;\n        addr_q  <= min_addr_q;",
        "        state_q <= BIST_IDLE;\n        elem_q  <= ELEM_M0;\n        addr_q  <= ZERO_ADDR;",
        "sys",
    ),
    (
        "ctrl_wstrb_ignore_partial",
        "rtl/memshield_ctrl.sv",
        "  wire host_mem_wr_full = host_mem_wr && (req_wstrb == 4'hF);",
        "  wire host_mem_wr_full = host_mem_wr;",
        "sys",
    ),
    (
        "scrubber_drop_force_req",
        "rtl/memshield_scrubber.sv",
        "  assign force_req    = rd_req && (defer_cnt_q >= MAX_WAIT_LP);",
        "  assign force_req    = 1'b0;",
        "sys",
    ),
    (
        "ctrl_cmd_only_clobber",
        "rtl/memshield_ctrl.sv",
        "            if (!req_wdata[31] && !cmd_mbist_rej) begin",
        "            if (!cmd_mbist_rej) begin",
        "sys",
    ),
    (
        "ctrl_overlap_start_allow",
        "rtl/memshield_ctrl.sv",
        "  wire cmd_mbist_rej    = mbist_start_req && !mbist_start_can;",
        "  wire cmd_mbist_rej    = 1'b0;",
        "sys",
    ),
    (
        "mbist_drop_bg6_pattern",
        "rtl/memshield_mbist.sv",
        "        3'd6:    bg_word[bi] = bi[5];",
        "        3'd6:    bg_word[bi] = 1'b0;",
        "mbist",
    ),
    (
        "bisr_allow_dup_addr",
        "rtl/memshield_bisr.sv",
        "            if (dup_found) begin",
        "            if (1'b0) begin",
        "bisr",
    ),
    (
        "bisr_allow_bad_spare",
        "rtl/memshield_bisr.sv",
        "          if (!free_found && spares_tested_q && spare_ok_q[bi] &&",
        "          if (!free_found && spares_tested_q &&",
        "bisr",
    ),
    (
        "bisr_break_remap",
        "rtl/memshield_bisr.sv",
        "      assign phy_addr = lut_hit ? spare_phy_addr : log_phy_addr;",
        "      assign phy_addr = log_phy_addr;",
        "bisr",
    ),
]


def run_suite(work: Path, suite: str) -> bool:
    """Return whether the bench detected a fault. Tool failures abort the run."""
    if suite == "mbist":
        srcs = ["rtl/memshield_mbist.sv", "tb/sram_fault_model.sv", "tb/mbist_faults_tb.sv"]
    elif suite == "bisr":
        srcs = [
            "rtl/prim_secded_39_32_enc.sv",
            "rtl/prim_secded_39_32_dec.sv",
            "rtl/memshield_mbist.sv",
            "rtl/memshield_bisr.sv",
            "rtl/memshield_scrubber.sv",
            "rtl/memshield_ctrl.sv",
            "tb/memshield_bisr_tb.sv",
        ]
    else:
        srcs = [
            "rtl/prim_secded_39_32_enc.sv",
            "rtl/prim_secded_39_32_dec.sv",
            "rtl/memshield_mbist.sv",
            "rtl/memshield_bisr.sv",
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
        stderr=subprocess.PIPE,
        text=True,
    )
    if comp.returncode != 0:
        sys.exit(f"{suite}: iverilog failed (exit {comp.returncode})\n{comp.stderr}")
    sim = subprocess.run(
        ["vvp", str(vvp)],
        cwd=work,
        stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT,
        text=True,
        timeout=30,
    )
    lines = sim.stdout.splitlines()
    detected = any(line.startswith("FAIL:") for line in lines)
    if not any(line.startswith("SUMMARY:") for line in lines) or (sim.returncode and not detected):
        sys.exit(f"{suite}: incomplete or failed vvp run (exit {sim.returncode})\n{sim.stdout}")
    return detected


def copy_sources(work: Path) -> None:
    shutil.copytree(ROOT / "rtl", work / "rtl")
    shutil.copytree(ROOT / "tb", work / "tb")


def main() -> None:
    with tempfile.TemporaryDirectory() as td:
        work = Path(td)
        copy_sources(work)
        for suite in sorted({m[-1] for m in MUTANTS}):
            if run_suite(work, suite):
                sys.exit(f"{suite}: unmodified RTL failed, cannot score mutants")

    killed = 0
    survived = 0
    for name, rel, old, new, suite in MUTANTS:
        with tempfile.TemporaryDirectory() as td:
            work = Path(td)
            copy_sources(work)
            target = work / rel
            src = target.read_text(encoding="utf-8")
            assert old in src, f"Mutant anchor not found for {name} in {rel}"
            # Replace only first occurrence to keep mutant minimal
            target.write_text(src.replace(old, new, 1), encoding="utf-8")
            if run_suite(work, suite):
                killed += 1
                print(f"KILLED:   {name} ({suite})")
            else:
                survived += 1
                print(f"SURVIVED: {name} ({suite})")

    print(f"MUTATION SUMMARY: killed={killed}/{len(MUTANTS)} survived={survived}")
    sys.exit(0 if survived == 0 else 1)


if __name__ == "__main__":
    main()
