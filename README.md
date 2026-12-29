# MemShield

32-bit **SECDED(39,32) ECC memory controller** with **March C− MBIST**, **autonomous background & demand scrubbing**, **programmable fault injection**, **formal proofs**, **cocotb verification**, and an **IHP SG13G2 RTL-to-GDS flow** via [`chipflow`](https://github.com/noslacklabs/tapeout-automation).

![MemShield architecture block diagram](docs/assets/architecture.svg)

## Key Capabilities

| Block | Source | Role |
| --- | --- | --- |
| `prim_secded_39_32_enc` / `dec` | [OpenTitan](https://github.com/lowRISC/opentitan/tree/master/hw/ip/prim/rtl) (Apache-2.0, verbatim) | Odd-weight-column Hsiao (39,32) SECDED encoder & decoder (single shared pair) |
| `memshield_ctrl` | Original | 6-state host-priority arbiter, pipelined 1-cycle CE repair (`wb_data_q`), strict UE non-writeback, 16×32-bit CSRs, saturating telemetry counters |
| `memshield_scrubber` | Original | Autonomous periodic & one-shot background scrubber sweeping all words without starving the host |
| `memshield_mbist` | Original | Canonical 6-element 10N **March C−** engine testing raw 39-bit codewords (data + ECC parity bitcells) with 4 selectable data backgrounds |
| Fault injector | Original (inside `memshield_ctrl`) | One-shot write-path XOR (SEU/MBU), one-shot read-path XOR (disturb), persistent single-cell stuck-at (live BIST self-test) |
| `memshield_sram_ff` | Original | Synthesizable single-port 1-cycle sync-read FF array (`16 × 39` default for macro synthesis) |

## Verification Results

*(Updated automatically after CI and `chipflow` RTL-to-GDS complete — see [architecture](docs/architecture.md) for CSR map and design invariants.)*

- **Golden Python SECDED(39,32) reference**: 12/12 clean, 468/468 single-bit (39 positions), 8,892/8,892 double-bit (741 pairs), exact 3-bit characterization (9,136/9,139 miscorrected, 3 check-only preserve data, 0 silent).
- **Exhaustive Icarus RTL simulation (`secded_exhaustive_tb`)**: 70/70 clean, 2,730/2,730 single-bit, 51,870/51,870 double-bit, 0 failures.
- **Full-controller system testbench (`memshield_sys_tb`)**: 20/20 passed — including all 39 single-bit + all 741 double-bit faults through the full controller, demand scrubbing, background scrubbing on ECC check bits, UE non-writeback invariant, host priority under continuous scrubbing, and stuck-at-1 on ECC bit 36 caught by March C−.
- **March C− fault-detection matrix (`mbist_faults_tb`)**: 19/19 passed — SAF0/SAF1 (data + ECC bits), TF↑/TF↓, inter-word CFin/CFid (both `agg < vic` and `agg > vic`, rise & fall), address aliasing, plus explicit verification of word-oriented intra-word CFid masking on solid `bg=00` and detection on complementary `bg=01`/`10`.
- **chipflow RTL testbench (`memshield_chipflow_tb`)**: 8/8 passed (half-cycle sampling for SDF post-route simulation).
- **Verilator lint (`-Wall`)**: 0 warnings, 0 errors.

## SECDED(39,32) Matrix & Simulation Waveforms

![Hsiao SECDED(39,32) parity-check matrix](docs/assets/secded_matrix.svg)

![Single-bit fault correction and demand scrub waveform](docs/assets/waveform_ecc_scrub.svg)

![March C- MBIST stuck-at fault detection waveform](docs/assets/waveform_mbist_saf.svg)

## Reproducing Locally

```sh
# RTL simulations, reference model, lint, and generic Yosys synthesis
make ref secded mbist sys chipflow-rtl lint synth

# Generate VCD traces and render architecture / waveform SVGs
make vcd
python3 scripts/render_docs.py

# Formal proofs (Yosys + yosys-smtbmc + Z3)
make formal

# Cocotb full-controller verification suite (requires cocotb 1.8+/1.9.x)
make cocotb
```

## ASIC RTL-to-GDS Flow (`chipflow` / IHP SG13G2)

[`chip.toml`](chip.toml) targets `librelane` on open `ihp-sg13g2` (`sg13g2_stdcell`) using [NoSlack Labs `chipflow`](https://github.com/noslacklabs/tapeout-automation) — executed automatically via [`.github/workflows/asic-chipflow.yml`](.github/workflows/asic-chipflow.yml) with DRC (KLayout + Magic), LVS (Netgen), OpenRCX parasitics, 3-corner OpenSTA timing, SDF generation, and post-route SDF-annotated Icarus simulation.

## Attribution & License

Licensed under the Apache License, Version 2.0 ([LICENSE](LICENSE), [NOTICE](NOTICE)).
OpenTitan `prim_secded_39_32_enc.sv` and `prim_secded_39_32_dec.sv` are redistributed verbatim under Apache-2.0 from [lowRISC/opentitan](https://github.com/lowRISC/opentitan).
