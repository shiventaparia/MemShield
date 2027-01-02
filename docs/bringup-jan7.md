# MemShield PYNQ-Z2 Hardware Bring-Up Checklist (Jan 7)

This checklist walks through both hardware tests on a physical **TUL PYNQ-Z2 (`xc7z020clg400-1`)** in under 15 minutes and captures reproducible silicon evidence (`pynq_hw_report.json`) to add to `docs/`.

---

## Pre-Flight Artifacts (Vivado 2022.2)

The archived AXI overlay predates the address and write-strobe checks. Rebuild the overlay and use its matching `.bit` and `.hwh` files. The standalone PL demo is unchanged. Both MBIST and the notebook validation overwrite the entire memory. Save any data first.

Run `make overlay` on a development machine for the [simulation preflight](pynq-z2.md#overlay-regression). Keep the invalid-offset tests off the board.

```powershell
C:\Vivado\2022.2\bin\vivado.bat -mode batch -nojournal -nolog -source scripts\build_pynq_pl.tcl
C:\Vivado\2022.2\bin\vivado.bat -mode batch -nojournal -nolog -source scripts\build_pynq_axi_overlay.tcl
```

Expected files:
- Standalone PL demo: `build/pynq_z2_pl/memshield_pynq_z2.bit`
- PS7 + AXI4-Lite overlay: `build/pynq_z2_axi/memshield.bit` and `build/pynq_z2_axi/memshield.hwh`

---

## Part 1 — Standalone PL-Only Demo (~5 min)

1. Connect PYNQ-Z2 via micro-USB (`PROG`/`UART` jumper set for JTAG/USB power).
2. Flash `build/pynq_z2_pl/memshield_pynq_z2.bit` via **Vivado Hardware Manager** (`Open Target → Auto Connect → Program Device`) or `pynq.Bitstream('memshield_pynq_z2.bit').download()`.
3. Verify each step:

| Step | Action | Expected LEDs | Pass? |
| --- | --- | --- | :---: |
| 1 | Power/program (auto-boot runs 1,024-word March C−) | `LD0` blinks ~1.5 Hz, `LD2=ON`, `LD3=ON`, `LD4=Green`, `LD5=Green` | ☐ |
| 2 | `SW=00`, press `BTN1` (clean R/W) | `LD1=ON`, `LD4=Green` | ☐ |
| 3 | `SW=01`, press `BTN1` (1-bit SEU, data bit 11) | `LD1=ON`, `LD4=Yellow` (corrected + demand-healed) | ☐ |
| 4 | `SW=10`, press `BTN1` (2-bit MBU, bits 0 & 1) | `LD1=ON`, `LD4=Red` (UE detected twice; no write-back) | ☐ |
| 5 | `SW=11`, press `BTN2` (1,024-word March C−) | `LD5` flashes Blue → **Red**, `LD2=ON`, `LD3=OFF` (ECC bit 35 SAF1 caught) | ☐ |
| 6 | `SW=00`, press `BTN3` then `BTN2` | `LD4=Green`, `LD5` flashes Blue → **Green**, `LD3=ON` | ☐ |

*(Note: `BTN0` triggers reset + clean auto-boot March C− anytime.)*

---

## Part 2 — PS7 + AXI4-Lite Jupyter Validation (~5 min)

1. Boot PYNQ-Z2 Linux image, open Jupyter (`http://pynq:9090` or board IP).
2. Upload these 4 files into the same Jupyter folder:
   - `build/pynq_z2_axi/memshield.bit`
   - `build/pynq_z2_axi/memshield.hwh`
   - `pynq/memshield_pynq.py`
   - `pynq/MemShield_Demo.ipynb`
3. Run all cells in `MemShield_Demo.ipynb`. Confirm:
   - `bram_rw_clean` reports `"PASS"` and `bram_words_verified` equals `1024`
   - `ecc_39_741`: `single_ok == 39`, `single_ce_cnt == 39`, `single_scrub_fix_cnt == 39`, `double_ue_cnt == 741`, `double_ce_cnt == 0`
   - `ue_non_writeback`: `"PASS"` (no Linux Data Abort / kernel bus fault!)
   - `background_scrub_ecc_bit36` reports `"PASS"` with one repair at word 12 and zero UEs in `scrub_status`
   - `mbist_4bg_clean`: `bg0..bg3` all `pass == 1`
   - `mbist_stuck_at`: `data_sa0_w0_b19`, `ecc_sa1_w512_b35`, `ecc_sa1_w1023_b38` all caught with exact address and bitmask
   - `perf_mmio`: recorded `write_1000_ms` and `read_1000_ms`
4. Download `pynq_hw_report.json` and save it to `docs/pynq_hw_report.json`, then commit the measured silicon data!

---

## Troubleshooting

| Symptom | Cause / Fix |
| --- | --- |
| `LD0` never blinks | Bitstream didn't program or `clk125` missing; check JTAG boot jumper and re-program. |
| `LD4` stays Red after `BTN3` | `SW` is still `11` (re-arms stuck-at) — move `SW` to `00` before pressing `BTN3`. |
| `Unexpected MemShield VERSION` | `.hwh` missing or mismatched with `.bit`, or wrong base address (must be `0x43C0_0000`). |
| `Overlay` raises key/cache error | Keep `memshield.bit` and `memshield.hwh` with the **exact same basename** in the same folder. |
| `MMIO` hangs | Verify PS7 `FCLK_CLK0` is `100 MHz` (check `ps7` clock in `memshield.hwh`). |
