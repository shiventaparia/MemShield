# MemShield v2 Architecture

![MemShield v2 architecture block diagram](assets/architecture.svg)

## Overview

MemShield wraps OpenTitan's compact, Apache-2.0 odd-weight-column Hsiao SECDED `(39,32)` encoder and decoder (`prim_secded_39_32_enc.sv`, `prim_secded_39_32_dec.sv`, kept verbatim) in a parameterized, fault-tolerant memory controller featuring:

- **Single shared encoder/decoder pair** across host reads, host writes, partial-write RMW, demand scrubbing, and background scrubbing.
- **Pipelined CE repair (`wb_data_q`)** that avoids cascading `dec → enc` in a single clock cycle, keeping critical paths short.
- **ECC-safe partial-write RMW (`req_wstrb`)**: mapped RAM writes with `wstrb` in `1..14` execute read-decode-merge-encode-write in `ST_HOST_RMW_WAIT`; on UE (`err == 2'b10`) the write aborts without modifying memory and returns `SLVERR`. `wstrb == 0` is an `OKAY` no-op with zero SRAM requests and zero injector consumption. Partial CSR writes return `SLVERR`.
- **Pre-registered read-path fault matching** (`sa_addr_hit_q`, `inj_rd_match_q`, `sa_bit_mask_q`) latched at read launch / CSR write to keep the 16-bit comparator and 39-bit shifter off the `SRAM → SECDED` critical path.
- **Strict UE non-writeback invariant**: double-bit uncorrectable errors (`err == 2'b10`) assert sticky `irq_ue` / `ue_alert`, increment saturating `ue_cnt`, latch diagnostics (`LAST_ERR`), and **never** write back a potentially corrupted word.
- **Word-level BISR / BIRA (`memshield_bisr`)**: parameterized `NUM_SPARES` extra physical 39-bit words appended at `[DEPTH .. DEPTH + NUM_SPARES - 1]` with spare-first testing, duplicate-address suppression (`multi_hit`), even-parity table protection, physical diagnostic bypass, logical post-repair verification, and spare-exhaustion reporting.
- **Host-priority autonomous scrubber with bounded anti-starvation (`memshield_scrubber`)**: periodic & one-shot sweeps, `SCRUB_MAX_WAIT = 64` forced preemption, optional `scrub_high_prio`, adaptive interval tightening on CE events, repeated-error address tracking, CE threshold alerting, and configurable `IRQ_MASK`.
- **7-background March C− MBIST with deterministic zero-init recovery (`memshield_mbist`)**: operates directly on raw 39-bit codewords (32 data + 7 ECC parity bits) with 7 backgrounds (`bg0..bg6`) achieving `741/741` intra-word `CFid` coverage, range-scoped spare testing, overlapping-start rejection (`SLVERR` + `start_rej` + 4-bit `mbist_seq`), split `march_cyc` / `init_cyc` counters, and mandatory `ELEM_CLR` zero-codeword sweep on completion and abort.
- **Exact-depth flip-flop SRAM (`memshield_sram_ff`)**: explicit per-word `generate` storage avoids Yosys `memory_map` padding non-power-of-two BISR depths (e.g., `17`/`18`/`20`) up to `32` words.

> **BISR scope & honesty note:** Because word-addressed Block RAM and FF arrays do not expose physical row/column decoders, MemShield implements **spare-word redundancy** (not true physical row redundancy). The repair table is stored in **volatile parity-protected flip-flops** (not eFuse/OTP nonvolatile memory). Both facts are self-reported in `CSR_BISR_CAPS` (`0x108C`).

## Controller FSM

```mermaid
stateDiagram-v2
    [*] --> ST_IDLE
    ST_IDLE --> ST_HOST_RD_WAIT: host read (no preempt)
    ST_IDLE --> ST_HOST_RMW_WAIT: partial RAM write (wstrb 1..14)
    ST_IDLE --> ST_SCRUB_WAIT: scrub_rd_grant (idle or force_req/high_prio)
    ST_IDLE --> ST_MBIST: mbist_start / verify_start / spare_test_start
    ST_HOST_RD_WAIT --> ST_DEMAND_WB: CE && demand_scrub_en
    ST_HOST_RD_WAIT --> ST_IDLE: clean or UE (no WB)
    ST_HOST_RMW_WAIT --> ST_DEMAND_WB: clean or CE (merged writeback)
    ST_HOST_RMW_WAIT --> ST_IDLE: UE (abort, SLVERR, no WB)
    ST_DEMAND_WB --> ST_IDLE: atomic writeback (1 cyc)
    ST_SCRUB_WAIT --> ST_SCRUB_WB: CE
    ST_SCRUB_WAIT --> ST_IDLE: clean or UE (advance scrub addr)
    ST_SCRUB_WB --> ST_IDLE: atomic repair WB (1 cyc)
    ST_MBIST --> ST_IDLE: done && !busy (after ELEM_CLR)
```

| State | Responsibility | `req_ready` |
| --- | --- | --- |
| `ST_IDLE` | Dispatches host full write, `wstrb=0` no-op, read, partial RMW, CSR access, MBIST start, or background scrub read. | `!scrub_preempt` |
| `ST_HOST_RD_WAIT` | Decodes 1-cycle SRAM read data; emits `rsp_valid`/`rsp_rdata`/`rsp_err`. On CE with `demand_scrub_en`, enters `ST_DEMAND_WB`. On UE, returns to `ST_IDLE`. | `0` |
| `ST_HOST_RMW_WAIT` | Decodes read word for partial-write `wstrb` (`1..14`). On UE, aborts with `rsp_err=2'b10` (`SLVERR`) and leaves memory intact. Otherwise merges enabled bytes into `wb_data_q` and enters `ST_DEMAND_WB`. | `0` |
| `ST_DEMAND_WB` | Re-encodes `wb_data_q` through shared encoder and atomically writes SRAM before accepting next host command. | `0` |
| `ST_SCRUB_WAIT` | Decodes background scrub read. On CE, enters `ST_SCRUB_WB`. On clean or UE, advances scrubber and returns to `ST_IDLE`. | `0` |
| `ST_SCRUB_WB` | Atomically writes repaired codeword to `wb_addr_q`, increments `scrub_fix_cnt`, advances scrubber. | `0` |
| `ST_MBIST` | Exclusive SRAM ownership for March C− (`ELEM_M0..M5` + `ELEM_CLR`). CSRs remain accessible for polling and abort; overlapping start requests return `rsp_err=2'b10` (`SLVERR`) and set `start_rej`. Permits clean back-to-back restart on the 1-cycle `!mbist_busy` exit edge. | `req_is_csr` |

## Word-Level BISR / BIRA Flow & Translation Examples

![MemShield BISR flow and address translation](assets/bisr_flow.svg)

Concrete examples (`ADDR_W=10`, `DEPTH=1,024`, `NUM_SPARES=2`, `PHY_ADDR_W=11`, `PHY_DEPTH=1,026`):

| Access Mode | Logical Address | Repair Table State | Physical Address Accessed |
| --- | --- | --- | --- |
| Normal host / scrub / logical verify | `0x008` (`8`) | Miss | `0x008` (`8`, main array) |
| Normal host / scrub / logical verify | `0x009` (`9`) | Hit entry `0` (`valid=1, spare_ok=1, parity OK → spare 0`) | `0x400` (`1,024`, spare #0) |
| Normal host / scrub / logical verify | `0x009` (`9`) | Entry `0` parity bit corrupted | `0x009` (entry disabled, `tbl_parity_err=1`) |
| Diagnostic physical MBIST (`bypass=1`) | `0x009` (`9`) | Ignored (never hides defective cells) | `0x009` (`9`, raw physical cell) |
| Spare-only test (`spare_test_start=1`) | Range `[1024..1025]` | Bypassed | `0x400..0x401` (tests spares before alloc) |

## Complete CSR Register Map

The AXI4-Lite slave (`memshield_axil`) maps RAM at `0x0000..0x0FFC` (aligned 32-bit), **Bank 0** CSRs at `0x1000..0x103C`, leaves **`0x1040..0x107C` strictly UNMAPPED (`SLVERR`)**, and maps **Bank 1** extended CSRs at `0x1080..0x10BC` (`req_csr_bank = 1`). All other offsets and misaligned accesses return `SLVERR` with zero controller requests.

### Bank 0 — Legacy v1 Compatible (`0x1000..0x103C`, `req_csr_bank = 0`)

| AXI Offset | Reg | Access | Description |
| ---: | --- | --- | --- |
| `0x1000` | `CTRL` | R/W | `[0]` `scrub_en`, `[1]` `demand_scrub_en` (reset `1`), `[2]` `mbist_start` (W1S), `[3]` `scrub_once` (W1S), `[4]` `clr_counters` (W1S), `[5]` `clr_alerts` (W1S), `[6]` `mbist_abort` (W1S), `[8:7]` `mbist_bg_sel[1:0]`, `[31]` `cmd_only` (WO: preserve `[0],[1],[8:7]`) |
| `0x1004` | `STATUS` | RO | `[0]` `mbist_busy`, `[1]` `mbist_done`, `[2]` `mbist_fail`, `[3]` `scrub_busy`, `[4]` `ce_alert`, `[5]` `ue_alert`, `[7:6]` `last_err_type`, `[11:8]` `scrub_addr[3:0]`, `[14:12]` `mbist_elem`, `[15]` `inj_arm`, `[16]` `mbist_start_rej`, `[19:17]` `mbist_bg_last_done`, `[23:20]` `mbist_seq`, `[24]` `mbist_aborted`, `[25]` `bisr_repairable`, `[26]` `bisr_unrepairable`, `[27]` `bisr_en`, `[28]` `bisr_remapped` |
| `0x1008` | `SCRUB_INTERVAL` | R/W | `[15:0]` idle cycles between scrub reads (reset `16`; `0` = continuous when idle) |
| `0x100C` | `ERR_CNT` | RO | `[15:0]` saturating `ce_cnt`, `[31:16]` saturating `ue_cnt` |
| `0x1010` | `SCRUB_CNT` | RO | `[15:0]` saturating `scrub_fix_cnt`, `[31:16]` saturating `scrub_pass_cnt` |
| `0x1014` | `LAST_ERR` | RO | `[6:0]` `last_syndrome`, `[7]` `last_err_from_scrub`, `[23:8]` `last_err_addr` |
| `0x1018` | `MBIST_FAIL_INFO` | RO | `[15:0]` `mbist_fail_addr` (physical), `[18:16]` `mbist_fail_elem`, `[31:20]` saturating `mbist_fail_cnt[11:0]` |
| `0x101C` | `MBIST_MASK_LO` | RO | First failing 39-bit mismatch mask `[31:0]` |
| `0x1020` | `MBIST_MASK_HI` | RO | First failing 39-bit mismatch mask `[38:32]` |
| `0x1024` | `INJ_MASK_LO` | R/W | Fault injection XOR mask `[31:0]` |
| `0x1028` | `INJ_MASK_HI` | R/W | Fault injection XOR mask `[38:32]` |
| `0x102C` | `INJ_CTRL` | R/W | `[1:0]` mode (`00` off, `01` 1-shot WR XOR, `10` 1-shot RD XOR, `11` persistent stuck-at), `[2]` `addr_match`, `[3]` `inj_arm`, `[23:8]` `inj_addr` (physical), `[29:24]` `inj_bit` (0..38), `[30]` `inj_sa_val` |
| `0x1030` | `INJ_COUNT` | RO | `[15:0]` saturating count of injected fault events |
| `0x1034` | `VERSION` | RO | `0x4D53_0100` (`"MS"` v1.0 legacy identity) |
| `0x1038` | `CONFIG` | RO | `[15:0]` logical `DEPTH`, `[23:16]` `32` (data bits), `[31:24]` `7` (ECC bits) |
| `0x103C` | `RAW_ECC_LAST` | RO | `[6:0]` clean check bits from most recent full host write |

### Bank 1 — Extended v2 (`0x1080..0x10BC`, `req_csr_bank = 1`)

| AXI Offset | Reg | Access | Description |
| ---: | --- | --- | --- |
| `0x1080` | `BISR_CTRL` | R/W | `[0]` `bisr_en`, `[1]` `auto_alloc`, `[2]` `bisr_clr` (W1S), `[5]` `verify_start` (logical post-repair MBIST, W1S), `[6]` `spare_test_start` (W1S), `[11:8]` `tbl_idx`, `[31]` `cmd_only` (update only `tbl_idx`) |
| `0x1084` | `BISR_STATUS` | RO | `[0]` `bisr_en`, `[1]` `spares_tested`, `[2]` `spares_pass`, `[3]` `repairable`, `[4]` `unrepairable`, `[5]` `spare_exhausted`, `[6]` `tbl_parity_err`, `[7]` `post_repair_verified`, `[11:8]` `num_spares`, `[15:12]` `spares_healthy`, `[19:16]` `spares_used`, `[23:20]` `defects_detected`, `[27:24]` `defects_unrepaired`, `[31:28]` `spare_bad_mask` |
| `0x1088` | `BISR_ENTRY` | RO | Selected repair table entry `tbl_idx`: `[15:0]` `bad_log_addr`, `[20:16]` `spare_idx`, `[21]` `valid`, `[22]` `spare_ok`, `[23]` `even_parity`, `[24]` `multi_hit` |
| `0x108C` | `BISR_CAPS` | RO | `[7:0]` `NUM_SPARES`, `[15:8]` granularity (`0` = word-level), `[23:16]` `PHY_ADDR_W`, `[24]` `nonvolatile` (`0` = volatile), `[25]` `parity_protected` (`1`) |
| `0x1090` | `MBIST_CTRL_EXT` | R/W | `[2:0]` `bg_sel` (`0..6`), `[3]` `all_bg_en` (sequential 7-BG sweep) |
| `0x1094` | `MBIST_STAT_EXT` | RO | `[2:0]` `bg_cur`, `[5:3]` `bg_last_done`, `[6]` `bg_all_done`, `[7]` `start_rej`, `[11:8]` `seq`, `[18:12]` `bg_fail_mask[6:0]`, `[21:19]` `first_fail_bg`, `[22]` `in_elem_clr`, `[23]` `aborted`, `[24]` `verify_logical` |
| `0x1098` | `MBIST_MARCH_CYC` | RO | Exact March C− execution cycles (`M0..M5`, excludes recovery) |
| `0x109C` | `MBIST_INIT_CYC` | RO | Exact zero-codeword recovery sweep cycles (`ELEM_CLR`) |
| `0x10A0` | `SCRUB_CTRL_EXT` | R/W | `[15:0]` `ce_thresh` (`0` = off), `[16]` `scrub_high_prio`, `[17]` `adaptive_en`, `[31:24]` `adaptive_min_interval` |
| `0x10A4` | `SCRUB_STAT_EXT` | RO | `[15:0]` full `scrub_addr`, `[31:16]` `scrub_eff_interval` |
| `0x10A8` | `SCRUB_ERR_TRACK` | RO | `[15:0]` `repeat_err_addr`, `[23:16]` `repeat_err_cnt`, `[24]` `ce_thresh_hit`, `[25]` `repeat_err_flag` |
| `0x10AC` | `IRQ_MASK` | R/W | `[0]` `ce`, `[1]` `ue`, `[2]` `ce_thresh`, `[3]` `bisr_unrep` (reset `4'b1000` so `bisr_unrep` is opt-in for legacy `irq_ue` compatibility) |
| `0x10B4` | `SCRUB_DEFER_MAX` | RO | `[15:0]` high-water mark of consecutive deferred scrub cycles |
| `0x10BC` | `VERSION_EXT` | RO | `0x4D53_0200` (`"MS"` v2.0 capability tag) |

## 7-Background March C− Timing & Execution

```mermaid
flowchart LR
    M0["M0: ⇑(wB)"] --> M1["M1: ⇑(rB, w~B)"]
    M1 --> M2["M2: ⇑(r~B, wB)"]
    M2 --> M3["M3: ⇓(rB, w~B)"]
    M3 --> M4["M4: ⇓(r~B, wB)"]
    M4 --> M5["M5: ⇑(rB)"]
    M5 -->|"all_bg_en && bg<6"| M0
    M5 -->|"last bg"| CLR["ELEM_CLR: ⇑(w0 SECDED)"]
    CLR --> IDLE["BIST_IDLE (done=1)"]
```

With 1-cycle synchronous read-check separation, one background executes `15 × N` March cycles (`240` cycles for `N=16`; `15,360` for `N=1,024`) plus `1 × N` recovery cycles (`ELEM_CLR`: `16` for `N=16`; `1,024` for `N=1,024`). Seven backgrounds (`bg0=0x00_0000_0000`, `bg1=0x2A_AAAA_AAAA`, `bg2=0x33_3333_3333`, `bg3=0x0F_0F0F_0F0F`, `bg4=0x00_FF00_FF00`, `bg5=0x00_FFFF_0000`, `bg6=0x7F_0000_0000`) separate every pair of bit positions `(i, j)` in a 39-bit word because `⌈log₂ 39⌉ = 6` partition vectors plus solid `0` = **7 backgrounds**. Measured `memshield_sys_tb` counts match `march_cyc = 1,680`, `init_cyc = 16` for a full 7-BG sweep at `N=16`.

## SECDED(39,32) Matrix & Triple-Bit Characterization

![Hsiao SECDED(39,32) parity-check matrix](assets/secded_matrix.svg)

- All **39** single-bit errors produce unique odd-weight syndromes (`err = 2'b01`) and are corrected exactly.
- All **741** double-bit pairs produce non-zero even-weight syndromes (`err = 2'b10`) and are detected without write-back.
- All **9,139** triple-bit errors produce odd-weight syndromes (`err = 2'b01`): **9,136** miscorrect a fourth bit; **3** check-bit-only triples leave the 32-bit payload unaltered; **0** are silent.
