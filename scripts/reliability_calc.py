#!/usr/bin/env python3
"""Analytical SER / MTTF / Scrubber-Sizing Calculator for MemShield SECDED(39,32).

Computes double-bit accumulation hazard (UE), triple-bit miscorrection risk,
scrubber bandwidth overhead, and recommended SCRUB_INTERVAL CSR values across
terrestrial, industrial/automotive, and space-radiation environments.

Usage:
    python3 scripts/reliability_calc.py
    python3 scripts/reliability_calc.py --depth 1024 --clk-mhz 100 --json-out build/reliability.json
"""
from __future__ import annotations

import argparse
import json
import math
from pathlib import Path

CODE_BITS = 39
DATA_BITS = 32
HOURS_PER_YEAR = 8760.0
# Exact measured Hsiao(39,32) triple-bit miscorrection fraction (scripts/secded_ref.py)
TRIPLE_MISCORR_FRAC = 9136.0 / 9139.0


def evaluate_regime(
    name: str,
    fit_per_mbit: float,
    depth: int,
    clk_mhz: float,
    scrub_interval: int,
    mission_years: float = 10.0,
) -> dict[str, float | str | int]:
    """Compare unprotected, ECC-only, and ECC+scrubbing over mission_years."""
    # Per-bit upset rate in failures/hour (1 FIT = 1e-9 failures/hour)
    lam_bit = (fit_per_mbit * 1e-9) / 1e6
    t_mission_h = mission_years * HOURS_PER_YEAR

    # Unprotected 32-bit array: any single-bit flip is Silent Data Corruption (SDC)
    unprot_rate_h = depth * DATA_BITS * lam_bit
    unprot_mttf_y = (1.0 / unprot_rate_h) / HOURS_PER_YEAR
    unprot_p_fail = -math.expm1(-unprot_rate_h * t_mission_h)

    # ECC without scrubbing: accumulated 2nd hit in same 39b word -> UE over mission
    # Exact small-rate integral: int_0^T N * C(39,2) * lam^2 * t dt = N * 741 * lam^2 * T^2 / 2
    pair_cnt = math.comb(CODE_BITS, 2)  # 741
    lam_word_2 = pair_cnt * (lam_bit ** 2)
    ecc_noscrub_p_ue = -math.expm1(-0.5 * depth * lam_word_2 * (t_mission_h ** 2))
    # Median-free mean time to UE without scrubbing: sqrt(pi / (2 * N * 741 * lam^2))
    ecc_noscrub_mttf_y = math.sqrt(math.pi / (2.0 * depth * lam_word_2)) / HOURS_PER_YEAR

    # ECC with periodic MemShield scrubbing:
    # One sweep visits `depth` words; each word takes ~(scrub_interval + 2) idle cycles.
    cycles_per_word = scrub_interval + 2.0
    t_sweep_s = (depth * cycles_per_word) / (clk_mhz * 1e6)
    t_sweep_h = t_sweep_s / 3600.0
    bw_overhead_pct = (2.0 / cycles_per_word) * 100.0

    # Mean exposure window between upsets in same word is T_sweep (worst-case bounded by T_sweep;
    # average age of an uncorrected single-bit fault is T_sweep / 2).
    # Steady-state double-bit UE rate ~= N * 741 * lam^2 * (T_sweep / 2)
    # Wait: P(2nd bit hits during same sweep before scrub) = 39 * lam * (T_sweep/2) * 38 * lam * T_mission
    # = N * C(39,2) * lam^2 * T_sweep * T_mission
    # Factor of 1/2 canceled by ordered pair (i,j) vs (j,i): 39 * 38 * (1/2) = 741.
    ue_rate_scrub_h = depth * pair_cnt * (lam_bit ** 2) * t_sweep_h
    ecc_scrub_p_ue = -math.expm1(-ue_rate_scrub_h * t_mission_h)
    ecc_scrub_mttf_y = (1.0 / ue_rate_scrub_h) / HOURS_PER_YEAR if ue_rate_scrub_h > 0 else float("inf")

    # Triple-bit silent miscorrection rate during the same scrub window
    # rate ~= N * C(39,3) * lam^3 * T_sweep^2 * TRIPLE_MISCORR_FRAC
    triple_cnt = math.comb(CODE_BITS, 3)  # 9,139
    sdc3_rate_h = depth * triple_cnt * (lam_bit ** 3) * (t_sweep_h ** 2) * TRIPLE_MISCORR_FRAC

    # Note: improvement factor in mission UE probability vs no-scrub
    gain_vs_noscrub = (ecc_noscrub_p_ue / ecc_scrub_p_ue) if ecc_scrub_p_ue > 0 else float("inf")

    return {
        "regime": name,
        "fit_per_mbit": fit_per_mbit,
        "depth_words": depth,
        "clk_mhz": clk_mhz,
        "scrub_interval_cycles": scrub_interval,
        "sweep_ms": t_sweep_s * 1e3,
        "bw_overhead_pct": bw_overhead_pct,
        "unprot_mttf_years": unprot_mttf_y,
        "unprot_p_fail_10y": unprot_p_fail,
        "ecc_noscrub_mttf_years": ecc_noscrub_mttf_y,
        "ecc_noscrub_p_ue_10y": ecc_noscrub_p_ue,
        "ecc_scrub_mttf_years": ecc_scrub_mttf_y,
        "ecc_scrub_p_ue_10y": ecc_scrub_p_ue,
        "sdc3_rate_per_hour": sdc3_rate_h,
        "ue_reduction_vs_noscrub": gain_vs_noscrub,
    }


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--depth", type=int, default=1024, help="Memory depth in 32-bit words")
    ap.add_argument("--clk-mhz", type=float, default=100.0, help="Clock frequency in MHz")
    ap.add_argument("--scrub-interval", type=int, default=1000, help="CSR SCRUB_INTERVAL cycles")
    ap.add_argument("--mission-years", type=float, default=10.0)
    ap.add_argument("--json-out", type=Path, default=None)
    args = ap.parse_args()

    regimes = [
        ("Terrestrial SRAM (typ)", 1_000.0),
        ("High-alt / Automotive", 10_000.0),
        ("Harsh LEO Radiation", 1_000_000.0),
    ]
    results = [
        evaluate_regime(name, fit, args.depth, args.clk_mhz, args.scrub_interval, args.mission_years)
        for name, fit in regimes
    ]

    print(
        f"MemShield SECDED(39,32) Reliability Analysis "
        f"(DEPTH={args.depth} [{args.depth*4} B], f={args.clk_mhz:.1f} MHz, "
        f"SCRUB_INTERVAL={args.scrub_interval}, mission={args.mission_years:.0f} yr)"
    )
    print(f"Scrub sweep time = {results[0]['sweep_ms']:.3f} ms | "
          f"Idle BW overhead = {results[0]['bw_overhead_pct']:.3f}%\n")
    hdr = f"{'Regime':<24} {'FIT/Mb':>9} {'NoECC MTTF':>12} {'ECC-only P(UE)':>15} {'Scrub P(UE)':>13} {'Reduction':>11}"
    print(hdr)
    print("-" * len(hdr))
    for r in results:
        print(
            f"{r['regime']:<24} {r['fit_per_mbit']:>9.0f} "
            f"{r['unprot_mttf_years']:>10.2e} y "
            f"{r['ecc_noscrub_p_ue_10y']:>15.3e} "
            f"{r['ecc_scrub_p_ue_10y']:>13.3e} "
            f"{r['ue_reduction_vs_noscrub']:>10.2e}x"
        )

    if args.json_out:
        args.json_out.parent.mkdir(parents=True, exist_ok=True)
        args.json_out.write_text(json.dumps(results, indent=2), encoding="utf-8")


if __name__ == "__main__":
    main()
