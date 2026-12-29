# MemShield on PYNQ-Z2 (`xc7z020clg400-1`)

MemShield ships **two** PYNQ-Z2 hardware flows targeting **4 KiB of real Zynq Block RAM** (`1,024 × 39-bit` = 32-bit payload + 7-bit OpenTitan SECDED ECC):

1. **Standalone PL-only interactive demo** ([`fpga/memshield_pynq_z2.sv`](../fpga/memshield_pynq_z2.sv)) — zero external wiring, zero Block Design required. Flash `memshield_pynq_z2.bit` via Vivado Hardware Manager or `pynq.Bitstream(...).download()` and drive fault injection, scrubbing, and March C− MBIST directly from the onboard switches and buttons.
2. **PS + PL AXI4-Lite Overlay** ([`rtl/memshield_axil.sv`](../rtl/memshield_axil.sv), [`scripts/build_pynq_axi_overlay.tcl`](../scripts/build_pynq_axi_overlay.tcl)) — maps the 4 KiB ECC BRAM (`0x0000..0x0FFC`) and all 16 CSR registers (`0x1000..0x103C`) at `0x43C0_0000`, driven from Jupyter Notebook with [`pynq/memshield_pynq.py`](../pynq/memshield_pynq.py) and [`pynq/MemShield_Demo.ipynb`](../pynq/MemShield_Demo.ipynb).

> **Safety note for PYNQ Linux:** `memshield_axil` intentionally returns AXI `OKAY` (`2'b00`) even on uncorrectable double-bit ECC errors (UE) so Python `MMIO.read()` never raises a Zynq Data Abort / kernel bus fault. UE events are signaled through `irq_ue` (wired to PS7 `IRQ_F2P`), `STATUS.ue_alert`, `ERR_CNT`, and `LAST_ERR`.

## Standalone PL-Only Board Controls & LED Guide

All pin assignments match the official TUL PYNQ-Z2 master XDC ([`fpga/memshield_pynq_z2.xdc`](../fpga/memshield_pynq_z2.xdc)). The 125 MHz Ethernet PHY clock (`H16`) feeds `PLLE2_BASE` to produce a `100 MHz` core clock.

### Inputs

| Control | Pin | Function |
| --- | --- | --- |
| `BTN0` | `D19` | Reset (active high, synchronized 4-FF chain). On release, auto-runs a clean 1,024-word March C− self-test across the entire BRAM. |
| `SW[1:0]` | `M19`, `M20` | Fault injection mode: **`00`** clean · **`01`** 1-bit SEU (data bit 11, word 9) · **`10`** 2-bit MBU (bits 0 & 1, word 9) · **`11`** persistent stuck-at-1 (ECC check bit 35, word 9). |
| `BTN1` | `D20` | Run `Write → Fault Inject (per SW) → Read #1 → Read #2` on word 9 (`0xCAFE_BABE`, or `0x0000_0000` for `SW=11`). |
| `BTN2` | `L20` | Run full **1,024-word March C− MBIST** (`153.6 µs` at 100 MHz). Arms stuck-at-1 on ECC bit 35 iff `SW == 11`. |
| `BTN3` | `L19` | Disarm injector (if `SW != 11`), clear alerts/counters, and trigger full 1,024-word background scrub sweep (`scrub_once`). |

### LEDs & RGB Indicators

| LED | Pin(s) | Meaning |
| --- | --- | --- |
| `LD0` | `R14` | Heartbeat (~1.5 Hz blink when PLL is locked and `100 MHz` clock is alive) |
| `LD1` | `P14` | Last `BTN1` demo sequence **matched expected ECC/scrub behavior** |
| `LD2` | `N16` | March C− MBIST **DONE** |
| `LD3` | `M14` | March C− MBIST **PASS** (ON = clean pass; OFF = fault caught) |
| `LD4` (RGB) | `N15`/`G17`/`L15` | **ECC Health:** **Green** = clean · **Yellow** = CE corrected & healed · **Red** = UE uncorrectable detected |
| `LD5` (RGB) | `M15`/`L14`/`G14` | **MBIST / Scrub:** **Blue** = busy (stretched ~250 ms for visibility) · **Green** = pass · **Red** = fail |

### Step-by-Step Board Demo (30 Seconds)

1. Download `memshield_pynq_z2.bit` → auto-boot runs 1,024-word March C− → `LD0` blinks, `LD2=ON`, `LD3=ON`, `LD4=Green`, `LD5=Green`.
2. Leave `SW = 00`, press `BTN1` → `LD1=ON`, `LD4=Green` (clean R/W verified).
3. Flip `SW = 01`, press `BTN1` → `LD1=ON`, `LD4=Yellow` (data bit 11 flipped, corrected live on Read #1, healed by demand scrub on Read #2).
4. Flip `SW = 10`, press `BTN1` → `LD1=ON`, `LD4=Red` (double-bit fault detected on both Read #1 and Read #2 — proves UE non-writeback).
5. Flip `SW = 11`, press `BTN2` → `LD5` flashes Blue then turns **Red**, `LD3=OFF` (March C− catches persistent stuck-at-1 on **ECC check bit 35**).
6. Flip `SW = 00`, press `BTN3` then `BTN2` → `LD4=Green`, `LD5=Green`, `LD3=ON`.

## Build Commands (Vivado 2022.2)

```powershell
# 1. Build standalone PL-only bitstream (build/pynq_z2_pl/memshield_pynq_z2.bit)
C:\Vivado\2022.2\bin\vivado.bat -mode batch -nojournal -nolog -source scripts\build_pynq_pl.tcl

# 2. Out-of-context XC7Z020 utilization, timing & Fmax sweep (axil or ctrl_ff)
C:\Vivado\2022.2\bin\vivado.bat -mode batch -nojournal -nolog -source scripts\build_pynq_impl.tcl -tclargs axil

# 3. Full Zynq PS7 + AXI4-Lite Overlay (.bit + .hwh for Jupyter)
C:\Vivado\2022.2\bin\vivado.bat -mode batch -nojournal -nolog -source scripts\build_pynq_axi_overlay.tcl
```

## Measured Vivado 2022.2 XC7Z020 Results

All results below are post-route on `xc7z020clg400-1` (`0` routing errors, `0` DRC errors, `0` critical warnings):

| Build | Slice LUTs | Slice Regs (FFs) | BRAM Tiles | DSPs | `WNS` @ 100 MHz | `WHS` @ 100 MHz | `Fmax` | Power (Total / Dyn) |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| `memshield_pynq_z2` (PL-only demo + PLL + `memshield_pynq_z2.bit`) | **`700`** (`1.32%`) | **`449`** (`0.42%`) | **`1.5`** (`1×RAMB36E1 + 1×RAMB18E1`) | `0` | **`+0.826 ns`** | `+0.131 ns` | `~109.0 MHz`\* | `0.235 W` / `0.127 W` |
| `memshield_axil` (OOC AXI4-Lite IP, 2 ns I/O budgets) | **`930`** (`1.75%`) | **`490`** (`0.46%`) | **`1.5`** (`1×RAMB36E1 + 1×RAMB18E1`) | `0` | **`+0.216 ns`** | `+0.158 ns` | **`102.19 MHz`** | `0.119 W` / `0.017 W` |
| `memshield_bd_wrapper` (full PS7 + AXI Interconnect + `memshield.bit`/`.hwh`) | **`1,335`** (`2.51%`) | **`993`** (`0.93%`) | **`1.5`** (`1×RAMB36E1 + 1×RAMB18E1`) | `0` | **`+0.249 ns`** | `+0.041 ns` | `~102.6 MHz`\* | `1.682 W` / `1.546 W` (`1.526 W` PS7) |

\* Estimated from `1000 / (10.000 - WNS)` on the routed netlist (`memshield_bd_wrapper` uses `Flow_PerfOptimized_high` + `Performance_ExplorePostRoutePhysOpt`, which closed a `-0.013 ns` single-path miss from default strategy to `+0.249 ns` with `0` failing endpoints out of `2,587`); `memshield_axil` `Fmax` is measured via a 12-step post-route binary search (`build_pynq_impl.tcl`).

### Bitstreams & Critical Paths

- **Generated PL-only bitstream:** `build/pynq_z2_pl/memshield_pynq_z2.bit` (`4,045,677` bytes, SHA-256 `0FBC951ADC40BAE527F1372A06F743D465BD997A142EB5393340A9D48EA7B928`, gitignored; reproduce with `scripts/build_pynq_pl.tcl`).
- **Generated PS7 + AXI4-Lite overlay:** `build/pynq_z2_axi/memshield.bit` (`4,045,680` bytes, SHA-256 `43A637555104975CC2FB4DA63B88644898B4B3A6E747AF5FB39E564C7FD5E036`) + `build/pynq_z2_axi/memshield.hwh` (`148,595` bytes, SHA-256 `BF86AB825F2A6D592AD45BECB13FD421F5530D510AC01A87C86684D722A86092`), gitignored; reproduce with `scripts/build_pynq_axi_overlay.tcl`.
- **PL-only critical path:** `u_core/u_sram/mem_reg_0/CLKARDCLK → u_core/u_ctrl/ce_cnt_q_reg[1]/CE` (`8.910 ns`: `3.198 ns` logic + `5.712 ns` route, `6` logic levels).
- **AXI4-Lite critical path:** `u_ctrl/sram_addr_q_reg[0]/C → u_ctrl/ce_cnt_q_reg[4]/CE` (`9.495 ns`: `2.575 ns` logic + `6.920 ns` route, `10` logic levels).
- **PS7 overlay critical path:** `memshield_0/.../inj_addr_q_reg[4]/C → ue_cnt_q_reg[15]/CE` (`9.339 ns`: `2.981 ns` logic + `6.358 ns` route, `10` logic levels).
- **Note on higher `Fmax`:** enabling Block RAM's output register (`DOA_REG=1`) or pipelining the fault-injector output before `prim_secded_39_32_dec` would shorten this path at the cost of 1 extra read-latency cycle.
- **Note on hardware testing:** both `.bit` files (and `memshield.hwh`) build cleanly with `0` errors, `0` critical warnings, `0` DRC errors, and positive setup/hold slack at `100 MHz`; physical on-board verification on a PYNQ-Z2 remains pending.
