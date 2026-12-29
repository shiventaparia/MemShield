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

    def write_word(self, word_idx: int, value: int) -> None:
        if not 0 <= word_idx < self.depth:
            raise ValueError(f"word_idx {word_idx} out of range [0, {self.depth})")
        self.mmio.write(word_idx * 4, value & 0xFFFFFFFF)

    def read_word(self, word_idx: int) -> int:
        if not 0 <= word_idx < self.depth:
            raise ValueError(f"word_idx {word_idx} out of range [0, {self.depth})")
        return int(self.mmio.read(word_idx * 4)) & 0xFFFFFFFF

    def clear(self, demand_scrub: bool = True, scrub_en: bool = False) -> None:
        ctrl = (1 << 5) | (1 << 4) | (int(demand_scrub) << 1) | int(scrub_en)
        self.mmio.write(CSR_CTRL, ctrl)

    def disarm_injector(self) -> None:
        self.mmio.write(CSR_INJ_CTRL, 0)

    def arm_xor_inject(self, word_idx: int, mask_39b: int, read_path: bool = False, match_addr: bool = True) -> None:
        self.mmio.write(CSR_INJ_MASK_LO, mask_39b & 0xFFFFFFFF)
        self.mmio.write(CSR_INJ_MASK_HI, (mask_39b >> 32) & 0x7F)
        mode = INJ_RD_ONCE if read_path else INJ_WR_ONCE
        ctrl = mode | (int(match_addr) << 2) | (1 << 3) | ((word_idx & 0xFFFF) << 8)
        self.mmio.write(CSR_INJ_CTRL, ctrl)

    def arm_stuck_at(self, word_idx: int, bit_idx: int, stuck_val: int) -> None:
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

    def run_mbist(self, bg_sel: int = 0, timeout_s: float = 1.0) -> dict[str, int]:
        ctrl = (1 << 5) | (1 << 4) | (1 << 2) | (1 << 1) | ((bg_sel & 3) << 7)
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
