# MemShield — IHP SG13G2 RTL-to-GDS Results (`chipflow` / LibreLane)

The archived baselines come from GitHub Actions runs [`52586739903`](https://github.com/shiventaparia/MemShield/actions/runs/52586739903) (commit `894517c`, build `run-20261229T183437.845552Z-ae007d3c0945`) and prior baseline [`52559496215`](https://github.com/shiventaparia/MemShield/actions/runs/52559496215) (commit `c198b77`), targeting open **IHP SG13G2 (`sg13g2_stdcell`)** via **LibreLane v3.0.19** (`pdk @ c4b8b4e5e7a0`, `chipflow 0.2.0.dev4`).

> **`signoff_ready: false`** — consistent with `chipflow`'s development contract. OpenRCX parasitics use the PDK rules without independent correlation, Icarus ignores SDF `TIMINGCHECK` entries (STA covers setup/hold), and no foundry submission bundle is produced.

## Clock tree comparison

**24 of 24 required checks passed** in the [local chipflow build](reports/sg13g2-15eb45d.json). The command returned exit code 0. KLayout reported zero markers across 173 categories, Magic reported zero errors and Netgen matched the circuits uniquely. Layout XOR, antenna and power connectivity checks passed. OpenRCX extracted all 8,543 routed nets. OpenSTA reported zero setup, hold, slew, capacitance and fanout violations at each corner.

All eight chipflow cases passed on RTL and in each of four routed runs. The SDF probe recorded the earliest output changes at 0 ps (no delays), 524 ps (min), 764 ps (typ) and 1,203 ps (max). Icarus ignored 1,069 timing checks, so the setup and hold results come from STA.

The isolated Linux build `run-20261230T221909.733442Z-16a2ac89d7a8` used the [inputs at `15eb45d`](https://github.com/shiventaparia/MemShield/tree/15eb45d), matching the RTL at `894517c`. Both builds use [chipflow `dc25931`](https://github.com/noslacklabs/tapeout-automation/tree/dc25931050432543ca2094a08e32d20db60f7f99), OpenROAD 26Q4 and OpenSTA 3.1.0. The workflow pins this version because upstream renamed the command to `chipauto`.

| Metric | `894517c` archived route | `15eb45d` local route |
| --- | ---: | ---: |
| Required checks passed | 23/24 | **24/24** |
| Clock sinks / leaf buffers | 1,069 / 142 | 1,069 / 142 |
| CTS buffers | 191 | 195 |
| Direct loads on `clkbuf_0_clk/X` (limit 8) | **16** | **4** |
| Largest load count across CTS buffer outputs | 16 | 8 |
| Fanout violations, fast / typical / slow | 1 / 1 / 1 | **0 / 0 / 0** |
| Fast setup / hold (ns) | +11.4320 / +0.1076 | +11.4417 / +0.1074 |
| Typical setup / hold (ns) | +9.7025 / +0.2877 | +9.8196 / +0.2874 |
| Slow setup / hold (ns) | +6.0612 / +0.4138 | +6.2645 / +0.3792 |
| Logic / FF / buffer cells | 8,534 | 8,538 |
| Total wire length (µm) | 332,979 | 333,067 |
| Estimated power at 50 MHz (mW) | 5.491 | 5.512 |

The one physical configuration change is `CTS_DISTANCE_BETWEEN_BUFFERS = 180` µm. LibreLane passes `-distance_between_buffers 180.0` to OpenROAD. The routed root now drives four `sg13g2_buf_8` instances at level 2. Each drives four level-4 branches. The change adds about 0.4% estimated power and reduces slow-corner hold slack by 0.035 ns. All three hold slacks stay positive. Spacing is a physical tuning parameter, so rerun the fanout checks after any floorplan, tool or RTL change.

**Baseline replay.** OpenSTA reread the final netlist, nominal SPEF and configuration SDC from [artifact `18171789641`](https://github.com/shiventaparia/MemShield/actions/runs/52586739903/artifacts/18171789641). The three `summary.txt` and three `limits.rpt` files matched the archive byte for byte. The generated input SDC for both routes has SHA-256 `7bd296fb1190bb6944ffc345041d1adfe7671a3afc613ecd4212689cc328fdd3`. No design constraints, Liberty limits or checkers changed.

## Archived layout at `894517c`

![Routed IHP SG13G2 GDSII layout of MemShield](assets/memshield_gds.png)

## Revision Comparison (`c198b77` vs `894517c`, IHP SG13G2 @ `20.0 ns / 50 MHz`)

| Metric | `c198b77` (`52559496215`) | **`894517c` (`52586739903`)** | Delta |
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

## Three-Corner Static Timing (`c198b77`, `chipflow` OpenSTA, `20.0 ns` / `50 MHz`)

Constraints: `period_ns = 20.0`, `clock_transition_ns = 0.15`, `clock_uncertainty_ns = 0.25`, input delay `1.0–4.0 ns` (`0.2 ns` transition), output delay `1.0–4.0 ns` (`6 fF` load). Parasitics: raw OpenRCX `nom` SPEF (`8,347 / 8,347` routed nets extracted) evaluated across fast/typ/slow Liberty corners.

| Corner | Setup slack (ns) | Hold slack (ns) | Setup skew (ns) | Achieved `Fmax` (MHz) | Slew vio | Cap vio | Fanout vio |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| `fast_1p32V_m40C` | `+11.425` | `+0.114` | `0.275` | **`116.62`** | `0` | `0` | `1` |
| `typ_1p20V_25C` | `+11.261` | `+0.292` | `0.272` | **`114.43`** | `0` | `0` | `1` |
| `slow_1p08V_125C` | **`+8.423`** | `+0.417` | `0.273` | **`86.38`** | `0` | `0` | `1` |

All six worst setup/hold slacks agree with LibreLane's internal OpenSTA within `10 ps` (`timing_crosscheck: PASS`).

## Verification Verdict for `c198b77` (`23 / 24` Required Checks Passed)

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

## Archived `timing_limits` violation

From `stages/signoff/*/limits.rpt`:

```text
max fanout

Pin                                   Limit Fanout  Slack
---------------------------------------------------------
clkbuf_0_clk/X                            8     16     -8 (VIOLATED)
```

The `sg13g2_stdcell` Liberty default is eight loads. With `CTS_MAX_CAP` at either 0.15 or 0.06 pF, both earlier builds left 16 branches directly on the root. The 1,027 sinks and 134 leaf buffers in the original analysis describe `c198b77`. The `894517c` build has 1,069 sinks and 142 leaf buffers.

In [LibreLane 3.0.19](https://github.com/librelane/librelane/blob/3.0.19/librelane/scripts/openroad/cts.tcl), `CTS_MAX_CAP` controls clock-buffer characterization. It does not impose a branch count. The archived `sg13g2_buf_16` root drove 16 `sg13g2_buf_8` inputs with about 0.137 pF aggregate pin capacitance at the typical corner (16 × 0.00856578 pF), well below its 4.8 pF Liberty capacitance limit, while exceeding the separate fanout limit.

## Reproducibility

```sh
# Run from the MemShield root with Nix and flakes available.
git clone --no-checkout https://github.com/noslacklabs/tapeout-automation.git .chipflow
git -C .chipflow checkout --detach dc25931050432543ca2094a08e32d20db60f7f99
.chipflow/scripts/setup-open-toolchain.sh "$PWD/../chipflow-open"
. "$PWD/../chipflow-open/env.sh"
chipflow build chip.toml --json > build_chipflow.json
chipflow report . --format html --out chipflow_report.html
```

Inspect `build_chipflow.json`, the build's `result.json` and `stages/signoff/*/summary.txt`. Each completed corner must have `done 1` and zero `fanout_vio`, `slew_vio`, `cap_vio`, `setup_vio` and `hold_vio`. The final `nl/memshield_top.nl.v` shows which buffers connect directly to `clknet_0_clk`.

Alternatively, run the workflow [`.github/workflows/asic-chipflow.yml`](../.github/workflows/asic-chipflow.yml) via GitHub Actions `workflow_dispatch`.

## Scope of the development checks

The archived and revised LibreLane final warning summaries match. Global placement reports the high-fanout clock **before CTS**. The flow also flags unsupported LEF58 enclosure syntax, a missing critical disconnected-pin metric and an unset long-wire threshold. It warns about clock-wire repair length, a deprecated RCX option, the absence of a macro grid target and missing voltage-source locations for IR drop. These warnings remain visible in the logs. The required chipflow checks do not establish foundry qualification.

## Known Signoff Blockers (`chipflow`)

- `parasitic_validation`: OpenRCX extraction rules are the PDK's; no independent silicon or field-solver correlation. Replaying the same SPEF through OpenSTA validates repeatability only, **not** independent extraction accuracy.
- `simulation`: Icarus ignores SDF `TIMINGCHECK` entries (`1,027` at `c198b77`, `1,069` at `894517c`); setup and hold are covered by static timing only.
- `development mode`: macro-only flow (no pad ring, SRAM hard macro, submission bundle, or foundry precheck).

## v2 Measured IHP SG13G2 Physical Run (`ff0ff65`, Actions Run `53275785172`)

Dispatched via [`.github/workflows/asic-chipflow.yml`](../.github/workflows/asic-chipflow.yml) on exact commit `ff0ff65` (`memshield_top`, `NUM_SPARES=2`, `18×39b` exact-depth FF SRAM, 7-BG March C−, BISR/BIRA, scrubber v2, bank 0 + bank 1 CSRs, `CTS_DISTANCE_BETWEEN_BUFFERS = 180` µm, `20.0 ns / 50 MHz`). Build: `run-20270102T090403.396675Z-e502360b2c35` ([JSON report](reports/sg13g2-ff0ff65.json)). **`signoff_ready: false`**.

**`23 / 24` required checks PASSED** (`flow_errors: []`, `stage_errors: {}`, `0` DRC errors, Netgen LVS matched uniquely, `0` antenna/routing/XOR/power violations, all `8/8 × 4` routed gate-level + SDF sims passed, `0` setup/hold/cap violations across all 3 corners). **Clock tree (`clkbuf_0_clk/X`) stayed clean** despite `+40.2%` die growth!

| Metric | Archived `15eb45d` (v1) | **Measured `ff0ff65` (v2 + BISR, 2 sp)** | Delta |
| --- | ---: | ---: | ---: |
| Required checks passed | **`24/24`** | `23/24` (`timing_limits` only) | `-1` (data-net repair) |
| Die area | `251,791 µm²` | **`352,968 µm²`** | `+40.2%` |
| Core area | `230,890 µm²` | **`327,125 µm²`** | `+41.7%` |
| Logic / FF / buffer cells (`util%`) | `8,538` | **`13,211`** (`57.961%`, `30,799` incl. fill/decap) | `+54.7%` |
| Total wirelength | `333,067 µm` | **`560,633 µm`** | `+68.3%` |
| Power (`typ 1.20 V, 25 °C @ 50 MHz`) | `5.512 mW` | **`8.273 mW`** | `+50.1%` |
| `fast_1p32V_m40C` setup / hold (`Fmax`) | `+11.442 / +0.107 ns` | **`+11.403 / +0.114 ns`** (`116.32 MHz`) | `-0.039 ns` |
| `typ_1p20V_25C` setup / hold (`Fmax`) | `+9.820 / +0.287 ns` | **`+9.017 / +0.300 ns`** (`91.05 MHz`) | `-0.803 ns` |
| `slow_1p08V_125C` setup / hold (`Fmax`) | `+6.265 / +0.379 ns` (`72.80 MHz`) | **`+4.938 / +0.324 ns`** (`66.39 MHz`) | `-6.41 MHz` |
| `slew_vio` / `cap_vio` / `fanout_vio` (slow) | `0 / 0 / 0` | `4 / 0 / 1` (fast & typ: `0 / 0 / 1`) | post-CTS data nets |

*Exact `timing_limits` failures from `stages/signoff/*/limits.rpt` (not clock tree):*
- `max fanout` (all 3 corners): `fanout612/X` (`sg13g2_buf_1` driving `_03105_`) has fanout `9` vs. Liberty limit `8` (`-1`).
- `max slew` (`slow_1p08V_125C` only): `_09532_/Y` (`sg13g2_nor4_1` driving `fanout767/768/770`) has slew `2.72 ns` vs. limit `2.51 ns` (`-0.21 ns`).

![Routed IHP SG13G2 GDSII layout of MemShield v2 (`ff0ff65`, run `53275785172`; same `352,968 µm²` die footprint as `5d54b62`)](assets/memshield_v2_gds.png)

## v2 Repair-Margin Tuning Run (`091d2b2`, Actions Run `53280004860`)

Commit `091d2b2` added LibreLane-supported repair margins (`PL_RESIZER_MAX_SLEW_MARGIN = 35`, `GRT_DESIGN_REPAIR_MAX_SLEW_PCT = 30`, `GRT_DESIGN_REPAIR_MAX_CAP_PCT = 25`, `GRT_DESIGN_REPAIR_MAX_WIRE_LENGTH = 200`) without altering Liberty limits or checkers. Build: `run-20270102T094445.650868Z-d2b7e0a320ce` ([JSON report](reports/sg13g2-091d2b2.json)). **`signoff_ready: false`**.

**All 4 slow-corner slew violations were eliminated (`4 → 0`)** at a cost of `+5` cells (`+0.003 mW`), keeping **`23 / 24` required checks PASSED** (`flow_errors: []`, `stage_errors: {}`, `warnings: []`, `0` DRC, LVS unique match, `0` antenna/routing/XOR/power violations, `8/8 × 4` routed SDF sims passed, `0` setup/hold/slew/cap violations across all 3 corners). Only `1` data-net `fanout_vio` remained at all 3 corners.

## v2 Clean 24/24 IHP SG13G2 Physical Run (`5d54b62`, Actions Run `53286863259`)

Commit `5d54b62` additionally enabled post-GPL `PL_RESIZER_MAX_CAP_MARGIN = 30`, `PL_RESIZER_MAX_WIRE_LENGTH = 200`, and preserved inserted repeaters during setup timing passes (`PL_RESIZER_SETUP_BUFFER_REMOVAL = false`, `GRT_RESIZER_SETUP_BUFFER_REMOVAL = false`), with **no changes to Liberty limits, SDC constraints, or checkers**. Build: `run-20270102T105124.671165Z-e983df0849dc` ([JSON report](reports/sg13g2-5d54b62.json)). **`exit_code: 0`, `verdict: PASS`, `signoff_ready: false`**.

**All `24 / 24` required development checks PASSED** (`toolchain`, `configuration`, `rtl_tests`, `lint`, `mapped_netlist`, `routing`, `layout_xor`, `drc`, `lvs`, `antenna`, `power_connectivity`, `flow_constraints`, `parasitic_artifact`, `parasitic_units`, `parasitic_coverage`, `timing_coverage`, `timing_setup`, `timing_hold`, **`timing_limits`**, `sdf_min`, `sdf_typ`, `sdf_max`, `timing_crosscheck`, `routed_tests`, `sdf_annotation_probe`), with `flow_errors: []`, `stage_errors: {}`, `warnings: []`, and `0` setup/hold/slew/cap/fanout violations across all three corners. `parasitic_validation` remains `MANUAL` (PDK OpenRCX rules without independent correlation).

| Metric | `ff0ff65` (`53275785172`) | `091d2b2` (`53280004860`) | **`5d54b62` (`53286863259`)** | Delta (`5d54b62` vs `ff0ff65`) |
| --- | ---: | ---: | ---: | ---: |
| Required checks passed | `23/24` | `23/24` | **`24/24` (`exit 0`)** | **all checks clean** |
| Die / core area (µm²) | `352,968 / 327,125` | `352,968 / 327,125` | **`352,968 / 327,125`** | `0%` |
| Logic / FF / buffer cells (`util%`) | `13,211` (`57.961%`) | `13,216` (`57.972%`) | **`13,833`** (`59.779%`) | `+622` cells (`+4.7%`) |
| Total wirelength (µm) | `560,633` | `560,793` | **`551,911`** | **`-8,722 µm` (`-1.56%`)** |
| Power (`typ 1.20 V, 25 °C @ 50 MHz`) | `8.273 mW` | `8.276 mW` | **`8.321 mW`** | `+0.048 mW` (`+0.58%`) |
| `fast_1p32V_m40C` setup / hold (`Fmax`) | `+11.403 / +0.114 ns` (`116.32 MHz`) | `+11.379 / +0.112 ns` (`116.00 MHz`) | **`+11.397 / +0.112 ns` (`116.24 MHz`)** | `-0.08 MHz` |
| `typ_1p20V_25C` setup / hold (`Fmax`) | `+9.017 / +0.300 ns` (`91.05 MHz`) | `+8.920 / +0.291 ns` (`90.25 MHz`) | **`+9.744 / +0.297 ns` (`97.50 MHz`)** | **`+6.45 MHz`** |
| `slow_1p08V_125C` setup / hold (`Fmax`) | `+4.938 / +0.324 ns` (`66.39 MHz`) | `+4.773 / +0.331 ns` (`65.67 MHz`) | **`+6.164 / +0.344 ns` (`72.27 MHz`)** | **`+5.88 MHz`** |
| Corner violations (`fast / typ / slow`) | `1 / 1 / 5` | `1 / 1 / 1` | **`0 / 0 / 0`** | **eliminated** |

*v2 (`5d54b62`, `NUM_SPARES=2`) vs. archived v1 (`15eb45d`, `NUM_SPARES=0`):* die area grew `251,791 → 352,968 µm²` (`+40.2%`), logic/FF/buffer cells `8,538 → 13,833` (`+62.0%`), and estimated power `5.512 → 8.321 mW` (`+51.0%`), while **slow-corner `Fmax` (`72.27` vs. `72.80 MHz`, `−0.73%`) and typical-corner `Fmax` (`97.50` vs. `98.23 MHz`, `−0.74%`) stay within `0.8%` of v1** at `24/24` required checks.

## v2 Pre-P&R Architectural Trade-Off Analysis (`A–E`, Identical Yosys `0.23` Runs)

Reproduced by `make tradeoffs` (`scripts/tradeoff_analysis.py`, `build/tradeoffs.json`): **measured pre-place-and-route synthesis only** (not silicon or routed area).

| Config | Description | Generic `memshield_top` (`DEPTH=16`) | Generic FFs | XC7 `memshield_axil` (`DEPTH=1,024`) | XC7 FFs | XC7 BRAM |
| --- | --- | ---: | ---: | ---: | ---: | --- |
| **A** | Baseline (`531719a`) | `7,513` | `1,067` | `967` est. LCs | `553` | `3×RAMB18E1` (1.5 tiles) |
| **B** | v2 Enhanced MBIST + Recovery (`0` spares) | `9,674` | `1,306` | `1,683` est. LCs | `812` | `3×RAMB18E1` (1.5 tiles) |
| **C** | v2 + BISR (`1` spare) | `10,191` (`+5.3%` vs B) | `1,380` | `1,859` est. LCs | `861` | `2×RAMB36E1` (2.0 tiles) |
| **D** | v2 + BISR (`2` spares) | `10,430` (`+7.8%` vs B) | `1,431` | `1,924` est. LCs | `880` | `2×RAMB36E1` (2.0 tiles) |
| **E** | v2 + BISR (`4` spares) | `10,913` (`+12.8%` vs B) | `1,535` | `2,082` est. LCs | `918` | `2×RAMB36E1` (2.0 tiles) |

*Two real hardware findings from this sweep:*
1. Rewriting `rtl/memshield_sram_ff.sv` with explicit per-word `generate` storage eliminated Yosys `memory_map`'s power-of-two padding (`17 → 32` words = `1,248` FFs), saving `585` FFs and `~2,724` generic cells on Config C alone (and `1,433` cells even on Config B).
2. Crossing `1,024 → 1,025+` words on Xilinx 7-series shifts BRAM inference from `3×RAMB18E1` (`1.5` tiles) to `2×RAMB36E1` (`2.0` tiles) because Block RAM depth jumps from `1024` to `2048` (`+0.5` BRAM tile fixed cost for `1, 2,` or `4` spares).

![Pre-P&R area overhead across configurations A-E](assets/tradeoff_area_spares.svg)

### Test Duration Comparison (`1,024` Words @ `100 MHz`, Exact Cycle Formula)

| Mode | March Cycles | Recovery (`ELEM_CLR`) Cycles | Total Duration (µs) |
| --- | ---: | ---: | ---: |
| v1 1-BG (raw, no recovery) | `15,360` | `0` | `153.60` |
| v2 1-BG + zero-init | `15,360` | `1,024` | `163.84` |
| v2 4-BG + zero-init | `61,440` | `1,024` | `624.64` |
| v2 7-BG + zero-init | `107,520` | `1,024` | `1,085.44` |

