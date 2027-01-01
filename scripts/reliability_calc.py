#!/usr/bin/env python3
"""Analytical SER / MTTF / Scrubber-Sizing Calculator for MemShield SECDED(39,32).

Reports BOTH idle-array and starvation-bounded (SCRUB_MAX_WAIT) sweep periods,
host bandwidth overhead, worst-case detection/repair latency, exposure time,
double-bit accumulation probability P(UE), and triple-bit miscorrection rate.

NOTE: These are ANALYTICAL estimates from assumed FIT/Mbit radiation rates
and the Hsiao(39,32) error counts (scripts/secded_ref.py), NOT measured silicon
failure rates.
"""
from __future__ import annotations

import argparse
import json
import math
from pathlib import Path

CODE_BITS = 39
DATA_BITS = 32
HOURS_PER_YEAR = 8760.0
TRIPLE_MISCORR_FRAC = 9136.0 / 9139.0


def evaluate_regime(
    name: str,
    fit_per_mbit: float,
    depth: int,
    clk_mhz: float,
    scrub_interval: int,
    scrub_max_wait: int = 64,
    mission_years: float = 10.0,
) -> dict[str, float | str | int]:
    lam_bit = (fit_per_mbit * 1e-9) / 1e6
    t_mission_h = mission_years * HOURS_PER_YEAR

    unprot_rate_h = depth * DATA_BITS * lam_bit
    unprot_mttf_y = (1.0 / unprot_rate_h) / HOURS_PER_YEAR
    unprot_p_fail = -math.expm1(-unprot_rate_h * t_mission_h)

    pair_cnt = math.comb(CODE_BITS, 2)  # 741
    lam_word_2 = pair_cnt * (lam_bit ** 2)
    ecc_noscrub_p_ue = -math.expm1(-0.5 * depth * lam_word_2 * (t_mission_h ** 2))
    ecc_noscrub_mttf_y = math.sqrt(math.pi / (2.0 * depth * lam_word_2)) / HOURS_PER_YEAR

    # Idle-assumed sweep: each word takes (interval + 2) cycles (grant + wait)
    cyc_per_word_idle = scrub_interval + 2.0
    t_sweep_idle_s = (depth * cyc_per_word_idle) / (clk_mhz * 1e6)
    t_sweep_idle_h = t_sweep_idle_s / 3600.0
    bw_idle_pct = (2.0 / cyc_per_word_idle) * 100.0

    # Starvation-bounded worst-case sweep under continuous host traffic:
    # each word waits <= interval + SCRUB_MAX_WAIT + 3 (grant + wait + CE writeback)
    cyc_per_word_wc = scrub_interval + scrub_max_wait + 3.0
    t_sweep_wc_s = (depth * cyc_per_word_wc) / (clk_mhz * 1e6)
    t_sweep_wc_h = t_sweep_wc_s / 3600.0
    bw_wc_pct = (3.0 / cyc_per_word_wc) * 100.0

    # Steady-state double-bit UE probability: N * C(39,2) * lam^2 * T_sweep * T_mission
    ue_rate_idle_h = depth * pair_cnt * (lam_bit ** 2) * t_sweep_idle_h
    ue_rate_wc_h = depth * pair_cnt * (lam_bit ** 2) * t_sweep_wc_h
    p_ue_idle = -math.expm1(-ue_rate_idle_h * t_mission_h)
    p_ue_wc = -math.expm1(-ue_rate_wc_h * t_mission_h)

    triple_cnt = math.comb(CODE_BITS, 3)  # 9,139
    sdc3_rate_wc_h = depth * triple_cnt * (lam_bit ** 3) * (t_sweep_wc_h ** 2) * TRIPLE_MISCORR_FRAC

    return {
        "source": "analytical_model",
        "regime": name,
        "fit_per_mbit": fit_per_mbit,
        "depth_words": depth,
        "clk_mhz": clk_mhz,
        "scrub_interval_cycles": scrub_interval,
        "scrub_max_wait_cycles": scrub_max_wait,
        "sweep_idle_ms": t_sweep_idle_s * 1e3,
        "sweep_worst_case_ms": t_sweep_wc_s * 1e3,
        "bw_overhead_idle_pct": bw_idle_pct,
        "bw_overhead_worst_case_pct": bw_wc_pct,
        "mean_exposure_wc_ms": 0.5 * t_sweep_wc_s * 1e3,
        "unprot_mttf_years": unprot_mttf_y,
        "unprot_p_fail_10y": unprot_p_fail,
        "ecc_noscrub_mttf_years": ecc_noscrub_mttf_y,
        "ecc_noscrub_p_ue_10y": ecc_noscrub_p_ue,
        "ecc_scrub_idle_p_ue_10y": p_ue_idle,
        "ecc_scrub_wc_p_ue_10y": p_ue_wc,
        "sdc3_wc_rate_per_hour": sdc3_rate_wc_h,
    }


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--depth", type=int, default=1024)
    ap.add_argument("--clk-mhz", type=float, default=100.0)
    ap.add_argument("--scrub-interval", type=int, default=1000)
    ap.add_argument("--scrub-max-wait", type=int, default=64)
    ap.add_argument("--mission-years", type=float, default=10.0)
    ap.add_argument("--json-out", type=Path, default=None)
    args = ap.parse_args()

    regimes = [
        ("Terrestrial SRAM (typ)", 1_000.0),
        ("High-alt / Automotive", 10_000.0),
        ("Harsh LEO Radiation", 1_000_000.0),
    ]
    results = [
        evaluate_regime(name, fit, args.depth, args.clk_mhz, args.scrub_interval,
                        args.scrub_max_wait, args.mission_years)
        for name, fit in regimes
    ]
    sweep_intervals = [0, 64, 256, 1000, 4000, 16000]
    sweep_curve = [
        evaluate_regime("Harsh LEO Radiation", 1_000_000.0, args.depth, args.clk_mhz,
                        iv, args.scrub_max_wait, args.mission_years)
        for iv in sweep_intervals
    ]

    print(
        f"MemShield SECDED(39,32) Analytical Reliability Model "
        f"(DEPTH={args.depth}, f={args.clk_mhz:.1f} MHz, interval={args.scrub_interval}, "
        f"SCRUB_MAX_WAIT={args.scrub_max_wait}, mission={args.mission_years:.0f} yr)"
    )
    print(f"Idle sweep = {results[0]['sweep_idle_ms']:.3f} ms (BW {results[0]['bw_overhead_idle_pct']:.3f}%) | "
          f"Worst-case bounded sweep = {results[0]['sweep_worst_case_ms']:.3f} ms "
          f"(BW {results[0]['bw_overhead_worst_case_pct']:.3f}%)\n")
    hdr = f"{'Regime':<24} {'FIT/Mb':>9} {'Unprot P(SDC)':>14} {'NoScrub P(UE)':>14} {'Idle P(UE)':>12} {'Bounded P(UE)':>14}"
    print(hdr)
    print("-" * len(hdr))
    for r in results:
        print(
            f"{r['regime']:<24} {r['fit_per_mbit']:>9.0f} "
            f"{r['unprot_p_fail_10y']:>14.3e} "
            f"{r['ecc_noscrub_p_ue_10y']:>14.3e} "
            f"{r['ecc_scrub_idle_p_ue_10y']:>12.3e} "
            f"{r['ecc_scrub_wc_p_ue_10y']:>14.3e}"
        )

    if args.json_out:
        args.json_out.parent.mkdir(parents=True, exist_ok=True)
        payload = {"regimes": results, "leo_interval_sweep": sweep_curve}
        args.json_out.write_text(json.dumps(payload, indent=2) + "\n", encoding="utf-8")


if __name__ == "__main__":
    main()
