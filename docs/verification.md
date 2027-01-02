# MemShield v2 Verification Strategy, Formal Proofs & Separate Coverage Metrics

MemShield v2 separates **simulation pass counts**, **line/code coverage**, **functional cross-coverage**, **fault-model coverage**, **mutation score**, and **formal proofs** rather than combining incompatible metrics into one number.

## Local Toolchain Versions (Measured on Branch `upgrade/memshield-bisr-v2`)

- Icarus Verilog: `11.0` (`iverilog` / `vvp`)
- Verilator: `5.006` (CI uses `5.032`; historical ASIC toolchain run used `5.054`)
- Yosys: `0.23` (`yosys-smtbmc` with Z3 `4.8.12`)
- Python (WSL): `3.11.2`; Windows: `3.14.6`
- Vivado: `2022.2` (`xc7z020clg400-1`)
- Cocotb (`tb/cocotb/test_memshield.py`): **PASS (`7/7`, `TESTS=7 PASS=7 FAIL=0 SKIP=0`)** in GitHub Actions run `53271827361` on `9716771` (`ubuntu-26.04`, `Python 3.14.4`, `cocotb==1.9.2`, `pytest==8.3.4`, `Icarus 12.0`, `Yosys 0.52`, `Z3 4.13.3`, `Verilator 5.032`).

## Verification Layers

| Layer | Suite / Script | Measured Result | Scope |
| --- | --- | --- | --- |
| Golden reference | `scripts/secded_ref.py` | **PASS** | `12/12` clean, `468/468` single-bit, `8,892/8,892` double-bit; exact 3-bit stats (`9,136/9,139` miscorr., `3` check-only preserve data, `0` silent) |
| Exhaustive SECDED RTL | `tb/secded_exhaustive_tb.sv` | **PASS** | `70/70` clean, `2,730/2,730` single-bit, `51,870/51,870` double-bit |
| March C− directed faults | `tb/mbist_faults_tb.sv` | **PASS (`20/20`)** | SAF, TF, AF, inter-word CFin/CFid, intra-word CFid (`bg=0/1/2/6` incl. `cfid1_data_ecc_bg6_hit`) |
| Fault coverage matrix | `scripts/fault_matrix.py` | **PASS** | 12 fault classes × 1/4/7 backgrounds (`build/fault_matrix.json`, table below) |
| BISR/BIRA (10 scenarios) | `tb/memshield_bisr_tb.sv` | **PASS (`12/12`)** | Clean, data-bit repair, ECC-bit repair, multi-defect same word (`multi_hit`), multi-addr, bad spare skipped, spare exhaustion, post-repair R/W, scrub through spare, reset/abort/re-diag, parity tamper |
| Full controller system | `tb/memshield_sys_tb.sv` | **PASS (`46/46`)** | 39/741 ECC, demand/bg scrub, UE no-WB, abort recovery across all elements, `req_wstrb` ECC-RMW, `SCRUB_MAX_WAIT=64`, `CTRL[31]`, overlap reject/`seq`, `march_cyc`/`init_cyc` split, 7-BG sweep, adaptive/repeat-err/CE-thresh/IRQ mask |
| Constrained-random scoreboard | `tb/memshield_rand_tb.sv` (`+SEED=20270101`) | **PASS (`373/373`)** | 400 random ops (R/W, all 16 `wstrb`, 1b/2b faults, scrub toggles) + 7 BGs + aborts in all 7 elements + reset across 4 states |
| AXI4-Lite 4 KiB+2 BRAM | `tb/memshield_axil_tb.sv` | **PASS (`18/18`)** | All AW/W orderings, UE `OKAY`, partial `wstrb` RMW/SLVERR, 1,024w MBIST, 120 random-order backpressure txns |
| Full PYNQ driver on RTL | `tb/overlay.py` (`make overlay`) | **PASS (`167,667` txns)** | All 65,536 offsets (`0x1040..0x107C` `SLVERR`), 96 strobe/order combos, overlap reject, 39/741 ECC, 7-BG clean MBIST, 7-step BISR demo (`host_rw_after_repair=0xcafebabe`) |
| PYNQ-Z2 PL core | `tb/memshield_pynq_tb.sv` + `--selftest` | **PASS (`6/6` + mock)** | Auto-boot 1,024w March C−, `SW=00..11`, `BTN3` disarm/scrub, SECDED mock selftest (ECC + overlap + 7-BG + BISR + timeout abort) |
| `chipflow` RTL bench | `tb/memshield_chipflow_tb.sv` | **PASS (`8/8`)** | 8 core scenarios (post-route SG13G2 SDF pending CI rerun on v2 RTL) |
| Verilator lint (`-Wall`) | `make lint` | **PASS (`0` warnings)** | `memshield_top`, `memshield_axil`, `memshield_pynq_core` |
| Cocotb (`tb/cocotb/test_memshield.py`) | GitHub Actions CI (`make cocotb`) | **PASS (`7/7`)** | Run `53271827361` (`9716771`, `cocotb==1.9.2`, incl. `test_v2_cmd_only_overlap_7bg_bisr`) |

## Separate Coverage Metrics (Do Not Combine)

### 1. Code Coverage (Verilator)

- **v2 (`Verilator 5.006`, local `tb_memshield_cov.cpp`):** `117/117` checks, `266,168` cycles, **`1,127 / 1,274` (`88.00%` printed)**. The lower percentage versus pre-BISR builds reflects `memshield_bisr` allocation/exhaustion/bad-spare/multi-hit branches that require a multi-fault SRAM model (exercised directly in `memshield_bisr_tb.sv`, outside the single-injector FF top).
- **v2 (`Verilator 5.032`, CI run `53271827361` on `9716771`):** `117/117` checks, `266,168` cycles, **`942 / 1,122` (`83.00%` printed)**.
- **Historical baseline (`Verilator 5.032`):** `579 / 624` (`92.00%` printed) across `108/108` checks (`264,168` cycles).
- **Historical ASIC toolchain (`Verilator 5.054`):** separate line (`73/77`), branch (`102/114`), expression (`261/293`), and toggle (`2,788/3,440`) counts.

### 2. Functional Cross-Coverage (`memshield_rand_tb`, seed `20270101`)

- `strobes`: **`16/16`**
- `fault_x_region` (`{data, ecc} × {clean, CE, UE}`): **`6/6`**
- `ecc_x_scrub` (`{demand_off, demand_on} × {clean, CE, UE}`): **`6/6`**
- `bg` (backgrounds `0..6`): **`7/7`**
- `abort_elem` (elements `M0..M5, ELEM_CLR`): **`7/7`**
- `rst_state` (`IDLE, HOST_RD_WAIT, HOST_RMW_WAIT, MBIST`): **`4/4`**

### 3. Fault-Model Coverage Matrix (`build/fault_matrix.json`, `tb/mbist_fault_matrix_tb.sv`)

| Fault Class | Injected | 1-BG (`bg0`) | 4-BG (`bg0–3`) | 7-BG (`bg0–6`) | 7-BG Escaped |
| --- | ---: | ---: | ---: | ---: | ---: |
| `SAF0_all39` | `39` | `39/39` | `39/39` | `39/39` | `0` |
| `SAF1_all39` | `39` | `39/39` | `39/39` | `39/39` | `0` |
| `ECC_parity_bits` | `28` | `28/28` | `28/28` | `28/28` | `0` |
| `TF_RISE_all39` | `39` | `39/39` | `39/39` | `39/39` | `0` |
| `TF_FALL_all39` | `39` | `39/39` | `39/39` | `39/39` | `0` |
| `AF_ALIAS_all56` | `56` | `56/56` | `56/56` | `56/56` | `0` |
| `CF_IN_inter_16` | `16` | `16/16` | `16/16` | `16/16` | `0` |
| `CF_ID_inter_16` | `16` | `16/16` | `16/16` | `16/16` | `0` |
| **`CF_ID_intra_all741`** | **`741`** | **`0/741`** | **`665/741`** | **`741/741`** | **`0`** |
| **`CF_ST_16`** | **`16`** | **`12/16`** | **`14/16`** | **`16/16`** | **`0`** |
| **`RD_DISTURB_8`** | **`8`** | **`5/8`** | **`5/8`** | **`5/8`** | **`3`** *(same-word; requires March C+)* |
| `MULTI_simul_8` | `8` | `8/8` | `8/8` | `8/8` | `0` |

![Fault coverage matrix comparing 1-BG, 4-BG, and 7-BG March C-](assets/tradeoff_fault_bg.svg)

*Unsupported fault models:* Data retention faults (DRF) and dynamic open/resistive timing faults require pause/voltage/at-speed testing beyond March C−.

### 4. Mutation Score (`scripts/mutate.py`)

**`22 / 22` killed (`0` survivors)** — every mutant compiles cleanly with `iverilog -g2012` and must produce a genuine `FAIL:` plus completed `SUMMARY:`. Covers original 12 mutants plus 10 v2 mutants: `mbist_skip_zero_clr`, `mbist_abort_skip_clr`, `ctrl_wstrb_ignore_partial`, `scrubber_drop_force_req`, `ctrl_cmd_only_clobber`, `ctrl_overlap_start_allow`, `mbist_drop_bg6_pattern`, `bisr_allow_dup_addr`, `bisr_allow_bad_spare`, `bisr_break_remap`.

## Formal Verification Summary (Yosys `0.23` + Z3 `4.8.12`)

Every formal script enforces `select -assert-any t:$assert` and `select -assert-any t:$assume` so silent vacuous exports fail immediately. **Bounded model checks (BMC) are never reported as unbounded proofs.**

| Proof Harness | Method & Proof Strength | Scope / Depth | Covers | Result |
| --- | --- | --- | --- | --- |
| `formal/secded_proof.ys` | **Unbounded SAT** (GF(2) linearity) | All $2^{32}$ data words × 39 SEC / 741 DED | n/a | **PASS (`4/4`)** |
| `formal/mbist_induct_bmc.ys` | **Unbounded `k=1` temporal induction** | `ADDR_W=4, DATA_W=39`, `range_base <= range_last` assumed | n/a | **PASS** (base `t=2` + `-i -t 2`) |
| `formal/mbist_full_bmc.ys` | Bounded BMC | Uninterrupted `ADDR_W=1, DATA_W=39`, depth `38` (30 March + 2 `ELEM_CLR`) | **`9/9`** (M0..M5, CLR, pass, fail, steps 3..35) | **PASS** |
| `formal/mbist_bmc.ys` | Bounded BMC | `ADDR_W=4`, depth `25` | n/a | **PASS** |
| `formal/bisr_bmc.ys` | **Bounded BMC + Unbounded `k=1` induction** | `memshield_bisr` (`NUM_SPARES=2`), depth `10` + `-i -t 2` | **`6/6`** (steps 3..5) | **PASS** |
| `formal/scrubber_bmc.ys` | Bounded BMC | `memshield_scrubber`, depth `20` | **`3/3`** (steps 7, 7, 10) | **PASS** |
| `formal/ctrl_bmc.ys` | Bounded BMC | `memshield_ctrl` FSM / mutual excl / UE no-WB / pipeline equiv, depth `20` | n/a | **PASS** |
| `formal/ctrl_data_bmc.ys` | Bounded BMC (compositional `secded_contract.sv` backed by Lemma 1) | Arbitrary `anyconst sym_target`, depth `8` | **`4/4`** (CE read, CE RMW, UE RMW no-WB, clean heal, steps 5..6) | **PASS** |
| `formal/axil_bmc.ys` | Bounded BMC | 16-bit AXI4-Lite scoreboard w/ free SRAM reads, depth `12` | `4/4` (see latest run) | **PASS** |

### Formal Negative Controls (`scripts/formal_negctrl.py`, `make formal-negctrl`)

**`8 / 8` formal mutants killed** (each mutates a temporary copy of RTL and must fail the formal solver):
`mbist_m4_write_corrupt`, `mbist_m3_drop_descent`, `mbist_clr_nonzero`, `mbist_abort_drop_clr`, `scrubber_drop_force_req`, `axil_drop_0x1040_guard`, `bisr_allow_dup_addr`, `bisr_allow_untested_spare`.
