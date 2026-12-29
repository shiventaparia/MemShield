# MemShield — IHP SG13G2 RTL-to-GDS Results (`chipflow` / LibreLane)

Measured from GitHub Actions runs [`52586739903`](https://github.com/shiventaparia/MemShield/actions/runs/52586739903) (commit `894517c`, build `run-20261229T183437.845552Z-ae007d3c0945`) and prior baseline [`52559496215`](https://github.com/shiventaparia/MemShield/actions/runs/52559496215) (commit `c198b77`), targeting open **IHP SG13G2 (`sg13g2_stdcell`)** via **LibreLane v3.0.19** (`pdk @ c4b8b4e5e7a0`, `chipflow 0.2.0.dev4`).

> **`signoff_ready: false`** — consistent with `chipflow`'s development contract. OpenRCX parasitics use the PDK rules without independent correlation, Icarus ignores SDF `TIMINGCHECK` entries (STA covers setup/hold), and no foundry submission bundle is produced.

![Routed IHP SG13G2 GDSII layout of MemShield](assets/memshield_gds.png)

## Revision Comparison (`c198b77` vs `894517c`, IHP SG13G2 @ `20.0 ns / 50 MHz`)

| Metric | `c198b77` (`52559496215`) | **`894517c` (`52586739903`, current `HEAD`)** | Delta |
| --- | ---: | ---: | ---: |
| Die area | `244,092 µm²` | **`251,791 µm²`** | `+3.15%` |
| Core area | `223,398 µm²` | **`230,890 µm²`** | `+3.35%` |
| Logic / FF / buffer cells (`util%`) | `8,333` (`58.234%`) | **`8,534`** (`58.279%`) | `+201` (`+41` pre-reg FFs) |
| Total wirelength | `325,172 µm` | **`332,979 µm`** | `+2.40%` |
| Power (`typ 1.20 V, 25 °C @ 50 MHz`) | `5.227 mW` | **`5.491 mW`** | `+5.05%` |
| `fast_1p32V_m40C` setup / hold (`Fmax`) | `+11.425 / +0.114 ns` (`116.62 MHz`) | **`+11.432 / +0.108 ns`** (`116.71 MHz`) | `+0.09 MHz` |
| `typ_1p20V_25C` setup / hold (`Fmax`) | `+11.261 / +0.292 ns` (`114.43 MHz`) | **`+9.703 / +0.288 ns`** (`97.11 MHz`) | `-17.32 MHz` |
| `slow_1p08V_125C` setup / hold (`Fmax`) | `+8.423 / +0.417 ns` (`86.38 MHz`) | **`+6.061 / +0.414 ns`** (`71.74 MHz`) | `-14.64 MHz` |
| `CTS_MAX_CAP` | `0.15 pF` | `0.06 pF` | both hit `clkbuf_0_clk/X` (`16 > 8`) |
| Required checks | `23 / 24` PASS | **`23 / 24` PASS** | unchanged (`signoff_ready: false`) |

*Tradeoff note:* Pre-registering `sa_bit_mask_q[38:0]`, `sa_addr_hit_q`, and `inj_rd_match_q` improved FPGA routing (`memshield_pynq_z2` `+0.826 → +1.054 ns` / `111.8 MHz`, `memshield_axil` `-33` LUTs, `memshield_bd_wrapper` `-34` LUTs / `10 → 8` logic levels) while modestly increasing ASIC area (`+3.15%`) and `slow`-corner delay (still `+6.06 ns` slack at `50 MHz`).

## Detailed Baseline Breakdown (`c198b77`, `52559496215`)

| Metric | Value |
| --- | ---: |
| Die bounding box | `484.785 × 503.505 µm` |
| Die area | **`244,092 µm²`** (`0.244 mm²`) |
| Core area | **`223,398 µm²`** (`472.80 × 472.50 µm`) |
| Logic / FF / buffer instances | **`8,333`** (`1,027` `sg13g2_dfrbpq_1` flip-flops, `1,113` hold buffers, `1,027` `tiehi`, `782` `buf_1`) |
| Fill & decap instances | `11,998` (`20,331` total instances) |
| Core utilization | **`58.234%`** |
| I/O ports | `84` (`clk`, `rst_n`, `82` constrained signal bits) |
| Routed signal nets / vias | `8,347` / `51,413` |
| Total wirelength | **`325,172 µm`** (`0.325 m`) |
| Total power (`typ 1.20 V, 25 °C @ 50 MHz`) | **`5.227 mW`** (`4.063 mW` internal, `1.158 mW` switching, `6.65 µW` leakage) |
| Worst IR drop (`VPWR`) | **`1.70 mV`** (avg `0.096 mV`) |

### Generic Yosys Synthesis Breakdown (`scripts/synth_generic.ys`, pre-mapping)

| Module | Generic cells | Notes |
| --- | ---: | --- |
| `prim_secded_39_32_enc` | `82` | Pure XOR tree (`82` `$_XOR_`) |
| `prim_secded_39_32_dec` | `236` | `127` XOR, `68` OR, `40` NOT, `1` AND |
| `memshield_top` (`DEPTH=16`) | `7,404` | `624` SRAM storage FFs + `397` ctrl/MBIST/scrub/rdata FFs (`1,021` FFs pre-CTS) |

## Three-Corner Static Timing (`chipflow` OpenSTA, `20.0 ns` / `50 MHz`)

Constraints: `period_ns = 20.0`, `clock_transition_ns = 0.15`, `clock_uncertainty_ns = 0.25`, input delay `1.0–4.0 ns` (`0.2 ns` transition), output delay `1.0–4.0 ns` (`6 fF` load). Parasitics: raw OpenRCX `nom` SPEF (`8,347 / 8,347` routed nets extracted) evaluated across fast/typ/slow Liberty corners.

| Corner | Setup slack (ns) | Hold slack (ns) | Setup skew (ns) | Achieved `Fmax` (MHz) | Slew vio | Cap vio | Fanout vio |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| `fast_1p32V_m40C` | `+11.425` | `+0.114` | `0.275` | **`116.62`** | `0` | `0` | `1` |
| `typ_1p20V_25C` | `+11.261` | `+0.292` | `0.272` | **`114.43`** | `0` | `0` | `1` |
| `slow_1p08V_125C` | **`+8.423`** | `+0.417` | `0.273` | **`86.38`** | `0` | `0` | `1` |

All six worst setup/hold slacks agree with LibreLane's internal OpenSTA within `10 ps` (`timing_crosscheck: PASS`).

## Verification Verdict (`23 / 24` Required Checks Passed)

| Check | Status | Details |
| --- | --- | --- |
| `toolchain`, `configuration` | **PASS** | LibreLane 3.0.19, `ihp-sg13g2 @ c4b8b4e5e7a0`, 10 tools fingerprinted |
| `rtl_tests` | **PASS** | `8/8` cases pass (`memshield_chipflow_tb.sv`) |
| `lint`, `mapped_netlist` | **PASS** | 0 lint errors/warnings, 0 latches, 0 unmapped cells |
| `routing`, `layout_xor`, `antenna`, `power_connectivity` | **PASS** | 0 violations across all checks |
| `drc` | **PASS** | KLayout `173` rule categories, **`0` markers**; Magic **`0` errors** |
| `lvs` | **PASS** | Netgen: **`Circuits match uniquely.`** |
| `flow_constraints`, `timing_coverage` | **PASS** | All `82` port bits constrained, `check_setup` clean across 3 corners |
| `parasitic_artifact`, `parasitic_units`, `parasitic_coverage` | **PASS** | Complete SPEF; all `8,347` routed nets extracted |
| `timing_setup`, `timing_hold` | **PASS** | Positive slack in all 3 corners (see table above) |
| `sdf_min`, `sdf_typ`, `sdf_max` | **PASS** | Valid SDF generated for all 3 corners |
| `routed_tests` | **PASS** | `8/8` cases pass in all 4 gate-level runs (`nodelay`, `sdf-min`, `sdf-typ`, `sdf-max`) |
| `sdf_annotation_probe` | **PASS** | Earliest output transition: `0 ps` (no SDF), `496 ps` (min), `740 ps` (typ), `1,163 ps` (max) |
| `timing_limits` | **FAIL** | Single violation across all 8,347 nets — see root-cause note below |
| `parasitic_validation` *(informational)* | MANUAL | Raw PDK OpenRCX rules; no independent correlation |

## Open Item: Root Cause of Single `timing_limits` Violation

From `stages/signoff/*/limits.rpt`:

```text
max fanout

Pin                                   Limit Fanout  Slack
---------------------------------------------------------
clkbuf_0_clk/X                            8     16     -8 (VIOLATED)
```

Every non-root clock net, every signal net, every max-slew limit, and every max-capacitance limit passes cleanly (`0` violations). The lone violation occurs because:

1. `sg13g2_stdcell` sets `default_max_fanout : 8` in Liberty.
2. With `1,027` flip-flops clustered in groups of `8` (`134` leaf buffers), OpenROAD `26Q4`'s `HTreeBuilder` / `LevelBuffering` selects `sg13g2_buf_16` as `clkbuf_0_clk` and collapses H-tree levels 1–3, attaching all `16` `clkbuf_4_*` (`sg13g2_buf_8`) buffers directly to `clkbuf_0_clk/X`.
3. `OpenROAD` `ClockDelayModel::maxLoad` evaluates Liberty `max_capacitance` (`4.8 pF` for `sg13g2_buf_16`) rather than `default_max_fanout` (or `CTS_MAX_CAP`), so `16 × 0.00842 pF = 0.135 pF` stays far below `4.8 pF` and level buffering leaves fanout `16` unsplit.

## Reproducibility

```sh
# With chipflow (noslacklabs/tapeout-automation) installed:
chipflow build chip.toml --json > build_chipflow.json
chipflow report . --format html --out chipflow_report.html
```

Or run the workflow [`.github/workflows/asic-chipflow.yml`](../.github/workflows/asic-chipflow.yml) via GitHub Actions `workflow_dispatch`.

## Known Signoff Blockers (`chipflow`)

- `parasitic_validation`: OpenRCX extraction rules are the PDK's; no independent silicon or field-solver correlation.
- `simulation`: Icarus ignores SDF `TIMINGCHECK` entries (`1,027` ignored); setup and hold are covered by static timing only.
- `development mode`: macro-only flow (no pad ring, SRAM hard macro, submission bundle, or foundry precheck).
