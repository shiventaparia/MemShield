# MemShield Architecture

![MemShield architecture block diagram](assets/architecture.svg)

## Overview

MemShield wraps OpenTitan's compact, Apache-2.0 odd-weight-column Hsiao SECDED `(39,32)` encoder and decoder (`prim_secded_39_32_enc.sv`, `prim_secded_39_32_dec.sv`) in a reliability-focused memory controller featuring:

- **Single shared encoder/decoder pair** across host reads, host writes, demand scrubbing, and background scrubbing.
- **Pipelined CE repair (`wb_data_q`)** that avoids cascading `dec → enc` in a single clock cycle, keeping critical paths short.
- **Pre-registered read-path fault matching** (`sa_addr_hit_q`, `inj_rd_match_q`, `sa_bit_mask_q`) latched at read launch / CSR write — removes the 16-bit address comparator and 39-bit shifter from the `SRAM → SECDED` critical path with zero added latency (proven equivalent by formal assertion #8).
- **Back-to-back MBIST restart safety**: permits `mbist_start` during the single `ST_MBIST && !mbist_busy` exit cycle so tight polling loops never lose a restart command.
- **Strict UE non-writeback invariant**: double-bit uncorrectable errors (`err == 2'b10`) assert sticky `irq_ue` / `ue_alert`, increment saturating `ue_cnt`, latch diagnostics (`LAST_ERR`), and **never** write back a potentially corrupted word.
- **Host-priority autonomous scrubber with bounded anti-starvation (`memshield_scrubber`)**: supports periodic sweeping (`SCRUB_INTERVAL`) and one-shot full-memory sweeps (`CTRL.scrub_once`), pausing cleanly during MBIST. After `SCRUB_MAX_WAIT` consecutive deferred cycles (configurable parameter, default `64`, must be `>= 1`), the scrubber asserts `force_req` so the controller drops `req_ready` in `ST_IDLE` and grants one scrub step. Worst-case added host latency is **2 cycles** for a clean/UE scrub read (`ST_IDLE` grant + `ST_SCRUB_WAIT`) or **3 cycles** for a CE repair (`ST_IDLE` grant + `ST_SCRUB_WAIT` + `ST_SCRUB_WB`), occurring at most once per `SCRUB_MAX_WAIT` deferred cycles.
- **Canonical 6-element March C− MBIST (`memshield_mbist`)**: operates directly on raw 39-bit codewords (covering both 32 data bitcells and 7 ECC parity bitcells) with four selectable data backgrounds (`00`: solid `0`, `01`: `0x2A_AAAA_AAAA`, `10`: `0x33_3333_3333`, `11`: `0x0F_0F0F_0F0F`) to address intra-word coupling faults. **Destructive operation:** both March C− completion and `mbist_abort` destroy prior memory contents and execute a full zero-codeword initialization sweep (`ELEM_CLR = 6`) before releasing `mbist_busy`, leaving every word at valid `39'h0`.
- **Programmable fault injector**: supports one-shot write-path XOR (SEU/MBU), one-shot read-path XOR (transient read disturb), and persistent single-cell stuck-at (`mode = 2'b11`) for live silicon MBIST self-test.

## Controller FSM

| State | Responsibility | `req_ready` |
| --- | --- | --- |
| `ST_IDLE` | Dispatches host write/read (strict priority unless `scrub_force_req`), CSR access, MBIST start, or background scrub read. | `!scrub_force_req` |
| `ST_HOST_RD_WAIT` | Decodes 1-cycle SRAM read data; returns `rsp_valid`/`rsp_rdata`/`rsp_err`. On CE with `demand_scrub_en`, latches `wb_data_q` and enters `ST_DEMAND_WB`. On UE, returns to `ST_IDLE`. | `0` |
| `ST_DEMAND_WB` | Re-encodes `wb_data_q` through shared encoder and atomically repairs SRAM bitcell before accepting next host command. | `0` |
| `ST_SCRUB_WAIT` | Decodes background scrub read. On CE, enters `ST_SCRUB_WB`. On clean or UE, advances scrubber and returns to `ST_IDLE`. | `0` |
| `ST_SCRUB_WB` | Atomically writes repaired codeword back to `wb_addr_q`, increments `scrub_fix_cnt`, advances scrubber. | `0` |
| `ST_MBIST` | Grants exclusive SRAM port ownership to March C− engine; CSR bank stays accessible for live status polling and `mbist_abort`. | `req_is_csr` |

## CSR Register Map (`req_is_csr = 1`, `req_addr[3:0]`)

| Offset | Name | Access | Description |
| ---: | --- | --- | --- |
| `0x0` | `CTRL` | R/W | `[0]` `scrub_en`, `[1]` `demand_scrub_en` (reset `1`), `[2]` `mbist_start` (W1S), `[3]` `scrub_once` (W1S), `[4]` `clr_counters` (W1S), `[5]` `clr_alerts` (W1S), `[6]` `mbist_abort` (W1S), `[8:7]` `mbist_bg_sel`, `[31]` `cmd_only` (WO: leave `[0]`, `[1]`, `[8:7]` unchanged; command-only `mbist_start` uses stored `mbist_bg_sel`) |
| `0x1` | `STATUS` | RO | `[0]` `mbist_busy`, `[1]` `mbist_done`, `[2]` `mbist_fail`, `[3]` `scrub_busy`, `[4]` `ce_alert`, `[5]` `ue_alert`, `[7:6]` `last_err_type`, `[11:8]` `scrub_addr[3:0]`, `[14:12]` `mbist_elem`, `[15]` `inj_arm` |
| `0x2` | `SCRUB_INTERVAL` | R/W | `[15:0]` idle cycles between background scrub reads (reset `16`; `0` = continuous back-to-back when host idle) |
| `0x3` | `ERR_CNT` | RO | `[15:0]` saturating `ce_cnt`, `[31:16]` saturating `ue_cnt` |
| `0x4` | `SCRUB_CNT` | RO | `[15:0]` saturating `scrub_fix_cnt`, `[31:16]` saturating `scrub_pass_cnt` |
| `0x5` | `LAST_ERR` | RO | `[6:0]` `last_syndrome`, `[7]` `last_err_from_scrub`, `[23:8]` `last_err_addr` |
| `0x6` | `MBIST_FAIL_INFO` | RO | `[15:0]` `mbist_fail_addr`, `[18:16]` `mbist_fail_elem`, `[31:20]` saturating `mbist_fail_cnt[11:0]` |
| `0x7` | `MBIST_MASK_LO` | RO | First failing 39-bit mismatch mask `[31:0]` |
| `0x8` | `MBIST_MASK_HI` | RO | First failing 39-bit mismatch mask `[38:32]` |
| `0x9` | `INJ_MASK_LO` | R/W | Fault injection XOR mask `[31:0]` |
| `0xA` | `INJ_MASK_HI` | R/W | Fault injection XOR mask `[38:32]` |
| `0xB` | `INJ_CTRL` | R/W | `[1:0]` mode (`00` off, `01` 1-shot WR XOR, `10` 1-shot RD XOR, `11` persistent stuck-at), `[2]` `addr_match`, `[3]` `inj_arm`, `[23:8]` `inj_addr`, `[29:24]` `inj_bit` (0..38), `[30]` `inj_sa_val` |
| `0xC` | `INJ_COUNT` | RO | `[15:0]` saturating count of injected fault events |
| `0xD` | `VERSION` | RO | `0x4D53_0100` (`"MS"` v1.0) |
| `0xE` | `CONFIG` | RO | `[15:0]` `DEPTH`, `[23:16]` `32` (data bits), `[31:24]` `7` (ECC bits) |
| `0xF` | `RAW_ECC_LAST` | RO | `[6:0]` clean check bits from most recent host write (pre-injection) |

## Word-Oriented March C− & Data Backgrounds

Canonical solid-background (`bg_sel = 2'b00`) March C− executes **6 elements (10N SRAM accesses)**:

- **M0**: $\Uparrow(w0)$
- **M1**: $\Uparrow(r0, w1)$
- **M2**: $\Uparrow(r1, w0)$
- **M3**: $\Downarrow(r0, w1)$
- **M4**: $\Downarrow(r1, w0)$
- **M5**: $\Uparrow(r0)$

With synchronous 1-cycle read-check separation, `DEPTH = 16` completes in **240 cycles** (2.4 µs at 100 MHz, 4.8 µs at 50 MHz). Solid backgrounds detect 100% of stuck-at, transition, address-aliasing, and inter-word coupling faults across both data and ECC parity bitcells. As expected for word-oriented March C−, same-word same-polarity idempotent coupling faults (`CFid`) are masked under solid `0`/`1` and exposed by complementary data backgrounds (`bg_sel = 01/10/11`). Full arbitrary `(i, j)` intra-word coverage across 39-bit words requires $1 + \lceil \log_2 39 \rceil = 7$ algorithmic backgrounds.

## SECDED(39,32) Matrix & Triple-Bit Characterization

![Hsiao SECDED(39,32) parity-check matrix](assets/secded_matrix.svg)

Because every data column has odd weight 3 and every check column has weight 1:
- All **39** single-bit errors produce unique odd-weight syndromes (`err = 2'b01`) and are corrected exactly.
- All **741** double-bit pairs produce non-zero even-weight syndromes (`err = 2'b10`) and are detected without write-back.
- All **9,139** triple-bit errors produce odd-weight syndromes (`err = 2'b01`): **9,136** miscorrect a fourth bit; **3** check-bit-only triples do not match any data-bit column and leave the 32-bit payload unaltered; **0** are silent.
