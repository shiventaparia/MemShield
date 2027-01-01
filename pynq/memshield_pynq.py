#!/usr/bin/env python3
"""PYNQ-Z2 Python driver for the MemShield AXI4-Lite Overlay (4 KiB ECC BRAM).

Usage on PYNQ-Z2:
    from pynq import Overlay
    from memshield_pynq import MemShield

    ol = Overlay("memshield.bit")
    ms = MemShield(ol.memshield_0.mmio)  # or MMIO(0x43C00000, 0x10000)
    print(ms.status())
    print(ms.run_mbist())
    print(ms.verify_all_39_741())

Local dry-run (no board needed):
    python3 pynq/memshield_pynq.py --selftest
"""
from __future__ import annotations

import argparse
import itertools
import time
from typing import Any

# CSR byte offsets (relative to base + 0x1000)
CSR_BASE = 0x1000
CSR_CTRL = CSR_BASE + 0x00
CSR_STATUS = CSR_BASE + 0x04
CSR_SCRUB_INTERVAL = CSR_BASE + 0x08
CSR_ERR_CNT = CSR_BASE + 0x0C
CSR_SCRUB_CNT = CSR_BASE + 0x10
CSR_LAST_ERR = CSR_BASE + 0x14
CSR_MBIST_FAIL_INFO = CSR_BASE + 0x18
CSR_MBIST_MASK_LO = CSR_BASE + 0x1C
CSR_MBIST_MASK_HI = CSR_BASE + 0x20
CSR_INJ_MASK_LO = CSR_BASE + 0x24
CSR_INJ_MASK_HI = CSR_BASE + 0x28
CSR_INJ_CTRL = CSR_BASE + 0x2C
CSR_INJ_COUNT = CSR_BASE + 0x30
CSR_VERSION = CSR_BASE + 0x34
CSR_CONFIG = CSR_BASE + 0x38
CSR_RAW_ECC_LAST = CSR_BASE + 0x3C

INJ_OFF = 0
INJ_WR_ONCE = 1
INJ_RD_ONCE = 2
INJ_STUCK_AT = 3

CTRL_CMD_ONLY = 1 << 31


class MemShield:
    """High-level driver for MemShield AXI4-Lite IP (works with PYNQ MMIO)."""

    def __init__(self, mmio: Any):
        self.mmio = mmio
        ver = self.mmio.read(CSR_VERSION)
        if ver != 0x4D53_0100:
            raise RuntimeError(f"Unexpected MemShield VERSION: {ver:#010x}")
        cfg = self.mmio.read(CSR_CONFIG)
        self.depth = cfg & 0xFFFF
        self.data_bits = (cfg >> 16) & 0xFF
        self.ecc_bits = (cfg >> 24) & 0xFF

    def _check_word(self, word_idx: int) -> None:
        if not 0 <= word_idx < self.depth:
            raise ValueError(f"word_idx {word_idx} out of range [0, {self.depth})")

    def write_word(self, word_idx: int, value: int, wstrb: int = 0xF) -> None:
        self._check_word(word_idx)
        if not 0 <= wstrb <= 0xF:
            raise ValueError(f"wstrb must be in [0, 15], got {wstrb}")
        if wstrb == 0:
            return
        if wstrb == 0xF:
            self.mmio.write(word_idx * 4, value & 0xFFFFFFFF)
        elif hasattr(self.mmio, "write_strobe"):
            self.mmio.write_strobe(word_idx * 4, value & 0xFFFFFFFF, wstrb)
        else:
            raise NotImplementedError(
                "Partial wstrb requires a strobe-capable MMIO adapter (PYNQ MMIO.write is 32-bit only)."
            )

    def read_word(self, word_idx: int) -> int:
        self._check_word(word_idx)
        return int(self.mmio.read(word_idx * 4)) & 0xFFFFFFFF

    def clear(self, demand_scrub: bool | None = None, scrub_en: bool | None = None) -> None:
        if demand_scrub is None and scrub_en is None:
            ctrl = CTRL_CMD_ONLY | (1 << 5) | (1 << 4)
        else:
            cur = self.mmio.read(CSR_CTRL)
            ds = ((cur >> 1) & 1) if demand_scrub is None else int(demand_scrub)
            se = (cur & 1) if scrub_en is None else int(scrub_en)
            bg = cur & (3 << 7)
            ctrl = bg | (1 << 5) | (1 << 4) | (ds << 1) | se
        self.mmio.write(CSR_CTRL, ctrl)

    def disarm_injector(self) -> None:
        self.mmio.write(CSR_INJ_CTRL, 0)

    def arm_xor_inject(self, word_idx: int, mask_39b: int, read_path: bool = False, match_addr: bool = True) -> None:
        self._check_word(word_idx)
        self.mmio.write(CSR_INJ_MASK_LO, mask_39b & 0xFFFFFFFF)
        self.mmio.write(CSR_INJ_MASK_HI, (mask_39b >> 32) & 0x7F)
        mode = INJ_RD_ONCE if read_path else INJ_WR_ONCE
        ctrl = mode | (int(match_addr) << 2) | (1 << 3) | ((word_idx & 0xFFFF) << 8)
        self.mmio.write(CSR_INJ_CTRL, ctrl)

    def arm_stuck_at(self, word_idx: int, bit_idx: int, stuck_val: int) -> None:
        self._check_word(word_idx)
        if not 0 <= bit_idx < 39:
            raise ValueError("bit_idx must be in [0, 38]")
        ctrl = INJ_STUCK_AT | (1 << 3) | ((word_idx & 0xFFFF) << 8) | ((bit_idx & 0x3F) << 24) | ((stuck_val & 1) << 30)
        self.mmio.write(CSR_INJ_CTRL, ctrl)

    def status(self) -> dict[str, int]:
        st = self.mmio.read(CSR_STATUS)
        ec = self.mmio.read(CSR_ERR_CNT)
        sc = self.mmio.read(CSR_SCRUB_CNT)
        le = self.mmio.read(CSR_LAST_ERR)
        return {
            "depth": self.depth,
            "mbist_busy": st & 1,
            "mbist_done": (st >> 1) & 1,
            "mbist_fail": (st >> 2) & 1,
            "scrub_busy": (st >> 3) & 1,
            "ce_alert": (st >> 4) & 1,
            "ue_alert": (st >> 5) & 1,
            "last_err_type": (st >> 6) & 3,
            "ce_cnt": ec & 0xFFFF,
            "ue_cnt": (ec >> 16) & 0xFFFF,
            "scrub_fix_cnt": sc & 0xFFFF,
            "scrub_pass_cnt": (sc >> 16) & 0xFFFF,
            "last_syndrome": le & 0x7F,
            "last_from_scrub": (le >> 7) & 1,
            "last_err_addr": (le >> 8) & 0xFFFF,
        }

    def run_mbist(self, bg_sel: int | None = None, timeout_s: float = 1.0) -> dict[str, int]:
        if bg_sel is None:
            ctrl = CTRL_CMD_ONLY | (1 << 5) | (1 << 4) | (1 << 2)
        else:
            cur = self.mmio.read(CSR_CTRL) & 0x3
            ctrl = cur | (1 << 5) | (1 << 4) | (1 << 2) | ((bg_sel & 3) << 7)
        self.mmio.write(CSR_CTRL, ctrl)
        t0 = time.monotonic()
        while time.monotonic() - t0 < timeout_s:
            st = self.mmio.read(CSR_STATUS)
            if (st & 1) == 0 and ((st >> 1) & 1) == 1:
                info = self.mmio.read(CSR_MBIST_FAIL_INFO)
                mlo = self.mmio.read(CSR_MBIST_MASK_LO)
                mhi = self.mmio.read(CSR_MBIST_MASK_HI) & 0x7F
                return {
                    "pass": int(((st >> 2) & 1) == 0),
                    "fail_addr": info & 0xFFFF,
                    "fail_elem": (info >> 16) & 0x7,
                    "fail_cnt": (info >> 20) & 0xFFF,
                    "fail_mask": mlo | (mhi << 32),
                }
        raise TimeoutError("March C- MBIST timed out")

    def verify_all_39_741(self, word_idx: int = 0, pattern: int = 0xCAFE_BABE) -> dict[str, int]:
        """Inject all 39 single-bit and all 741 double-bit faults on real PYNQ-Z2 BRAM."""
        self._check_word(word_idx)
        self.clear(demand_scrub=True, scrub_en=False)
        single_ok = 0
        for b in range(39):
            self.arm_xor_inject(word_idx, 1 << b)
            self.write_word(word_idx, pattern ^ b)
            got = self.read_word(word_idx)
            got_healed = self.read_word(word_idx)
            if got == (pattern ^ b) and got_healed == (pattern ^ b):
                single_ok += 1
        s1 = self.status()

        self.clear(demand_scrub=True, scrub_en=False)
        for i, j in itertools.combinations(range(39), 2):
            self.arm_xor_inject(word_idx, (1 << i) | (1 << j))
            self.write_word(word_idx, pattern)
            _ = self.read_word(word_idx)
        s2 = self.status()
        self.disarm_injector()
        return {
            "single_ok": single_ok,
            "single_ce_cnt": s1["ce_cnt"],
            "single_scrub_fix_cnt": s1["scrub_fix_cnt"],
            "double_ue_cnt": s2["ue_cnt"],
            "double_ce_cnt": s2["ce_cnt"],
        }


    def run_full_validation(self, report_path: str | None = None) -> dict[str, Any]:
        """Turnkey PYNQ-Z2 silicon bring-up suite; exports JSON report for docs/."""
        import json
        from pathlib import Path

        report: dict[str, Any] = {"board": "PYNQ-Z2 (xc7z020clg400-1)", "checks": {}}
        report["identity"] = {
            "version": hex(self.mmio.read(CSR_VERSION)),
            "depth": self.depth,
            "data_bits": self.data_bits,
            "ecc_bits": self.ecc_bits,
        }

        # 1. Fill before reading back so address aliasing cannot pass a spot check.
        if (self.depth, self.data_bits, self.ecc_bits) != (1024, 32, 7):
            raise ValueError(f"Unexpected PYNQ geometry: {report['identity']}")
        self.disarm_injector()
        self.clear(demand_scrub=True, scrub_en=False)
        patterns = [(0xA5A5_5A5A ^ (addr * 0x0101_0001)) & 0xFFFFFFFF
                    for addr in range(self.depth)]
        for addr, pat in enumerate(patterns):
            self.write_word(addr, pat)
        for addr, pat in enumerate(patterns):
            got = self.read_word(addr)
            if got != pat:
                raise AssertionError(f"BRAM R/W mismatch @{addr}: {got:#x} != {pat:#x}")
        st0 = self.status()
        if st0["ce_cnt"] or st0["ue_cnt"]:
            raise AssertionError(f"Unexpected ECC event after full-array write: {st0}")
        report["checks"]["bram_words_verified"] = self.depth
        report["checks"]["bram_rw_clean"] = "PASS"

        # 2. Exhaustive 39 single-bit + 741 double-bit ECC matrix on live BRAM
        ecc = self.verify_all_39_741(word_idx=9, pattern=0xCAFE_BABE)
        if not (ecc["single_ok"] == ecc["single_ce_cnt"] == ecc["single_scrub_fix_cnt"] == 39
                and ecc["double_ue_cnt"] == 741 and ecc["double_ce_cnt"] == 0):
            raise AssertionError(f"Unexpected ECC injection totals: {ecc}")
        report["checks"]["ecc_39_741"] = ecc

        # 3. Verify UE non-writeback (re-reading UE word increments ue_cnt again)
        self.clear(demand_scrub=True, scrub_en=False)
        self.arm_xor_inject(9, 0x3)
        self.write_word(9, 0x1234_5678)
        _ = self.read_word(9)
        _ = self.read_word(9)
        st_ue = self.status()
        if not (st_ue["ue_cnt"] == 2 and st_ue["ce_cnt"] == 0 and st_ue["ue_alert"] == 1):
            raise AssertionError(f"Unexpected UE reread status: {st_ue}")
        report["checks"]["ue_non_writeback"] = "PASS"

        # 4. Silent ECC parity-bit flip repaired strictly by autonomous background scrub
        self.disarm_injector()
        # Clearing the counters does not repair word 9. A later scan would
        # rediscover its UE and could overwrite LAST_ERR before the PS polls.
        self.write_word(9, 0x1234_5678)
        self.clear(demand_scrub=False, scrub_en=False)
        self.arm_xor_inject(12, 1 << 36)
        self.write_word(12, 0x55AA_1234)
        self.mmio.write(CSR_CTRL, CTRL_CMD_ONLY | (1 << 3))  # one complete scan, no periodic restart
        t0 = time.monotonic()
        while time.monotonic() - t0 < 1.0:
            if self.status()["scrub_pass_cnt"] >= 1:
                break
        else:
            raise TimeoutError("Background scrub timed out")
        # A read of an unrepaired word would add another CE even if the data
        # looked correct. Check counters after readback with demand scrub off.
        got = self.read_word(12)
        st_sc = self.status()
        if not (got == 0x55AA_1234 and st_sc["scrub_pass_cnt"] == 1
                and st_sc["scrub_fix_cnt"] == st_sc["ce_cnt"] == 1
                and st_sc["ue_cnt"] == 0 and st_sc["last_from_scrub"] == 1
                and st_sc["last_err_addr"] == 12):
            raise AssertionError(f"Unexpected scrub result: {got:#x}, {st_sc}")
        report["checks"]["scrub_status"] = st_sc
        self.mmio.write(CSR_CTRL, 0x02)  # re-enable demand scrub
        report["checks"]["background_scrub_ecc_bit36"] = "PASS"

        # 5. March C- across all 4 data backgrounds (clean)
        mbist_bg = {}
        for bg in range(4):
            t_s = time.perf_counter()
            res = self.run_mbist(bg_sel=bg)
            dt_ms = (time.perf_counter() - t_s) * 1e3
            if res["pass"] != 1:
                raise AssertionError(f"Clean MBIST failed for background {bg}: {res}")
            mbist_bg[f"bg{bg}"] = {"pass": 1, "wall_ms": round(dt_ms, 3)}
        report["checks"]["mbist_4bg_clean"] = mbist_bg

        # 6. Stuck-at detection matrix (data SA0/SA1 + ECC check-bit SA1 at low/mid/top)
        sa_cases = [
            ("data_sa0_w0_b19", 0, 19, 0),
            ("ecc_sa1_w512_b35", 512, 35, 1),
            ("ecc_sa1_w1023_b38", self.depth - 1, 38, 1),
        ]
        sa_res = {}
        for label, w, b, v in sa_cases:
            self.arm_stuck_at(w, b, v)
            r = self.run_mbist(bg_sel=0)
            if not (r["pass"] == 0 and r["fail_addr"] == w and r["fail_mask"] == (1 << b)):
                raise AssertionError(f"Unexpected MBIST signature for {label}: {r}")
            sa_res[label] = {"fail_addr": r["fail_addr"], "fail_elem": r["fail_elem"], "fail_mask": hex(r["fail_mask"])}
        self.disarm_injector()
        report["checks"]["mbist_stuck_at"] = sa_res

        # 7. Host AXI4-Lite round-trip latency estimate (1,000 reads + 1,000 writes)
        t0 = time.perf_counter()
        for i in range(1000):
            self.write_word(i & (self.depth - 1), i)
        t_wr = (time.perf_counter() - t0) * 1e3
        t0 = time.perf_counter()
        for i in range(1000):
            _ = self.read_word(i & (self.depth - 1))
        t_rd = (time.perf_counter() - t0) * 1e3
        report["perf_mmio"] = {
            "write_1000_ms": round(t_wr, 3),
            "read_1000_ms": round(t_rd, 3),
        }

        if report_path:
            p = Path(report_path)
            p.parent.mkdir(parents=True, exist_ok=True)
            p.write_text(json.dumps(report, indent=2), encoding="utf-8")
        return report


class _MockMMIO:
    def __init__(self):
        self.regs = {CSR_VERSION: 0x4D53_0100, CSR_CONFIG: (7 << 24) | (32 << 16) | 1024}
        self.mem = [0] * 1024

    def read(self, offset: int) -> int:
        if offset >= CSR_BASE:
            return self.regs.get(offset, 0)
        return self.mem[offset // 4]

    def write(self, offset: int, value: int) -> None:
        if offset >= CSR_BASE:
            if offset == CSR_CTRL and (value & CTRL_CMD_ONLY):
                if (value >> 2) & 1:
                    self.regs[CSR_STATUS] = 0x2
            else:
                self.regs[offset] = value & 0xFFFFFFFF
                if offset == CSR_CTRL and ((value >> 2) & 1):
                    self.regs[CSR_STATUS] = 0x2
        else:
            self.mem[offset // 4] = value & 0xFFFFFFFF


def _selftest() -> None:
    ms = MemShield(_MockMMIO())
    assert ms.depth == 1024 and ms.data_bits == 32 and ms.ecc_bits == 7
    ms.write_word(42, 0x1234_5678)
    assert ms.read_word(42) == 0x1234_5678
    assert ms.run_mbist()["pass"] == 1
    print("PASS: memshield_pynq driver selftest ok (depth=1024, 32b data + 7b ECC)")


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--selftest", action="store_true")
    args = parser.parse_args()
    if args.selftest:
        _selftest()
