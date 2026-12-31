# MemShield

[![CI](https://github.com/shiventaparia/MemShield/actions/workflows/ci.yml/badge.svg)](https://github.com/shiventaparia/MemShield/actions/workflows/ci.yml)
[![License: Apache-2.0](https://img.shields.io/badge/License-Apache--2.0-blue.svg)](LICENSE)
![Target: PYNQ-Z2](https://img.shields.io/badge/FPGA-PYNQ--Z2%20(xc7z020)-green.svg)
![PDK: IHP SG13G2](https://img.shields.io/badge/ASIC-IHP%20SG13G2%20(chipflow)-orange.svg)

32-bit **SECDED(39,32) ECC memory controller** with **March C− MBIST**, **autonomous background & demand scrubbing**, **programmable fault injection**, **formal proofs**, **Verilator coverage**, **`12/12` mutation testing**, **cocotb verification**, **PYNQ-Z2 FPGA support (4 KiB ECC Block RAM + AXI4-Lite + standalone bitstream)**, and an **IHP SG13G2 RTL-to-GDS flow** via [`chipflow`](https://github.com/noslacklabs/tapeout-automation).

![MemShield architecture block diagram](docs/assets/architecture.svg)

## Architecture & Original Additions

| Block | Source | Role |
| --- | --- | --- |
| `prim_secded_39_32_enc` / `dec` | [OpenTitan](https://github.com/lowRISC/opentitan/tree/master/hw/ip/prim/rtl) (Apache-2.0, verbatim) | Odd-weight-column Hsiao (39,32) SECDED encoder & decoder (single shared pair: `82` + `236` generic cells) |
| `memshield_ctrl` | Original | 6-state host-priority arbiter, pipelined 1-cycle CE repair (`wb_data_q`), strict UE non-writeback, 16×32-bit CSRs, saturating telemetry counters |
| `memshield_scrubber` | Original | Autonomous periodic & one-shot background scrubber sweeping all words without starving the host |
| `memshield_mbist` | Original | Canonical 6-element 10N **March C−** engine testing raw 39-bit codewords (data + ECC parity bitcells) with 4 selectable data backgrounds (`00`/`2A`/`33`/`0F`) |
| Fault injector | Original (inside `memshield_ctrl`) | One-shot write-path XOR (SEU/MBU), one-shot read-path XOR (disturb), persistent single-cell stuck-at (live BIST self-test) |
| `memshield_sram_ff` | Original | Synthesizable single-port 1-cycle sync-read FF array (`16 × 39` default for ASIC macro synthesis) |
| `memshield_sram_bram` | Original | Block-RAM-inferring single-port `1,024 × 39` (4 KiB + ECC) array for Xilinx 7-series / PYNQ-Z2 (`1×RAMB36E1 + 1×RAMB18E1`) |
| `memshield_axil` & `memshield_pynq_z2` | Original | 32-bit AXI4-Lite slave (`OKAY` on UE for safe PYNQ MMIO) + standalone PL-only PYNQ-Z2 switch/button/RGB demo |

See [docs/architecture.md](docs/architecture.md) for the FSM table, complete 16-register CSR map, and word-oriented March C− data-background analysis.

## Documentation Map

- [docs/architecture.md](docs/architecture.md) — FSM table, 16-register CSR map, March C− backgrounds & triple-bit characterization
- [docs/verification.md](docs/verification.md) — 7-layer verification pyramid, Verilator coverage by tool version, `12/12` mutants, formal invariants & bugs caught
- [docs/reliability.md](docs/reliability.md) — analytical SER / MTTF / scrubber-sizing study (`1.54×10¹⁰×` UE risk reduction at `0.20%` idle bandwidth)
- [docs/pynq-z2.md](docs/pynq-z2.md) & [docs/bringup-jan7.md](docs/bringup-jan7.md) — pinout, Vivado XC7Z020 results, RGB LED demo & Jan 7 hardware bring-up checklist
- [docs/asic-results.md](docs/asic-results.md) — IHP SG13G2 `chipflow` / LibreLane die area, 3-corner OpenSTA timing, DRC/LVS & SDF probe results

## Verification Summary

CI workflow [`.github/workflows/ci.yml`](.github/workflows/ci.yml) runs on every push (detailed breakdown in [docs/verification.md](docs/verification.md)):

| Suite | Result | What It Proves |
| --- | --- | --- |
| Python golden reference (`scripts/secded_ref.py`) | **PASS** | `12/12` clean, `468/468` single-bit (`39` positions), `8,892/8,892` double-bit (`741` pairs); exact 3-bit stats (`9,136/9,139` miscorr., `3` check-only preserve data, `0` silent) |
| Exhaustive Icarus RTL (`secded_exhaustive_tb`) | **PASS** | `70/70` clean, `2,730/2,730` single-bit, `51,870/51,870` double-bit, `0` failures |
| Full-controller system (`memshield_sys_tb`) | **PASS (20/20)** | All `39` single-bit + all `741` double-bit faults through `memshield_top`, demand & background scrub on ECC check bits, UE non-writeback, host priority under continuous scrub, stuck-at-1 caught by March C−, MBIST abort |
| March C− fault matrix (`mbist_faults_tb`) | **PASS (19/19)** | SAF0/SAF1 (data + ECC), TF↑/TF↓, inter-word CFin/CFid (both directions, rise & fall), AF aliasing, plus intra-word CFid solid-bg masking (`bg=00`) and complementary-bg detection (`bg=01`/`10`) |
| `chipflow` RTL / SDF bench (`memshield_chipflow_tb`) | **PASS (8/8)** | Passes on RTL and all 4 routed gate-level runs (`nodelay`, `sdf-min`, `sdf-typ`, `sdf-max`) |
| AXI4-Lite 4 KiB BRAM (`memshield_axil_tb`) | **PASS (12/12)** | Simultaneous / `AW`-then-`W` / `W`-then-`AW`, CE heal, UE `OKAY` response + `irq_ue`, 1,024-word March C− pass & stuck-at catch |
| [PYNQ driver on RTL](docs/pynq-z2.md#overlay-regression) (`make overlay`) | **PASS** | All 65,536 offsets, write strobes and response stalls, then the notebook routine on the 1,024-word BRAM model |
| AXI scoreboard (`make formal-axil`) | **PASS** | 17 assertions to depth 12 and 4 reachable covers with arbitrary SRAM read data |
| PYNQ-Z2 PL core (`memshield_pynq_tb`) | **PASS (6/6)** | Auto-boot 1,024-word March C−, `SW=00/01/10/11` fault demos, RGB LED health telemetry, `BTN3` disarm & scrub |
| Verilator code coverage (`make coverage`) | **PASS (5.032)** | `579/624` points ([CI run](https://github.com/shiventaparia/MemShield/actions/runs/52590428998)), `108/108` checks across `264,168` cycles incl. real `0xFFFF` saturation of `ce_cnt`, `ue_cnt`, and `inj_cnt` |
| Mutation suite (`scripts/mutate.py`) | **PASS (`12/12`)** | Kills `12/12` injected single-line bugs across `ctrl`, `mbist`, and `scrubber` (`0` survivors) |
| Cocotb v1.9.2 (`tb/cocotb/test_memshield.py`) | **PASS (6/6)** | Scoreboard under active scrub, exhaustive 39/741, bg scrub + March C−, read disturb & all CSRs, all 4 MBIST backgrounds & abort |
| Formal SECDED proof (`formal/secded_proof.ys`) | **PASS (4/4)** | Unbounded Yosys SAT proof (0.72 s) over **all $2^{32}$ data words** via GF(2) linearity: zero-error, full linearity, all 39 SEC, all 741 DED |
| Formal BMC (`mbist_formal`, `ctrl_formal`) | **PASS** | `yosys-smtbmc` + `z3`/`yices2`: MBIST depth 25 (8 assertions), controller depth 20 (18 assertions) — legal FSM, mutual exclusion, UE non-writeback, saturation, pipeline equivalence |
| Verilator lint (`-Wall`) | **PASS** | `0` warnings, `0` errors across `memshield_top`, `memshield_axil`, and `memshield_pynq_core` |

## PYNQ-Z2 FPGA Results (`xc7z020clg400-1`, Vivado 2022.2)

**Build scope.** The Vivado measurements below predate the AXI address and strobe checks. [New simulation and XC7 mapping results](docs/pynq-z2.md#overlay-regression) cover the revised RTL. Rebuilding and routing the overlay in Vivado and testing on a physical board remain pending.

Complete board pinout, switch/button/RGB LED demo guide, Python MMIO driver ([`pynq/memshield_pynq.py`](pynq/memshield_pynq.py)), Jupyter notebook ([`pynq/MemShield_Demo.ipynb`](pynq/MemShield_Demo.ipynb)), and Jan 7 bring-up checklist ([docs/bringup-jan7.md](docs/bringup-jan7.md)) are in [docs/pynq-z2.md](docs/pynq-z2.md).

| Build (4 KiB = `1,024 × 39b` BRAM) | LUTs | FFs | BRAM | DSP | `WNS` / `WHS` @ 100 MHz | `Fmax` | Power | Status |
| --- | ---: | ---: | ---: | ---: | :---: | ---: | ---: | --- |
| `memshield_pynq_z2` (PL-only demo + PLL) | **`722`** (`1.36%`) | `458` (`0.43%`) | `1.5` | `0` | **`+1.054`** / `+0.122 ns` | **`~111.8 MHz`** | `0.231 W` | Bitstream built (`0` errors) |
| `memshield_axil` (OOC AXI4-Lite IP) | **`897`** (`1.69%`) | `532` (`0.50%`) | `1.5` | `0` | `+0.108` / `+0.143 ns` | **`101.09 MHz`** | `0.121 W` | Routed (`0` errors) |
| `memshield_bd_wrapper` (PS7 + AXI overlay) | **`1,301`** (`2.45%`) | `1,035` (`0.97%`) | `1.5` | `0` | **`+0.250`** / `+0.057 ns` | `~102.6 MHz` | `1.682 W` | `.bit` + `.hwh` built (`0` errors) |

See [docs/pynq-z2.md](docs/pynq-z2.md) for critical-path details and SHA-256 hashes of both archived bitstreams.

## IHP SG13G2 ASIC Results (`chipflow` / LibreLane)

**24/24 required checks passed** in an isolated Linux build of [`15eb45d`](https://github.com/shiventaparia/MemShield/tree/15eb45d) at 20 ns / 50 MHz. Clock-tree synthesis inserted four intermediate buffers. Root fanout fell from 16 to 4 with the Liberty limit unchanged at 8. OpenSTA reported zero slew, capacitance, fanout, setup or hold violations at all three corners.

| Build | Logic/FF/buffer cells | Power (typ, 50 MHz) | Setup slack (fast / typ / slow) | Slow-corner Fmax estimate | DRC / LVS | Checks |
| --- | ---: | ---: | ---: | ---: | :---: | ---: |
| [`894517c`, Actions run 52586739903](https://github.com/shiventaparia/MemShield/actions/runs/52586739903) | 8,534 | 5.491 mW | +11.43 / +9.70 / +6.06 ns | 71.74 MHz | 0 / match | 23/24 |
| [`15eb45d`, local chipflow output](docs/reports/sg13g2-15eb45d.json) | 8,538 | 5.512 mW | +11.44 / +9.82 / +6.26 ns | 72.80 MHz | 0 / match | **24/24** |

Both builds have a 251,791 µm² die and a 230,890 µm² core. The revised layout passed 8/8 cases without delays and at each of the three SDF corners. **`signoff_ready: false`** still applies to this development macro. See [measured results, limitations and reproduction steps](docs/asic-results.md#clock-tree-comparison).

![Archived IHP SG13G2 layout at 894517c](docs/assets/memshield_gds.png)

*Archived layout at `894517c`.*

## SECDED(39,32) Matrix & Simulation Waveforms

![Hsiao SECDED(39,32) parity-check matrix](docs/assets/secded_matrix.svg)

![Single-bit fault correction and demand scrub waveform](docs/assets/waveform_ecc_scrub.svg)

![March C- MBIST stuck-at fault detection waveform](docs/assets/waveform_mbist_saf.svg)

## Reproducing Locally

```sh
# RTL simulations, reference model, mutation suite, Verilator coverage, reliability calc, lint & synthesis
make ref secded mbist sys axil pynq chipflow-rtl mutate coverage reliability lint synth

# Generate VCD traces and render architecture / matrix / waveform SVGs
make vcd
python3 scripts/render_docs.py

# Formal proofs (Yosys SAT + yosys-smtbmc with z3 or yices)
make formal

# Cocotb full-controller verification suite (cocotb 1.8 / 1.9.x)
make cocotb

# ASIC RTL-to-GDS after the pinned toolchain setup in docs/asic-results.md
chipflow build chip.toml --json > build_chipflow.json
chipflow report . --format html --out chipflow_report.html
```

## Attribution & License

Licensed under the Apache License, Version 2.0 ([LICENSE](LICENSE), [NOTICE](NOTICE)).
OpenTitan `prim_secded_39_32_enc.sv` and `prim_secded_39_32_dec.sv` are redistributed verbatim under Apache-2.0 from [lowRISC/opentitan](https://github.com/lowRISC/opentitan).
The RTL-to-GDS workflow uses [NoSlack Labs `chipflow`](https://github.com/noslacklabs/tapeout-automation) (Apache-2.0).
