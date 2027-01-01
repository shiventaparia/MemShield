# MemShield v2 on PYNQ-Z2 (`xc7z020clg400-1`)

MemShield ships **two** PYNQ-Z2 hardware flows targeting **4 KiB of real Zynq Block RAM** (`1,024 × 39-bit` logical capacity = 32-bit payload + 7-bit OpenTitan SECDED ECC):

1. **Standalone PL-only interactive demo** ([`fpga/memshield_pynq_z2.sv`](../fpga/memshield_pynq_z2.sv), `NUM_SPARES=0`) — zero external wiring, zero Block Design required. Flash `memshield_pynq_z2.bit` via Vivado Hardware Manager or `pynq.Bitstream(...).download()` and drive fault injection, scrubbing, and March C− MBIST directly from the onboard switches and buttons. *(Standalone PL demo uses `NUM_SPARES=0`; BISR spare-word repair is demonstrated on the AXI4-Lite PS+PL overlay.)*
2. **PS + PL AXI4-Lite Overlay** ([`rtl/memshield_axil.sv`](../rtl/memshield_axil.sv), [`scripts/build_pynq_axi_overlay.tcl`](../scripts/build_pynq_axi_overlay.tcl), `NUM_SPARES=2` → `1,026 × 39-bit` physical storage) — maps the 4 KiB ECC BRAM (`0x0000..0x0FFC`), legacy bank-0 CSRs (`0x1000..0x103C`), unmapped `SLVERR` gap (`0x1040..0x107C`), and extended bank-1 BISR/7-BG/scrub CSRs (`0x1080..0x10BC`) at `0x43C0_0000`, driven from Jupyter via `ol.memshield_0.mmio` with [`pynq/memshield_pynq.py`](../pynq/memshield_pynq.py) and [`pynq/MemShield_Demo.ipynb`](../pynq/MemShield_Demo.ipynb).

## AXI4-Lite Access Contract

Use aligned 32-bit MMIO within the mapped ranges (`0x0000..0x0FFC`, `0x1000..0x103C`, `0x1080..0x10BC`). Offset `0x1000` is `CTRL` (bit 2 starts **destructive** MBIST; bit 31 = `cmd_only`). Offset `0x1040..0x107C` intentionally remains **unmapped** and returns `SLVERR`.

| Operation | Response | Effect |
| --- | --- | --- |
| Mapped read | `OKAY` | Includes uncorrectable ECC errors (`irq_ue`, `STATUS`, `ERR_CNT`, `LAST_ERR` report UE). |
| Mapped write with `WSTRB=0xF` | `OKAY` | One controller request. Overlapping `mbist_start` while busy returns `SLVERR` and sets `STATUS[16]`. |
| Mapped write with `WSTRB=0x0` | `OKAY` | No operation (zero SRAM requests, no injector consumption). |
| Partial RAM write (`WSTRB` `1..14`) | `OKAY` / `SLVERR` | ECC-safe RMW; returns `SLVERR` without modifying memory if existing word has UE. |
| Partial CSR write (`WSTRB` `1..14`) | `SLVERR` | No controller request. |
| Misaligned or unmapped access (incl. `0x1040`, `0x2000`) | `SLVERR` | No controller request. Reads return zero. |

> A raw access returning `SLVERR` may cause a Zynq data abort. Run invalid-access checks **only in simulation**.

## Overlay & Driver Simulation (`make overlay`)

`make overlay` connects [`pynq/memshield_pynq.py`](../pynq/memshield_pynq.py) directly to the Icarus AXI master ([`tb/overlay_tb.sv`](../tb/overlay_tb.sv)) and the exact Vivado block-design wrapper ([`fpga/memshield_axil_bd.v`](../fpga/memshield_axil_bd.v), `NUM_SPARES=2`, `1,026 × 39b`).

Latest measured run: **`167,667` transactions PASSED** (`65,536` offsets checked, `64,480` invalid offsets rejected, `96` strobe/channel-order combos, `45` blocked partial `CTRL` writes, `2` one-shot injectors, `15` driver bounds checks, `3` `CTRL[31]` preservation checks, `1` overlap reject, full `1,024`-word R/W, `39/741` ECC matrix, UE non-writeback, autonomous scrub of ECC bit 36, **all 7 clean March C− backgrounds** at `march_cyc=15,360` + `init_cyc=1,024`, stuck-at detection at words `0/512/1023`, and the **7-step BISR demo**: healthy → SA1@bit35 word 9 → spare test → detect/allocate spare #0 with `multi_hit=1` → logical post-repair verify → clean host R/W `0xCAFEBABE` with `0` CE/UE).

`python3 pynq/memshield_pynq.py --selftest` exercises `_SecdedMockMMIO` (backed by `scripts/secded_ref.py`) covering SECDED correction/UE non-writeback, overlapping start refusal, `bg_sel=6`, 7-BG API, BISR caps/spare test, and timeout abort + injector disarm recovery.

## Measured Vivado 2022.2 XC7Z020 Results (`xc7z020clg400-1`)

### Revised v2 RTL (Measured Locally with Vivado 2022.2)

| Build | Slice LUTs | Slice Regs (FFs) | BRAM Tiles | DSPs | `WNS` @ 100 MHz | `WHS` @ 100 MHz | Est. `Fmax`\* | Power (Total / Dyn) | Status |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | --- |
| `memshield_pynq_z2` v2 (PL-only, `NUM_SPARES=0`) | **`772`** (`1.45%`) | **`489`** (`0.46%`) | **`1.5`** (`1×RAMB36E1 + 1×RAMB18E1`) | `0` | **`+0.307 ns`** | `+0.122 ns` | `~103.2 MHz` | `0.231 W` / `0.123 W` | **Timing CLOSED, `.bit` built** (`0` DRC errors) |
| `memshield_bd_wrapper` v2 (PS7 + AXI + `NUM_SPARES=2`) | **`2,000`** (`3.76%`) | **`1,370`** (`1.29%`) | **`2.5`** (`2×RAMB36E1 + 1×RAMB18E1`) | `0` | **`-0.699 ns`** | `+0.084 ns` | `~93.5 MHz` | `1.682 W` / `1.546 W` (`1.526 W` PS7) | **Routed (`0` DRC errors), misses 100 MHz** |

\* Estimated from `1000 / (10.000 - WNS)` on the post-route netlist.

**Exact v2 bitstream & timing notes:**
- **v2 PL-only bitstream:** `build/pynq_z2_pl/memshield_pynq_z2.bit` (`4,045,677` bytes, SHA-256 `1C0F9A55DEEBDE7A1D27045071E5C0E612B5DD58CF5AB7AE86B132993756B249`, gitignored).
- **v2 PS7 overlay timing finding (two real iterations measured):**
  1. First route reported `WNS = -1.156 ns` (`-0.312 ns` post-route physopt) with critical path `u_scrubber/defer_cnt_q_reg[10]/C → g_bram.u_sram/mem_reg_0/DIADI[1]` (`12` logic levels). Registering `defer_hit_q` in `rtl/memshield_scrubber.sv` eliminated that comparator path completely.
  2. Second route (`defer_hit_q` applied) reported `WNS = -0.699 ns` (`63` failing endpoints / `3,689`, `WHS = +0.084 ns`, `0` DRC errors) on `awaddr_q_reg[12]/C → AXI decode → BISR LUT → 16-bit inj_wr_match (CARRY4×3) → RAMB36E1/DIADI[0]` (`14` logic levels, `9.799 ns` delay). Because `build_pynq_axi_overlay.tcl` strictly enforces positive slack, it halted before copying `memshield.bit`/`.hwh`.
  3. **Path to close 100 MHz (future work):** either lower `PCW_FPGA0_PERIPHERAL_FREQMHZ` to `80–90 MHz` or pipeline `aw_is_ram` / pre-register `inj_wr_match` (mirroring the `inj_rd_match_q` optimization). Notice also the real BRAM jump from `1.5 → 2.5` tiles (`1,024 → 1,026 × 39` crosses the `1K` Block RAM address boundary).

### Archived v1 Baseline (Pre-AXI-Hardening, Pre-BISR — Preserved for Comparison)

| Build | Slice LUTs | Slice Regs (FFs) | BRAM Tiles | `WNS` / `WHS` @ 100 MHz | `Fmax` | Power |
| --- | ---: | ---: | ---: | :---: | ---: | ---: |
| `memshield_pynq_z2` v1 | `722` (`1.36%`) | `458` (`0.43%`) | `1.5` | `+1.054` / `+0.122 ns` | `~111.8 MHz` | `0.231 W` |
| `memshield_axil` v1 (OOC) | `897` (`1.69%`) | `532` (`0.50%`) | `1.5` | `+0.108` / `+0.143 ns` | `101.09 MHz` | `0.121 W` |
| `memshield_bd_wrapper` v1 | `1,301` (`2.45%`) | `1,035` (`0.97%`) | `1.5` | `+0.250` / `+0.057 ns` | `~102.6 MHz` | `1.682 W` |

Archived v1 SHAs (gitignored): PL-only `AC09F745...603`, PS7 overlay `.bit` `E8C6E90B...D53`, `.hwh` `319255B3...2A5`.

## Standalone PL-Only Board Controls & LED Guide

All pin assignments match the official TUL PYNQ-Z2 master XDC ([`fpga/memshield_pynq_z2.xdc`](../fpga/memshield_pynq_z2.xdc)). The 125 MHz Ethernet PHY clock (`H16`) feeds `PLLE2_BASE` to produce a `100 MHz` core clock.

| Control | Pin | Function |
| --- | --- | --- |
| `BTN0` | `D19` | Reset (active high, 4-FF sync). On release, auto-runs clean 1,024-word March C− across the entire BRAM. |
| `SW[1:0]` | `M19`, `M20` | `00` clean · `01` 1-bit SEU (bit 11, word 9) · `10` 2-bit MBU (bits 0&1, word 9) · `11` persistent SA1 (ECC bit 35, word 9). |
| `BTN1` | `D20` | Run `Write → Fault Inject → Read #1 → Read #2` on word 9. |
| `BTN2` | `L20` | Run full 1,024-word March C− MBIST (`163.84 µs` at 100 MHz incl. zero-init sweep). |
| `BTN3` | `L19` | Disarm injector (if `SW != 11`), clear alerts/counters, trigger `scrub_once` sweep. |

| LED | Pin(s) | Meaning |
| --- | --- | --- |
| `LD0` | `R14` | Heartbeat (~1.5 Hz when PLL locked) |
| `LD1` | `P14` | Last `BTN1` demo matched expected ECC/scrub behavior |
| `LD2` | `N16` | March C− MBIST `DONE` |
| `LD3` | `M14` | March C− MBIST `PASS` |
| `LD4` (RGB) | `N15`/`G17`/`L15` | ECC health: Green=clean · Yellow=CE healed · Red=UE detected |
| `LD5` (RGB) | `M15`/`L14`/`G14` | MBIST/Scrub: Blue=busy · Green=pass · Red=fail |

## Build Commands (Vivado 2022.2)

```powershell
C:\Vivado\2022.2\bin\vivado.bat -mode batch -nojournal -nolog -source scripts\build_pynq_pl.tcl
C:\Vivado\2022.2\bin\vivado.bat -mode batch -nojournal -nolog -source scripts\build_pynq_impl.tcl -tclargs axil
C:\Vivado\2022.2\bin\vivado.bat -mode batch -nojournal -nolog -source scripts\build_pynq_axi_overlay.tcl
```

> **Physical board validation pending:** Bring-up checklist lives in [docs/bringup-jan7.md](bringup-jan7.md). No physical PYNQ-Z2 hardware test report (`pynq_hw_report.json`) has been recorded yet.
