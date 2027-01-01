#!/usr/bin/env python3
"""Architectural trade-off analysis for MemShield (Configurations A-E).

Runs identical Yosys synthesis across:
  A: Baseline commit 531719a (extracted into a temporary directory via git archive)
  B: Enhanced v2 (NUM_SPARES=0)
  C: Enhanced v2 + BISR (NUM_SPARES=1)
  D: Enhanced v2 + BISR (NUM_SPARES=2)
  E: Enhanced v2 + BISR (NUM_SPARES=4)

Clearly separates:
  - Measured pre-P&R Yosys synthesis counts (generic memshield_top DEPTH=16 & XC7 memshield_axil DEPTH=1024)
  - Measured simulation fault coverage from build/fault_matrix.json
  - Exact deterministic test-cycle counts and spare repair thresholds
  - Analytical reliability estimates from build/reliability_pynq.json

Pure Python standard library; outputs build/tradeoffs.json and docs/assets/tradeoff_*.svg.
"""
from __future__ import annotations

import json
import math
import re
import shutil
import subprocess
import tarfile
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
BUILD = ROOT / "build"
ASSETS = ROOT / "docs" / "assets"

BASELINE_REF = "531719a"
GENERIC_SRCS_V1 = [
    "rtl/prim_secded_39_32_enc.sv",
    "rtl/prim_secded_39_32_dec.sv",
    "rtl/memshield_mbist.sv",
    "rtl/memshield_scrubber.sv",
    "rtl/memshield_sram_ff.sv",
    "rtl/memshield_ctrl.sv",
    "rtl/memshield_top.sv",
]
GENERIC_SRCS_V2 = [
    "rtl/prim_secded_39_32_enc.sv",
    "rtl/prim_secded_39_32_dec.sv",
    "rtl/memshield_mbist.sv",
    "rtl/memshield_bisr.sv",
    "rtl/memshield_scrubber.sv",
    "rtl/memshield_sram_ff.sv",
    "rtl/memshield_ctrl.sv",
    "rtl/memshield_top.sv",
]
XC7_SRCS_V1 = GENERIC_SRCS_V1 + ["rtl/memshield_sram_bram.sv", "rtl/memshield_axil.sv"]
XC7_SRCS_V2 = GENERIC_SRCS_V2 + ["rtl/memshield_sram_bram.sv", "rtl/memshield_axil.sv"]


def parse_generic_stat(text: str) -> dict[str, int]:
    top = text.split("=== design hierarchy ===")[-1] if "=== design hierarchy ===" in text else text
    m_cells = re.search(r"Number of cells:\s+(\d+)", top)
    m_ff = re.findall(r"(\$_S?DFF[A-Z0-9_]*)\s+(\d+)", top)
    m_wires = re.search(r"Number of wires:\s+(\d+)", top)
    return {
        "cells": int(m_cells.group(1)) if m_cells else 0,
        "ffs": sum(int(v) for _, v in m_ff),
        "wires": int(m_wires.group(1)) if m_wires else 0,
    }


def parse_xc7_stat(text: str) -> dict[str, int]:
    top = text.split("=== design hierarchy ===")[-1] if "=== design hierarchy ===" in text else text
    m_lcs = re.search(r"Estimated number of LCs:\s+(\d+)", top)
    m_cells = re.search(r"Number of cells:\s+(\d+)", top)
    m_r36 = re.search(r"\bRAMB36E1\s+(\d+)", top)
    m_r18 = re.search(r"\bRAMB18E1\s+(\d+)", top)
    m_fd = re.findall(r"\b(FDRE|FDSE|FDCE|FDPE)\s+(\d+)", top)
    return {
        "cells": int(m_cells.group(1)) if m_cells else 0,
        "est_lcs": int(m_lcs.group(1)) if m_lcs else 0,
        "ffs": sum(int(v) for _, v in m_fd),
        "ramb36e1": int(m_r36.group(1)) if m_r36 else 0,
        "ramb18e1": int(m_r18.group(1)) if m_r18 else 0,
    }


def run_yosys_generic(work: Path, srcs: list[str], num_spares: int | None) -> dict[str, int]:
    reads = "\n".join(f"read_verilog -sv {s}" for s in srcs)
    chparam = f"chparam -set NUM_SPARES {num_spares} memshield_top" if num_spares is not None else ""
    out_file = BUILD / f"tradeoff_stat_gen_{num_spares if num_spares is not None else 'base'}.txt"
    script = (
        f"{reads}\n"
        f"{chparam}\n"
        "hierarchy -check -top memshield_top\n"
        "proc; opt; fsm; opt; memory; opt; techmap; opt\n"
        "check -assert\n"
        f"tee -o {out_file} stat -top memshield_top\n"
    )
    proc = subprocess.run(
        ["yosys", "-q", "-p", script],
        cwd=work,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
    )
    if proc.returncode != 0:
        raise RuntimeError(f"yosys generic failed:\n{proc.stderr}")
    return parse_generic_stat(out_file.read_text(encoding="utf-8"))


def run_yosys_xc7(work: Path, srcs: list[str], num_spares: int | None) -> dict[str, int]:
    reads = " ".join(srcs)
    chparam = f"chparam -set NUM_SPARES {num_spares} memshield_axil; " if num_spares is not None else ""
    out_file = BUILD / f"tradeoff_stat_xc7_{num_spares if num_spares is not None else 'base'}.txt"
    script = (
        f"read_verilog -sv {reads}; "
        f"{chparam}"
        "hierarchy -check -top memshield_axil; "
        "synth_xilinx -family xc7 -noiopad -top memshield_axil; "
        "check -assert; "
        f"tee -o {out_file} stat -tech xilinx"
    )
    proc = subprocess.run(
        ["yosys", "-q", "-p", script],
        cwd=work,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
    )
    if proc.returncode != 0:
        raise RuntimeError(f"yosys xc7 failed:\n{proc.stderr}")
    return parse_xc7_stat(out_file.read_text(encoding="utf-8"))


def yosys_version() -> str:
    proc = subprocess.run(["yosys", "-V"], stdout=subprocess.PIPE, text=True, check=True)
    return proc.stdout.strip()


def extract_baseline(dest: Path) -> None:
    archive = dest / "base.tar"
    pre = BUILD / f"baseline_{BASELINE_REF}.tar"
    if pre.is_file():
        with tarfile.open(pre) as tf:
            tf.extractall(dest)
        return
    git_bin = shutil.which("git") or shutil.which("git.exe")
    if not git_bin:
        raise RuntimeError(
            f"Neither git nor {pre} found; run `git archive --format=tar -o {pre} {BASELINE_REF} rtl`."
        )
    subprocess.run(
        [git_bin, "archive", "--format=tar", "-o", str(archive), BASELINE_REF, "rtl"],
        cwd=ROOT,
        check=True,
    )
    with tarfile.open(archive) as tf:
        tf.extractall(dest)


def svg_area_spares(configs: list[dict]) -> str:
    w, h = 940, 390
    pad_l, pad_r, pad_t, pad_b = 76, 42, 68, 76
    pw = w - pad_l - pad_r
    ph = h - pad_t - pad_b
    max_g = max(c["generic"]["cells"] for c in configs) * 1.15
    max_lc = max(c["xc7"]["est_lcs"] for c in configs) * 1.15

    # Two side-by-side panels
    gap = 78
    cw = (pw - gap) / 2
    elems = [
        f'<rect width="{w}" height="{h}" fill="#f8fafc" rx="12"/>',
        '<text x="26" y="32" font-size="17" font-weight="700" fill="#0f172a">Pre-P&amp;R Area Overhead vs. BISR Spare Count (Identical Yosys 0.23 Runs)</text>',
        '<text x="26" y="51" font-size="11.5" fill="#475569">Measured pre-place-and-route synthesis only (NOT silicon/routed area). A = baseline 531719a; B–E = v2 with 0/1/2/4 spares.</text>',
    ]

    # Left panel: generic memshield_top cells (DEPTH=16)
    x0 = pad_l
    elems.append(f'<text x="{x0 + cw/2:.1f}" y="{pad_t - 6}" font-size="12" font-weight="700" fill="#1e293b" text-anchor="middle">memshield_top (DEPTH=16) Generic Cells</text>')
    for tick in range(5):
        yv = max_g * tick / 4
        yy = pad_t + ph - ph * (tick / 4)
        elems.append(f'<line x1="{x0}" y1="{yy:.1f}" x2="{x0 + cw:.1f}" y2="{yy:.1f}" stroke="#e2e8f0" stroke-width="1"/>')
        elems.append(f'<text x="{x0 - 8}" y="{yy + 4:.1f}" font-size="10" fill="#64748b" text-anchor="end">{int(round(yv))}</text>')
    bw = cw / len(configs) * 0.62
    for i, c in enumerate(configs):
        val = c["generic"]["cells"]
        bh = ph * val / max_g
        bx = x0 + (i + 0.5) * (cw / len(configs)) - bw / 2
        by = pad_t + ph - bh
        col = "#64748b" if c["id"] == "A" else "#0284c7"
        elems.append(f'<rect x="{bx:.1f}" y="{by:.1f}" width="{bw:.1f}" height="{bh:.1f}" rx="4" fill="{col}"/>')
        elems.append(f'<text x="{bx + bw/2:.1f}" y="{by - 6:.1f}" font-size="10" font-weight="700" fill="#0f172a" text-anchor="middle">{val:,}</text>')
        elems.append(f'<text x="{bx + bw/2:.1f}" y="{pad_t + ph + 16}" font-size="10.5" font-weight="700" fill="#0f172a" text-anchor="middle">{c["id"]}</text>')
        elems.append(f'<text x="{bx + bw/2:.1f}" y="{pad_t + ph + 30}" font-size="9" fill="#64748b" text-anchor="middle">{c["short"]}</text>')

    # Right panel: XC7 memshield_axil est. LCs (DEPTH=1024)
    x1 = pad_l + cw + gap
    elems.append(f'<text x="{x1 + cw/2:.1f}" y="{pad_t - 6}" font-size="12" font-weight="700" fill="#1e293b" text-anchor="middle">memshield_axil (DEPTH=1024) XC7 Est. LCs</text>')
    for tick in range(5):
        yv = max_lc * tick / 4
        yy = pad_t + ph - ph * (tick / 4)
        elems.append(f'<line x1="{x1}" y1="{yy:.1f}" x2="{x1 + cw:.1f}" y2="{yy:.1f}" stroke="#e2e8f0" stroke-width="1"/>')
        elems.append(f'<text x="{x1 - 8}" y="{yy + 4:.1f}" font-size="10" fill="#64748b" text-anchor="end">{int(round(yv))}</text>')
    for i, c in enumerate(configs):
        val = c["xc7"]["est_lcs"]
        bh = ph * val / max_lc
        bx = x1 + (i + 0.5) * (cw / len(configs)) - bw / 2
        by = pad_t + ph - bh
        col = "#64748b" if c["id"] == "A" else "#059669"
        elems.append(f'<rect x="{bx:.1f}" y="{by:.1f}" width="{bw:.1f}" height="{bh:.1f}" rx="4" fill="{col}"/>')
        elems.append(f'<text x="{bx + bw/2:.1f}" y="{by - 6:.1f}" font-size="10" font-weight="700" fill="#0f172a" text-anchor="middle">{val:,}</text>')
        elems.append(f'<text x="{bx + bw/2:.1f}" y="{pad_t + ph + 16}" font-size="10.5" font-weight="700" fill="#0f172a" text-anchor="middle">{c["id"]}</text>')
        bram_lbl = f'{c["xc7"]["ramb36e1"]}×36+{c["xc7"]["ramb18e1"]}×18' if c["xc7"]["ramb36e1"] else f'{c["xc7"]["ramb18e1"]}×18'
        elems.append(f'<text x="{bx + bw/2:.1f}" y="{pad_t + ph + 30}" font-size="8.5" fill="#64748b" text-anchor="middle">{bram_lbl}</text>')

    elems.append(f'<text x="26" y="{h - 14}" font-size="10" fill="#64748b">Source: scripts/tradeoff_analysis.py (measured Yosys output; BRAM counts shown under XC7 bars). Not ASIC post-route or Vivado routed LUTs.</text>')
    return f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {w} {h}" font-family="Inter, Segoe UI, Arial, sans-serif">{"".join(elems)}</svg>\n'


def svg_fault_bg(fm: dict) -> str:
    w, h = 920, 380
    keep = ["SAF0_all39", "SAF1_all39", "ECC_parity_bits", "TF_RISE_all39", "TF_FALL_all39",
            "AF_ALIAS_all56", "CF_IN_inter_16", "CF_ID_inter_16", "CF_ID_intra_all741",
            "CF_ST_16", "RD_DISTURB_8", "MULTI_simul_8"]
    rows = [r for r in fm["rows"] if r["fault_class"] in keep]
    pad_l, pad_r, pad_t, pad_b = 64, 28, 76, 108
    pw, ph = w - pad_l - pad_r, h - pad_t - pad_b
    gw = pw / len(rows)
    bw = gw * 0.24

    elems = [
        f'<rect width="{w}" height="{h}" fill="#f8fafc" rx="12"/>',
        '<text x="26" y="32" font-size="17" font-weight="700" fill="#0f172a">Measured Fault Coverage: 1-BG vs. 4-BG vs. 7-BG March C− (Icarus RTL Simulation)</text>',
        '<text x="26" y="51" font-size="11.5" fill="#475569">7-BG raises intra-word CFid from 0/741 (1-BG) &amp; 665/741 (4-BG) to 741/741; same-word RD_DISTURB stays 5/8 (requires double-read March C+).</text>',
    ]
    # legend
    for lx, col, lbl in [(640, "#94a3b8", "1-BG (bg0)"), (730, "#0284c7", "4-BG (bg0–3)"), (828, "#059669", "7-BG (bg0–6)")]:
        elems.append(f'<rect x="{lx}" y="60" width="10" height="10" rx="2" fill="{col}"/>')
        elems.append(f'<text x="{lx + 14}" y="69" font-size="10" fill="#334155">{lbl}</text>')

    for tick in range(5):
        pct = tick * 25
        yy = pad_t + ph - ph * (pct / 100.0)
        elems.append(f'<line x1="{pad_l}" y1="{yy:.1f}" x2="{pad_l + pw:.1f}" y2="{yy:.1f}" stroke="#e2e8f0" stroke-width="1"/>')
        elems.append(f'<text x="{pad_l - 8}" y="{yy + 4:.1f}" font-size="10" fill="#64748b" text-anchor="end">{pct}%</text>')

    for i, r in enumerate(rows):
        cx = pad_l + (i + 0.5) * gw
        inj = max(1, r["injected"])
        for j, (key, col) in enumerate([("bg1_detected", "#94a3b8"), ("bg4_detected", "#0284c7"), ("bg7_detected", "#059669")]):
            pct = r[key] / inj
            bh = ph * pct
            bx = cx + (j - 1.5) * bw
            by = pad_t + ph - bh
            elems.append(f'<rect x="{bx:.1f}" y="{by:.1f}" width="{bw - 1.5:.1f}" height="{max(bh, 1.5):.1f}" rx="2" fill="{col}"/>')
        short = r["fault_class"].replace("_all39", "").replace("_all56", "").replace("_all741", "").replace("_16", "").replace("_8", "").replace("ECC_parity_bits", "ECC_par").replace("MULTI_simul", "MULTI")
        elems.append(f'<text x="{cx:.1f}" y="{pad_t + ph + 16}" font-size="9.5" font-weight="600" fill="#1e293b" text-anchor="middle" transform="rotate(-28 {cx:.1f} {pad_t + ph + 16})">{short}</text>')
        elems.append(f'<text x="{cx:.1f}" y="{pad_t + ph + 56}" font-size="8.5" fill="#64748b" text-anchor="middle">{r["bg7_detected"]}/{r["injected"]}</text>')

    elems.append(f'<text x="26" y="{h - 14}" font-size="10" fill="#64748b">Source: build/fault_matrix.json (tb/mbist_fault_matrix_tb.sv). Counts beneath labels show 7-BG detected/injected. Test time @ 100 MHz (1,024w): 1-BG 163.8 µs, 4-BG 624.6 µs, 7-BG 1,085.4 µs.</text>')
    return f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {w} {h}" font-family="Inter, Segoe UI, Arial, sans-serif">{"".join(elems)}</svg>\n'


def svg_repair_scrub(rel: dict) -> str:
    w, h = 940, 380
    pad_l, pad_r, pad_t, pad_b = 70, 36, 72, 68
    pw, ph = w - pad_l - pad_r, h - pad_t - pad_b
    gap = 86
    cw = (pw - gap) / 2

    elems = [
        f'<rect width="{w}" height="{h}" fill="#f8fafc" rx="12"/>',
        '<text x="26" y="32" font-size="17" font-weight="700" fill="#0f172a">BISR Repair Envelope (Exact) &amp; LEO P(UE) vs. Scrub Interval (Analytical)</text>',
        '<text x="26" y="51" font-size="11.5" fill="#475569">Left: deterministic repairable defect count (healthy spares assumed). Right: Poisson analytical model with SCRUB_MAX_WAIT=64 bounding.</text>',
    ]

    # Left: Repair success matrix (NUM_SPARES in {0,1,2,4} vs k in 0..6 defective words)
    x0 = pad_l
    elems.append(f'<text x="{x0 + cw/2:.1f}" y="{pad_t - 8}" font-size="12" font-weight="700" fill="#1e293b" text-anchor="middle">Word-Level Repairability Matrix (k Defective Words)</text>')
    spares = [0, 1, 2, 4]
    ks = [0, 1, 2, 3, 4, 5, 6]
    cell_w = cw / len(ks)
    cell_h = ph / len(spares)
    for ri, s in enumerate(spares):
        ry = pad_t + ri * cell_h
        elems.append(f'<text x="{x0 - 10}" y="{ry + cell_h/2 + 4:.1f}" font-size="10.5" font-weight="700" fill="#334155" text-anchor="end">{s} sp</text>')
        for ci, k in enumerate(ks):
            rx = x0 + ci * cell_w
            ok = k <= s
            fill = "#059669" if (ok and k > 0) else "#cbd5e1" if k == 0 else "#dc2626"
            txt = "OK" if ok else "UNREP"
            tcol = "#ffffff" if (k > 0) else "#0f172a"
            elems.append(f'<rect x="{rx + 2:.1f}" y="{ry + 4:.1f}" width="{cell_w - 4:.1f}" height="{cell_h - 8:.1f}" rx="5" fill="{fill}"/>')
            elems.append(f'<text x="{rx + cell_w/2:.1f}" y="{ry + cell_h/2 + 4:.1f}" font-size="10" font-weight="700" fill="{tcol}" text-anchor="middle">{txt}</text>')
    for ci, k in enumerate(ks):
        rx = x0 + ci * cell_w + cell_w / 2
        elems.append(f'<text x="{rx:.1f}" y="{pad_t + ph + 18}" font-size="10" fill="#475569" text-anchor="middle">k={k}</text>')

    # Right: Analytical log10 P(UE, 10y) in harsh LEO vs worst-case BW overhead %
    x1 = pad_l + cw + gap
    elems.append(f'<text x="{x1 + cw/2:.1f}" y="{pad_t - 8}" font-size="12" font-weight="700" fill="#1e293b" text-anchor="middle">Harsh LEO 10-yr P(UE) vs. Scrub Interval (Analytical)</text>')
    sweep = rel["leo_interval_sweep"]
    log_min, log_max = -15.5, -11.0

    def sy(val: float) -> float:
        lv = max(log_min, min(log_max, math.log10(max(val, 1e-30))))
        return pad_t + ph - ph * (lv - log_min) / (log_max - log_min)

    for exp in range(-15, -10):
        yy = sy(10.0 ** exp)
        elems.append(f'<line x1="{x1}" y1="{yy:.1f}" x2="{x1 + cw:.1f}" y2="{yy:.1f}" stroke="#e2e8f0" stroke-width="1"/>')
        elems.append(f'<text x="{x1 - 8}" y="{yy + 4:.1f}" font-size="9.5" fill="#64748b" text-anchor="end">1e{exp}</text>')

    pts_idle, pts_wc = [], []
    for idx, pt in enumerate(sweep):
        px = x1 + cw * (idx + 0.5) / len(sweep)
        yi = sy(pt["ecc_scrub_idle_p_ue_10y"])
        yw = sy(pt["ecc_scrub_wc_p_ue_10y"])
        pts_idle.append(f"{px:.1f},{yi:.1f}")
        pts_wc.append(f"{px:.1f},{yw:.1f}")
        elems.append(f'<text x="{px:.1f}" y="{pad_t + ph + 16}" font-size="9.5" fill="#334155" text-anchor="middle">{pt["scrub_interval_cycles"]}</text>')
        elems.append(f'<text x="{px:.1f}" y="{pad_t + ph + 29}" font-size="8" fill="#64748b" text-anchor="middle">{pt["bw_overhead_worst_case_pct"]:.2f}%</text>')
    elems.append(f'<polyline points="{" ".join(pts_idle)}" fill="none" stroke="#0284c7" stroke-width="2.2" stroke-dasharray="5,3"/>')
    elems.append(f'<polyline points="{" ".join(pts_wc)}" fill="none" stroke="#dc2626" stroke-width="2.4"/>')
    for idx, pt in enumerate(sweep):
        px = x1 + cw * (idx + 0.5) / len(sweep)
        elems.append(f'<circle cx="{px:.1f}" cy="{sy(pt["ecc_scrub_idle_p_ue_10y"]):.1f}" r="3.5" fill="#0284c7"/>')
        elems.append(f'<circle cx="{px:.1f}" cy="{sy(pt["ecc_scrub_wc_p_ue_10y"]):.1f}" r="3.5" fill="#dc2626"/>')
    elems.append(f'<text x="{x1 + cw/2:.1f}" y="{pad_t + ph + 44}" font-size="9" fill="#475569" text-anchor="middle">scrub_interval (cycles) / worst-case BW overhead %</text>')
    elems.append(f'<line x1="{x1 + 8}" y1="{pad_t + 12}" x2="{x1 + 26}" y2="{pad_t + 12}" stroke="#0284c7" stroke-width="2.2" stroke-dasharray="5,3"/>')
    elems.append(f'<text x="{x1 + 30}" y="{pad_t + 15}" font-size="9.5" fill="#334155">Idle sweep</text>')
    elems.append(f'<line x1="{x1 + 98}" y1="{pad_t + 12}" x2="{x1 + 116}" y2="{pad_t + 12}" stroke="#dc2626" stroke-width="2.4"/>')
    elems.append(f'<text x="{x1 + 120}" y="{pad_t + 15}" font-size="9.5" fill="#334155">Bounded (MAX_WAIT=64)</text>')

    elems.append(f'<text x="26" y="{h - 14}" font-size="10" fill="#64748b">Source: scripts/tradeoff_analysis.py + build/reliability_pynq.json (analytical Poisson model; 1,024×39b @ 100 MHz, 1e6 FIT/Mbit LEO).</text>')
    return f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {w} {h}" font-family="Inter, Segoe UI, Arial, sans-serif">{"".join(elems)}</svg>\n'


def main() -> None:
    BUILD.mkdir(parents=True, exist_ok=True)
    ASSETS.mkdir(parents=True, exist_ok=True)
    ver = yosys_version()
    configs: list[dict] = []

    with tempfile.TemporaryDirectory() as td:
        base_dir = Path(td)
        extract_baseline(base_dir)
        g_a = run_yosys_generic(base_dir, GENERIC_SRCS_V1, None)
        x_a = run_yosys_xc7(base_dir, XC7_SRCS_V1, None)
        configs.append({
            "id": "A",
            "name": f"Baseline ({BASELINE_REF})",
            "short": "orig v1",
            "num_spares": 0,
            "generic": g_a,
            "xc7": x_a,
        })

    for cid, name, short, sp in [
        ("B", "v2 Enhanced MBIST + Recovery (0 spares)", "v2, 0 sp", 0),
        ("C", "v2 + BISR (1 spare)", "v2, 1 sp", 1),
        ("D", "v2 + BISR (2 spares)", "v2, 2 sp", 2),
        ("E", "v2 + BISR (4 spares)", "v2, 4 sp", 4),
    ]:
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            g = run_yosys_generic(ROOT, GENERIC_SRCS_V2, sp)
            x = run_yosys_xc7(ROOT, XC7_SRCS_V2, sp)
            _ = tmp
        configs.append({
            "id": cid,
            "name": name,
            "short": short,
            "num_spares": sp,
            "generic": g,
            "xc7": x,
        })

    test_durations_1024w_100mhz = {
        "v1_1bg_raw": {"march_cyc": 15360, "init_cyc": 0, "total_us": 153.60},
        "v2_1bg_plus_init": {"march_cyc": 15360, "init_cyc": 1024, "total_us": 163.84},
        "v2_4bg_plus_init": {"march_cyc": 61440, "init_cyc": 1024, "total_us": 624.64},
        "v2_7bg_plus_init": {"march_cyc": 107520, "init_cyc": 1024, "total_us": 1085.44},
    }

    payload = {
        "source": "measured_yosys_pre_pnr_plus_calculated_cycles",
        "yosys_version": ver,
        "baseline_ref": BASELINE_REF,
        "configs": configs,
        "test_durations_1024w_100mhz": test_durations_1024w_100mhz,
    }
    (BUILD / "tradeoffs.json").write_text(json.dumps(payload, indent=2) + "\n", encoding="utf-8")

    (ASSETS / "tradeoff_area_spares.svg").write_text(svg_area_spares(configs), encoding="utf-8")
    fm_path = BUILD / "fault_matrix.json"
    if fm_path.is_file():
        fm = json.loads(fm_path.read_text(encoding="utf-8"))
        (ASSETS / "tradeoff_fault_bg.svg").write_text(svg_fault_bg(fm), encoding="utf-8")
    rel_path = BUILD / "reliability_pynq.json"
    if rel_path.is_file():
        rel = json.loads(rel_path.read_text(encoding="utf-8"))
        (ASSETS / "tradeoff_repair_scrub.svg").write_text(svg_repair_scrub(rel), encoding="utf-8")

    print(f"Tool: {ver}")
    for c in configs:
        print(
            f"{c['id']}: {c['name']:<42} | "
            f"generic={c['generic']['cells']:5d} cells ({c['generic']['ffs']:4d} FF) | "
            f"xc7={c['xc7']['est_lcs']:4d} est LCs, {c['xc7']['ffs']:4d} FF, "
            f"{c['xc7']['ramb36e1']}xRAMB36E1 + {c['xc7']['ramb18e1']}xRAMB18E1"
        )


if __name__ == "__main__":
    main()
