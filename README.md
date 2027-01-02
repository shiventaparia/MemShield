# MemShield v2

[![CI](https://github.com/shiventaparia/MemShield/actions/workflows/ci.yml/badge.svg)](https://github.com/shiventaparia/MemShield/actions/workflows/ci.yml)
[![License: Apache-2.0](https://img.shields.io/badge/License-Apache--2.0-blue.svg)](LICENSE)
![Target: PYNQ-Z2](https://img.shields.io/badge/FPGA-PYNQ--Z2%20(xc7z020)-green.svg)
![PDK: IHP SG13G2](https://img.shields.io/badge/ASIC-IHP%20SG13G2%20(chipflow)-orange.svg)

A parameterized **32-bit SECDED(39,32) fault-tolerant memory controller** featuring **ECC-safe partial-write RMW**, **7-background March C− MBIST with deterministic zero-init recovery**, **word-level Built-In Self-Repair (BISR/BIRA)** with parity-protected spare mapping, **bounded anti-starvation autonomous scrubbing**, **formal proofs** (unbounded SAT + `k=1` induction + bounded BMC), **`22/22` mutation testing**, **Vivado 2022.2 PYNQ-Z2 builds**, and an **IHP SG13G2 RTL-to-GDS flow** via [`chipflow`](https://github.com/noslacklabs/tapeout-automation) (`signoff_ready: false`).

![MemShield v2 architecture block diagram](docs/assets/architecture.svg)

## Upstream Attribution vs. Original Contributions

| Module | Source | Role |
| --- | --- | --- |
| `prim_secded_39_32_enc` / `dec` | [OpenTitan](https://github.com/lowRISC/opentitan/tree/master/hw/ip/prim/rtl) (Apache-2.0, **verbatim**) | Odd-weight-column Hsiao (39,32) SECDED encoder & decoder (single shared pair: `82` + `236` generic cells) |
| `memshield_ctrl` | **Original** | 7-state arbiter FSM, ECC-safe `req_wstrb` RMW, UE non-writeback, bank 0 (`0x1000..103C`) + bank 1 (`0x1080..10BC`) CSRs, `CTRL[31]` `cmd_only`, overlap rejection & `mbist_seq`, `IRQ_MASK`, repeat-error & CE threshold tracking |
| `memshield_mbist` | **Original** | 7-background March C− on raw 39-bit codewords (`741/741` intra-word `CFid`), range-scoped spare testing, mandatory `ELEM_CLR` zero-codeword recovery sweep, split `march_cyc` / `init_cyc` |
| `memshield_bisr` | **Original** | Parameterized word-level BIRA & BISR (`NUM_SPARES=0/1/2/4`), spare-first testing, duplicate suppression (`multi_hit`), even-parity FF repair table (**volatile**, not eFuse/OTP), diagnostic bypass & post-repair verification |
| `memshield_scrubber` | **Original** | Periodic / one-shot scrub with registered `defer_hit_q`, `SCRUB_MAX_WAIT=64` anti-starvation, high-priority mode, adaptive CE-rate tightening |
| `memshield_sram_ff` / `bram` | **Original** | Exact-depth FF array (eliminates Yosys `2^N` padding for non-power-of-two BISR depths) + Xilinx 7-series Block RAM wrapper |
| `memshield_axil` / `pynq` | **Original** | Hardened AXI4-Lite slave (`0x1040..107C` `SLVERR`, strobe/alignment protection, `OKAY` on UE reads) + Python MMIO driver, Jupyter demo & standalone PL bitstream |

## Bugs Found & Fixed (v1 → v2)

| Defect | Root Cause | Permanent Fix |
| --- | --- | --- |
| AXI4-Lite aliasing & strobe overwrite | `0x1040` triggered MBIST, `0x2000` aliased word 0, `WSTRB=0/1` overwrote full words | Integrated PR #2 strict address decode (`0x1040..107C` `SLVERR`), independent `WSTRB`, core ECC-safe RMW |
| Overlapping MBIST false-pass | Second `run_mbist()` could report prior test's `done`/`pass` | Reject busy starts with `SLVERR` + `STATUS[16]`, 4-bit `mbist_seq`, `bg_last_done` check & `recover_mbist()` |
| Post-MBIST ECC corruption | Raw non-zero March patterns left words generating CE/UE | Mandatory `ELEM_CLR` zero-codeword recovery sweep on completion & abort (`march_cyc` / `init_cyc` split) |
| Timeout cleanup & stale injector | Aborted driver calls left MBIST busy / injector armed | Exception-safe `try/finally` abort, bounded polling, injector disarm & `CTRL` restore |
| Non-vacuous formal M4 gap | Depth-25 `ADDR_W=4` BMC missed M4 pattern bugs | Unbounded `k=1` induction (`mbist_induct`), full 32-cyc `ADDR_W=1` BMC (`9/9` covers), `8/8` formal negative controls |
| Yosys `17→32`-word FF padding | `memory_map` padded non-power-of-two BISR depths | Explicit per-word `generate` storage in `memshield_sram_ff.sv` (`−585` FFs on 1-spare config) |
| Scrubber & AXI timing paths (`−1.156 ns`) | Combinational `defer_cnt_q`, `timer_q==0`, AXI decode, 16b `inj_wr_match`, and `state_q → bisr_log_addr` hit `RAMB/DIADI` | Registered `defer_hit_q`/`timer_zero_q`, pre-reg AXI decode, `inj_addr_hi_ok_q`, and parallel `host_phy_addr` port (closes 100 MHz: `+0.071 ns` PS7+AXI, `+0.544 ns` PL) |

## Measured Verification & Coverage Summary

All metrics are reported **separately** (never combined):

| Suite / Metric | Result | Details |
| --- | --- | --- |
| `ref` + `secded` | **PASS** | `12/12` + `468/468` + `8,892/8,892` (Python) · `70` + `2,730` + `51,870` (Icarus); 3-bit: `9,136/9,139` miscorr., `3` check-only safe, `0` silent |
| Directed & System RTL | **PASS** | `mbist 20/20` · `bisr 12/12` (10 scenarios) · `sys 46/46` · `axil 18/18` · `pynq 6/6` + SECDED mock · `chipflow-rtl 8/8` |
| Full PYNQ Driver (`make overlay`) | **PASS (`167,667` txns)** | All `65,536` offsets, `96` strobe/order combos, `39/741` ECC, 7-BG clean MBIST, **7-step BISR demo** on `1,026×39b` RTL |
| Constrained-Random (`make rand`) | **PASS (`373/373`)** | Seed `20270101`; functional cross-cov: `strobes 16/16`, `fault×region 6/6`, `ecc×scrub 6/6`, `bg 7/7`, `abort_elem 7/7`, `rst_state 4/4` |
| Fault Matrix (`make fault-matrix`) | **PASS** | `SAF/TF/AF/CFin/CFid-inter/MULTI`: 100% · **`CFid-intra`: `0/741 → 665/741 → 741/741` (7-BG)** · `CFst`: `16/16` · `RD_DISTURB`: **`5/8`** (3 same-word escapes; needs March C+) |
| Code Coverage (`make coverage`) | **`1,127/1,274` (`88.00%`)** | Verilator `5.006` (`117/117` checks, `266,168` ticks); CI `Verilator 5.032` (`9716771`): `942/1,122` (`83.00%`) |
| Mutation Testing (`make mutate`) | **`22/22` killed** | `0` survivors across `ctrl`, `mbist`, `scrubber`, `bisr` (each compiled cleanly & caught via `FAIL:`) |
| Formal Proofs (`make formal`) | **PASS (`9` harnesses)** | Unbounded SAT (`secded`, `4/4`), **unbounded `k=1` induction** (`mbist_induct`, `bisr`), bounded BMC (`mbist_full` d=38 `9/9` covers, `scrubber` d=20 `3/3`, `ctrl` d=20, `ctrl_data` d=8 `4/4`, `axil` d=12 `4/4`) |
| Formal Negctrl (`make formal-negctrl`) | **`8/8` killed** | Kills `mbist_m4_write_corrupt`, `mbist_m3_drop_descent`, `mbist_clr_nonzero`, `mbist_abort_drop_clr`, `scrubber_drop_force_req`, `bisr_allow_untested_spare`, `bisr_allow_dup_addr`, `axil_drop_0x1040_guard` |
| Lint (`make lint`) | **PASS (`0` warnings)** | Verilator `-Wall` clean on `memshield_top`, `memshield_axil`, `memshield_pynq_core` |
| Cocotb (`make cocotb`) | **PASS (`7/7` in CI)** | GitHub Actions run `53271827361` (`9716771`, `cocotb==1.9.2`, `TESTS=7 PASS=7 FAIL=0 SKIP=0`, incl. `test_v2_cmd_only_overlap_7bg_bisr`) |

## Hardware Synthesis & Physical Status

- **PYNQ-Z2 PL-only v2 (`xc7z020clg400-1`, Vivado 2022.2, `NUM_SPARES=0`):** **`755` LUTs, `484` FFs, `1.5` BRAM, `WNS=+0.544 ns`, `WHS=+0.122 ns` (`~105.8 MHz`), `0.231 W` — timing closed, `.bit` built** *(physical board run pending)*.
- **PYNQ-Z2 PS7+AXI v2 (`NUM_SPARES=2`, `1,026×39b`):** **`2,127` LUTs, `1,368` FFs, `2.5` BRAM (`2×36 + 1×18`), `WNS=+0.071 ns`, `WHS=+0.032 ns` (`~100.7 MHz`), `0` warnings / `0` DRC errors, `1.686 W` — timing closed, `.bit` + `.hwh` built** *(physical board run pending)*.
- **IHP SG13G2 ASIC (`chipflow` / LibreLane):**
  - **Measured v2 (`5d54b62`, Actions run `53286863259`, `NUM_SPARES=2`, `18×39b` FF SRAM):** **`24/24` required dev checks PASS (`exit_code: 0`)** (`352,968 µm²` die, `13,833` cells, `551,911 µm` wirelength, `8.321 mW` @ 50 MHz, slow `Fmax=72.27 MHz`, typ `97.50 MHz`, fast `116.24 MHz`, DRC `0`, LVS match, SDF `8/8×4`, clock tree clean, **`0` setup/hold/slew/cap/fanout violations across all 3 corners**; `signoff_ready: false`).
  - **Prior v2 tuning runs:** `ff0ff65` (`53275785172`, `23/24`, `slow` `slew_vio 4 / fanout_vio 1`) → `091d2b2` (`53280004860`, `23/24`, `slew_vio 0 / fanout_vio 1`).
  - **Archived v1 (`15eb45d`):** `24/24` checks (`8,538` cells, `251,791 µm²` die, `5.512 mW` @ 50 MHz, root fanout `4 ≤ 8`). See [docs/asic-results.md](docs/asic-results.md).

![Pre-P&R area overhead across configurations A-E](docs/assets/tradeoff_area_spares.svg)

## Reproduce in One Command

```sh
make regression overlay tradeoffs   # Full sim + 22 mutants + Verilator cov + reliability + Yosys A-E + formal + 8 negctrl + lint
make vcd && python3 scripts/render_docs.py
```

## Documentation Map

- [docs/architecture.md](docs/architecture.md) — FSM, BISR flow & translation examples, complete bank 0 + bank 1 CSR map, 7-BG March C−, SECDED matrix
- [docs/verification.md](docs/verification.md) — tool versions, separate coverage metrics, fault matrix, formal proofs & negative controls
- [docs/reliability.md](docs/reliability.md) — idle vs. `SCRUB_MAX_WAIT=64` bounded analytical reliability & sweep table
- [docs/pynq-z2.md](docs/pynq-z2.md) — Vivado 2022.2 v2 vs. v1 results, `167,667`-txn overlay report, pinout & LED guide
- [docs/asic-results.md](docs/asic-results.md) — archived `15eb45d` (`24/24`) & `894517c` (`23/24`) SG13G2 results + Yosys A–E trade-offs

## License & Attribution

Apache License, Version 2.0 ([LICENSE](LICENSE), [NOTICE](NOTICE)). `prim_secded_39_32_enc.sv` / `prim_secded_39_32_dec.sv` redistributed verbatim from [lowRISC/opentitan](https://github.com/lowRISC/opentitan). ASIC workflow uses [NoSlack Labs `chipflow`](https://github.com/noslacklabs/tapeout-automation).
