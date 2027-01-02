# MemShield v2 Reliability & Scrubber-Sizing Analysis

Reproduced by [`scripts/reliability_calc.py`](../scripts/reliability_calc.py) (`make reliability`, writes `build/reliability_pynq.json`). All probabilities and rates below are **analytical Poisson model estimates**, clearly separated from measured RTL simulation checks.

## Analytical Model (Idle vs. Starvation-Bounded)

For a `DEPTH`-word Hsiao SECDED `(39,32)` SRAM array exposed to independent per-bit soft errors ($\lambda_{\text{bit}} = \text{FIT/Mb} \times 10^{-15}\ \text{failures/h}$):

- **Idle sweep period:** $T_{\text{idle}} = N \cdot (\text{interval} + 2) / f_{\text{clk}}$
- **Starvation-bounded worst-case sweep period** under sustained host reads (`SCRUB_MAX_WAIT = 64`, 3 cycles per forced CE scrub step):
  $$T_{\text{wc}} = N \cdot (\max(\text{interval}, \text{SCRUB\_MAX\_WAIT}) + 3) / f_{\text{clk}}$$
- **Unprotected 32-bit array:** $\lambda_{\text{unprot}} = N \cdot 32 \cdot \lambda_{\text{bit}}$, $P_{\text{SDC}}(T) = 1 - e^{-\lambda_{\text{unprot}} T}$
- **SECDED `(39,32)` without scrubbing:** $P_{\text{UE,no-scrub}}(T) \approx 1 - \exp(-\tfrac{1}{2} N \binom{39}{2} \lambda_{\text{bit}}^2 T^2)$
- **SECDED `(39,32)` with scrubbing:** $\lambda_{\text{UE}} \approx N \cdot 741 \cdot \lambda_{\text{bit}}^2 \cdot T_{\text{sweep}}$, $P_{\text{UE}}(T) = 1 - e^{-\lambda_{\text{UE}} T}$
- **Triple-bit silent miscorrection rate** (using exact measured fraction `9,136 / 9,139` from `scripts/secded_ref.py`): $\lambda_{\text{SDC3}} \approx N \binom{39}{3} \lambda_{\text{bit}}^3 T_{\text{sweep}}^2 \cdot \frac{9136}{9139}$

## PYNQ-Z2 4 KiB Array (`DEPTH = 1,024`, `f = 100 MHz`, `interval = 1,000`, `SCRUB_MAX_WAIT = 64`, 10-yr mission)

- **Idle sweep period:** `10.260 ms` (`0.200%` idle BW overhead)
- **Worst-case bounded sweep period:** `10.926 ms` (`0.281%` BW overhead; mean exposure `5.463 ms`)

| Regime | `FIT/Mbit` | Unprot. `P(SDC, 10y)` | No-Scrub `P(UE, 10y)` | Idle Scrub `P(UE, 10y)` | Bounded Scrub `P(UE, 10y)` | Bounded `SDC3/h` |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Terrestrial SRAM (typ) | `1,000` | `2.866e-03` | `2.911e-09` | `1.894e-19` | `2.017e-19` | `8.617e-41` |
| High-alt / Automotive | `10,000` | `2.830e-02` | `2.911e-07` | `1.894e-17` | `2.017e-17` | `8.617e-38` |
| Harsh LEO Radiation | `1,000,000` | `9.433e-01` | `2.907e-03` | `1.894e-13` | `2.017e-13` | `8.617e-32` |

## Harsh LEO Scrub-Interval Trade-Off (`1,024 × 39b @ 100 MHz`, `1e6 FIT/Mb`)

| `scrub_interval` (cyc) | Idle Sweep (ms) | Bounded Sweep (ms) | Idle BW (%) | Bounded BW (%) | Bounded `P(UE, 10y)` |
| ---: | ---: | ---: | ---: | ---: | ---: |
| `0` | `0.020` | `0.686` | `100.00%` | `4.48%` | `1.267e-14` |
| `64` | `0.676` | `1.341` | `3.03%` | `2.29%` | `2.477e-14` |
| `256` | `2.642` | `3.308` | `0.78%` | `0.93%` | `6.107e-14` |
| `1,000` | `10.260` | `10.926` | `0.20%` | `0.28%` | `2.017e-13` |
| `4,000` | `40.980` | `41.646` | `0.05%` | `0.07%` | `7.689e-13` |
| `16,000` | `163.860` | `164.526` | `0.01%` | `0.02%` | `3.038e-12` |

*Note:* When `interval = 0`, an idle bus scrubs back-to-back (`100%` idle utilization), whereas under continuous host traffic `SCRUB_MAX_WAIT = 64` caps scrub preemption to `3 / 67 = 4.48%` host bandwidth.

![BISR repair envelope and analytical LEO P(UE) sweep](assets/tradeoff_repair_scrub.svg)

## Measured Simulation Telemetry (Separate from Analytical Model)

In `memshield_sys_tb.sv` (Icarus Verilog, `DEPTH = 16`, `SCRUB_MAX_WAIT = 64`):
- Sustained back-to-back host reads (`1,457` reads, `0` data errors): scrubber completed **`2` full passes** with maximum host stall **`3` cycles** (`ST_IDLE` + `ST_SCRUB_WAIT` + `ST_SCRUB_WB`).
- `CSR_SCRUB_DEFER_MAX` recorded exact high-water mark **`64`**.
- Adaptive scrubbing (`adaptive_en=1`) tightened `scrub_eff_interval` on CE bursts and relaxed on clean sweeps; `ce_thresh_hit` and `repeat_err_flag` triggered accurately; `IRQ_MASK[0]` suppressed `irq_ce`.

> **Model limitations:** Assumes independent SEUs without correlated multi-bit physical upsets (MCUs) across adjacent columns; physical bit interleaving or BCH/RS coding is required against correlated strikes.
