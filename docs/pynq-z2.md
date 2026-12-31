# MemShield on PYNQ-Z2 (`xc7z020clg400-1`)

MemShield ships **two** PYNQ-Z2 hardware flows targeting **4 KiB of real Zynq Block RAM** (`1,024 × 39-bit` = 32-bit payload + 7-bit OpenTitan SECDED ECC):

1. **Standalone PL-only interactive demo** ([`fpga/memshield_pynq_z2.sv`](../fpga/memshield_pynq_z2.sv)) — zero external wiring, zero Block Design required. Flash `memshield_pynq_z2.bit` via Vivado Hardware Manager or `pynq.Bitstream(...).download()` and drive fault injection, scrubbing, and March C− MBIST directly from the onboard switches and buttons.
2. **PS + PL AXI4-Lite Overlay** ([`rtl/memshield_axil.sv`](../rtl/memshield_axil.sv), [`scripts/build_pynq_axi_overlay.tcl`](../scripts/build_pynq_axi_overlay.tcl)) — maps the 4 KiB ECC BRAM (`0x0000..0x0FFC`) and all 16 CSR registers (`0x1000..0x103C`) at `0x43C0_0000`, driven from Jupyter Notebook with [`pynq/memshield_pynq.py`](../pynq/memshield_pynq.py) and [`pynq/MemShield_Demo.ipynb`](../pynq/MemShield_Demo.ipynb).

## AXI access contract

Use aligned 32-bit MMIO within the two ranges above. The PS maps 64 KiB, but only 1,024 memory words and 16 CSR words are decoded. Offset `0x1000` is the real CTRL register. Writing bit 2 starts **destructive** MBIST. The driver checks word indices before issuing MMIO, including when arming a fault.

| Operation | Response | Effect |
| --- | --- | --- |
| Mapped read | `OKAY` | Includes uncorrectable ECC errors. Inspect `irq_ue`, STATUS, ERR_CNT and LAST_ERR. |
| Mapped write with `WSTRB=0xf` | `OKAY` | One controller request. Normal CSR access rules apply. |
| Mapped write with `WSTRB=0` | `OKAY` | No operation |
| Nonzero partial write | `SLVERR` | No controller request |
| Misaligned or unmapped access, including zero strobes | `SLVERR` | No controller request. Reads return zero. |

A raw access returning `SLVERR` may cause a Zynq data abort. Run the invalid-access tests **only in simulation**.

## Overlay regression

Run `make overlay` (also part of `make axil` and `make test`), `make formal-axil` and `make synth-xc7` from the repository root. The Python test connects [the notebook driver](../pynq/memshield_pynq.py) to an [Icarus AXI master](../tb/overlay_tb.sv) and the same [block-design module](../fpga/memshield_axil_bd.v) that Vivado instantiates. It stalls each response for three cycles and invalidates each master payload after acceptance.

On [`2135e6e`](https://github.com/shiventaparia/MemShield/tree/2135e6e), writes with strobes `0` and `1` each replaced a full word. Writing `0x2000` changed word zero and writing `0x36` to `0x1040` started MBIST. The revised simulation checked 65,536 read offsets, all 64,496 invalid write offsets, 96 RAM/CSR strobe and channel-order combinations, 45 masked CTRL writes, two one-shot injectors and 15 driver bounds cases.

The original notebook routine also left word 9 corrupted after its UE test. A second scan rediscovered the UE, moving LAST_ERR from word 12 to 9. The updated routine restores word 9 and issues one autonomous scan with demand repair disabled. After readback it observed one CE, one repair at word 12 and zero UEs. It also verified all 1,024 words after a full fill, 39 corrected and healed singles, 741 detected doubles, four clean March backgrounds and exact stuck-at signatures at words 0, 512 and 1,023.

CI saves `build/overlay_sim.json` without host timings or board claims. This simulation excludes PS7, the AXI interconnect and physical hardware. Reserve `pynq_hw_report.json` for a board run.

| Yosys 0.52 XC7 mapping of `memshield_axil_bd` | Estimated logic cells | FDRE + FDSE | RAMB18E1 |
| --- | ---: | ---: | ---: |
| `2135e6e` sources with the same synthesis command | 894 | 537 | 3 |
| Revised decoder | 927 | 553 | 3 |

Both runs used `synth_xilinx -family xc7 -noiopad` and passed `check -assert`. Yosys emitted the same 20 BRAM port-resizing warnings on both runs. These estimates exclude placement, routing and timing. The revised AXI IP and PS7 overlay still need Vivado implementation, a matching bitstream and handoff file, and [physical bring-up](bringup-jan7.md).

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

These historical results predate the AXI decoder change. All results below are post-route on `xc7z020clg400-1` (`0` routing errors, `0` DRC errors, `0` critical warnings):

| Build | Slice LUTs | Slice Regs (FFs) | BRAM Tiles | DSPs | `WNS` @ 100 MHz | `WHS` @ 100 MHz | `Fmax` | Power (Total / Dyn) |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| `memshield_pynq_z2` (PL-only demo + PLL + `memshield_pynq_z2.bit`) | **`722`** (`1.36%`) | **`458`** (`0.43%`) | **`1.5`** (`1×RAMB36E1 + 1×RAMB18E1`) | `0` | **`+1.054 ns`** | `+0.122 ns` | `~111.8 MHz`\* | `0.231 W` / `0.123 W` |
| `memshield_axil` (OOC AXI4-Lite IP, 2 ns I/O budgets) | **`897`** (`1.69%`) | **`532`** (`0.50%`) | **`1.5`** (`1×RAMB36E1 + 1×RAMB18E1`) | `0` | **`+0.108 ns`** | `+0.143 ns` | **`101.09 MHz`** | `0.121 W` / `0.018 W` |
| `memshield_bd_wrapper` (PS7 + AXI Interconnect + `memshield.bit`/`.hwh`) | **`1,301`** (`2.45%`) | **`1,035`** (`0.97%`) | **`1.5`** (`1×RAMB36E1 + 1×RAMB18E1`) | `0` | **`+0.250 ns`** | `+0.057 ns` | `~102.6 MHz`\* | `1.682 W` / `1.546 W` (`1.526 W` PS7) |

\* Estimated from `1000 / (10.000 - WNS)` on the routed netlist; `memshield_axil` `Fmax` is measured via a 12-step post-route binary search (`build_pynq_impl.tcl`).

### Bitstreams & Critical Paths

- **Generated PL-only bitstream (archived build):** `build/pynq_z2_pl/memshield_pynq_z2.bit` (`4,045,677` bytes, SHA-256 `AC09F74525F2A8B5C303F3E0A5F9FE9F1858D27946C734EFD303068B12F8F603`, gitignored; reproduce with `scripts/build_pynq_pl.tcl`).
- **Generated PS7 + AXI4-Lite overlay (archived build):** `build/pynq_z2_axi/memshield.bit` (`4,045,680` bytes, SHA-256 `E8C6E90B8D60CA58820E35AD297D919C305C7CB68CB9259A5D4FC2F2941ACD53`) + `build/pynq_z2_axi/memshield.hwh` (`148,595` bytes, SHA-256 `319255B3B961604A974B3D91FFCAA8AF4594700ABD82934E54C94F600E6552A5`), gitignored; reproduce with `scripts/build_pynq_axi_overlay.tcl`.
- **PL-only critical path:** `u_core/u_sram/mem_reg_0/CLKARDCLK → u_core/u_ctrl/wb_data_q_reg[31]/CE` (`8.571 ns`: `3.074 ns` logic — `2.454 ns` BRAM clock-to-out + `0.620 ns` across `5` LUT levels — + `5.497 ns` route).
- **AXI4-Lite critical path:** `g_bram.u_sram/mem_reg_0/CLKARDCLK → u_ctrl/wb_data_q_reg[25]/D` (`9.761 ns`: `3.912 ns` logic + `5.849 ns` route, `6` LUT levels — reduced from `10` levels after pre-registering fault-match/mask).
- **PS7 overlay critical path:** `memshield_0/.../FSM_sequential_state_q_reg[1]/C → u_scrubber/timer_q_reg[10]/CE` (`9.337 ns`: `1.880 ns` logic + `7.457 ns` route, `8` LUT levels, `0` failing endpoints out of `2,712`).
- **Note on higher `Fmax`:** enabling Block RAM's output register (`DOA_REG=1`) or pipelining the read path before `prim_secded_39_32_dec` would break past the `2.454 ns` unpipelined `RAMB36E1` clock-to-out ceiling at the cost of 1 extra read-latency cycle.
- **Note on hardware testing:** bring-up checklist and automated JSON report export are in [docs/bringup-jan7.md](bringup-jan7.md); the January 7 checklist remains pending until a physical board report is available.
