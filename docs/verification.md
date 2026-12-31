# MemShield Verification Strategy & Coverage

MemShield uses a **7-layer verification pyramid** combining exhaustive simulation, formal mathematical proofs, code coverage, fault-model validation, and mutation testing.

## Verification Pyramid

| Layer | Tool / File | Result | Scope |
| --- | --- | --- | --- |
| 1. Golden Reference | `scripts/secded_ref.py` | **PASS** | `12/12` clean, `468/468` single-bit (`39` positions), `8,892/8,892` double-bit (`741` pairs); exact 3-bit stats (`9,136/9,139` miscorr., `3` check-only preserve data, `0` silent) |
| 2. Exhaustive SECDED RTL | `tb/secded_exhaustive_tb.sv` | **PASS** | `70/70` clean, `2,730/2,730` single-bit, `51,870/51,870` double-bit, `0` failures |
| 3. March C− Fault Matrix | `tb/mbist_faults_tb.sv` + `tb/sram_fault_model.sv` | **PASS (19/19)** | SAF0/SAF1 (data + ECC), TF↑/TF↓, inter-word CFin/CFid (both directions & polarities), AF aliasing, intra-word CFid solid-bg masking (`bg=00`) & complementary-bg detection (`bg=01`/`10`) |
| 4. System / Bus / Board RTL | `memshield_sys_tb`, `memshield_axil_tb`, `memshield_pynq_tb`, `memshield_chipflow_tb` | **PASS (46/46)** | `20/20` full controller, `12/12` AXI4-Lite 4 KiB BRAM (`AW`/`W` orderings, `OKAY` on UE), `6/6` PYNQ-Z2 PL core, `8/8` `chipflow` RTL & post-route SDF |
| 5. Verilator Code Coverage | `tb/verilator/tb_memshield_cov.cpp` (`make coverage`) | **PASS (5.032, `579/624` points)** | `108/108` checks across `264,168` cycles; exercises all 6 FSM states, all 16 CSRs, all 4 injector modes (incl. `inj_bit >= 39`), all 4 MBIST backgrounds, abort, scrubber clamp, and **real `0xFFFF` saturation** of `ce_cnt`, `ue_cnt`, and `inj_cnt` |
| 6. Mutation Testing | `scripts/mutate.py` (`make mutate`) | **PASS (`12/12` killed)** | Injects realistic single-line RTL bugs across `ctrl`, `mbist`, and `scrubber`; `0` survivors |
| 7. Cocotb + Formal Proofs | `tb/cocotb/test_memshield.py` + `formal/*.ys` | **PASS (`6` tests + `4` SAT + `3` BMC)** | Randomized scoreboard under active scrubbing, exhaustive 39/741, read disturb, all 4 MBIST backgrounds & abort; **unbounded Yosys SAT** over all $2^{32}$ words (`0.72 s` via GF(2) linearity) + `yosys-smtbmc` BMC (`mbist` depth 25, `ctrl` depth 20, AXI depth 12) |

## Mutation Suite (`scripts/mutate.py`, `12 / 12` Killed)

The runner checks each unmodified bench first. A kill requires a `FAIL:` line and a completed bench summary. A compiler error, missing summary or unexplained simulator failure stops the run without awarding a kill.

| Mutant | Target | Fault Modeled |
| --- | --- | --- |
| `ue_allows_writeback` | `memshield_ctrl.sv` | Corrupts memory on uncorrectable double-bit error |
| `drop_ce_counter_sat` | `memshield_ctrl.sv` | Stops incrementing `ce_cnt` |
| `drop_ue_counter_inc` | `memshield_ctrl.sv` | Stops incrementing `ue_cnt` |
| `skip_demand_scrub_wb` | `memshield_ctrl.sv` | Disables demand-scrub repair write-back |
| `break_wr_inj_disarm` | `memshield_ctrl.sv` | One-shot write-path injector fails to disarm |
| `break_rd_inj_disarm` | `memshield_ctrl.sv` | One-shot read-path injector fails to disarm |
| `break_sa_bit_valid` | `memshield_ctrl.sv` | Drops stuck-at bit-range guard (`< 39`) |
| `scrubber_drop_pass_done` | `memshield_scrubber.sv` | Drops wrap `pass_done` pulse |
| `mbist_skip_m4_descent` | `memshield_mbist.sv` | Breaks descending address order in `M4` |
| `mbist_drop_m3_descent` | `memshield_mbist.sv` | Breaks descending address order in `M3` |
| `mbist_ignore_mismatch` | `memshield_mbist.sv` | Masks raw 39-bit mismatch detection |
| `mbist_drop_bg_pattern` | `memshield_mbist.sv` | Collapses `bg_sel=01` back to solid `0` |

## Formal Invariants (`formal/ctrl_bmc.ys` & `formal/mbist_bmc.ys`)

Run `make formal` from the repository root. With Yosys 0.52, directly exporting the clocked `$check` cells after `prep` yielded zero assertions and zero assumptions in both SMT models. The solver reported success even though it had no properties to check. The four combinational SECDED SAT proofs use a separate path.

Both single-clock harnesses now use `async2sync` to lower the checks before `write_smt2`. The scripts fail if either assertions or assumptions are absent. Inspect the generated models with `grep -c '^; yosys-smt2-assert ' build/*_formal.smt2` and the corresponding `yosys-smt2-assume` query.

| Harness | Assertions / assumptions (Yosys 0.52) | BMC with Z3 4.13.3 | Negative control in a temporary RTL copy |
| --- | ---: | --- | --- |
| MBIST | 8 / 2 | PASS, depth 25 | `mbist_drop_bg_pattern` fails at step 3 |
| Controller | 18 / 1 | PASS, depth 20 | `ue_allows_writeback` fails at step 4 |

The ASIC toolchain's Yosys 0.72 export preserved the same assertion and assumption counts. The following properties are bounded by the indicated depths. The longer simulation exercises saturation states that cannot be reached from reset within these bounds.

1. Legal FSM state encoding (`state_q <= ST_MBIST`, `mbist` legal transitions).
2. Strict single-port SRAM mutual exclusion (host, scrubber, and MBIST never collide).
3. Double-bit UE **never** enters `ST_DEMAND_WB` or `ST_SCRUB_WB`.
4. Write-back states always complete in 1 cycle and return directly to `ST_IDLE`.
5. Saturating counters never wrap `0xFFFF → 0x0000` without `clr_counters`.
6. Write-back path never re-applies the one-shot write injector.
7. Sticky `ce_alert` / `ue_alert` only clear on explicit `clr_alerts` or reset.
8. **Pipeline equivalence:** pre-registered `sa_addr_hit_q`, `inj_rd_match_q`, and `inj_bit_valid_q` exactly match live combinational comparisons during `ST_HOST_RD_WAIT` and `ST_SCRUB_WAIT`.

## AXI4-Lite safety and reachability

`make formal-axil` runs [the scoreboard](../formal/axil_properties.svh) on the 16-bit PYNQ port and actual controller. It independently tracks AW, W and AR handshakes, checks the translated request index and data, prevents duplicate or unauthorized transfers, and checks response codes and stability under backpressure. Only the initial reset is assumed. Later reset, channel ordering, payloads and response readiness are unconstrained.

The concrete 1,024-word SMT memory timed out during cover search at 90 seconds. [The harness](../formal/axil_bmc.ys) instead allows every possible SRAM read value on every cycle. That includes the concrete memory's responses. The proof concerns bus safety through 12 steps, with no claim about eventual progress, stored contents or unbounded execution. [Overlay simulation](pynq-z2.md#overlay-regression) exercises the full memory.

With Yosys 0.52 and Z3 4.13.3, all 17 assertions passed with one reset assumption. The solver reached all four covers by step 8, including stalled concurrent read and write responses, a rejected `0x1040` write, a rejected `0x2000` read and an acknowledged zero-strobe write. Four independent negative controls in temporary RTL copies failed as expected. Ignoring strobes, bypassing the write decoder or using live WDATA failed at step 3. Bypassing the read decoder failed at step 4. These checks are separate from the 12 core mutants above.

## Real Bugs Caught & Fixed During Verification

| Bug Caught By | Root Cause | Fix |
| --- | --- | --- |
| `mbist_faults_tb` | Solid `0`/`1` March C− masks intra-word same-polarity `CFid` | Added 4 selectable data backgrounds (`bg_sel` `00/01/10/11`) in `memshield_mbist.sv` |
| `memshield_pynq_tb` | `BTN3` scrub clear left prior `SW=11` stuck-at injector armed | Disarm injector on `BTN3` whenever `sw != 11` |
| `tb_memshield_cov.cpp` | **1-cycle back-to-back `mbist_start` race:** writing `mbist_start \| clr_alerts` on the single exit cycle (`state_q == ST_MBIST && !mbist_busy`) cleared `done` while silently dropping `start` | Permitted `cmd_mbist_start` on `(state_q == ST_MBIST) && !mbist_busy` in `memshield_ctrl.sv` |
| Vivado `build_pynq_axi_overlay.tcl` | Missing `processing_system7` `DDR`/`FIXED_IO` automation produced `100` `Netlist 29-160` critical warnings; default strategy missed `100 MHz` by `-13 ps` | Added external `DDR`/`FIXED_IO` automation, `Performance_ExplorePostRoutePhysOpt`, and pre-registered read-path fault-match/mask registers in `memshield_ctrl.sv` |

## Verilator coverage by build

The original report recorded `659/677` points (`97.0%` as printed, 18 unhit). [CI on `a97c43e`](https://github.com/shiventaparia/MemShield/actions/runs/52590428998) and local runs of the baseline and review branch with Verilator 5.032 report `579/624` (`92.00%` as printed, 45 unhit). Both local runs passed `108/108` checks over `264,168` cycles. A separate `make coverage` run with the ASIC toolchain’s Verilator 5.054 also passed all 108 checks and gave separate line (73/77), branch (102/114), expression (261/293) and toggle (2,788/3,440) counts. Compare counts with the same tool version and flags. Run `make coverage` to inspect the annotations in `build/cov_annotate/`.
