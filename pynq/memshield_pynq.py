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

# Extended CSR bank 1 (0x1080..0x10BC; gap 0x1040..0x107C stays UNMAPPED / SLVERR)
CSR_EXT_BASE = 0x1080
CSR_BISR_CTRL = CSR_EXT_BASE + 0x00
CSR_BISR_STATUS = CSR_EXT_BASE + 0x04
CSR_BISR_ENTRY = CSR_EXT_BASE + 0x08
CSR_BISR_CAPS = CSR_EXT_BASE + 0x0C
CSR_MBIST_CTRL_EXT = CSR_EXT_BASE + 0x10
CSR_MBIST_STAT_EXT = CSR_EXT_BASE + 0x14
CSR_MBIST_MARCH_CYC = CSR_EXT_BASE + 0x18
CSR_MBIST_INIT_CYC = CSR_EXT_BASE + 0x1C
CSR_SCRUB_CTRL_EXT = CSR_EXT_BASE + 0x20
CSR_SCRUB_STAT_EXT = CSR_EXT_BASE + 0x24
CSR_SCRUB_ERR_TRACK = CSR_EXT_BASE + 0x28
CSR_IRQ_MASK = CSR_EXT_BASE + 0x2C
CSR_SCRUB_DEFER_MAX = CSR_EXT_BASE + 0x34
CSR_VERSION_EXT = CSR_EXT_BASE + 0x3C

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
            "mbist_start_rej": (st >> 16) & 1,
            "mbist_bg_last_done": (st >> 17) & 7,
            "mbist_seq": (st >> 20) & 0xF,
            "mbist_aborted": (st >> 24) & 1,
            "bisr_repairable": (st >> 25) & 1,
            "bisr_unrepairable": (st >> 26) & 1,
            "bisr_en": (st >> 27) & 1,
            "bisr_remapped": (st >> 28) & 1,
            "ce_cnt": ec & 0xFFFF,
            "ue_cnt": (ec >> 16) & 0xFFFF,
            "scrub_fix_cnt": sc & 0xFFFF,
            "scrub_pass_cnt": (sc >> 16) & 0xFFFF,
            "last_syndrome": le & 0x7F,
            "last_from_scrub": (le >> 7) & 1,
            "last_err_addr": (le >> 8) & 0xFFFF,
        }

    def recover_mbist(self, timeout_s: float = 1.0, restore_ctrl: int | None = None) -> dict[str, Any]:
        """Bounded abort + cleanup polling; always disarms injector and restores CTRL."""
        aborted = False
        st = self.mmio.read(CSR_STATUS)
        if st & 1:
            self.mmio.write(CSR_CTRL, CTRL_CMD_ONLY | (1 << 6))
            aborted = True
            t0 = time.monotonic()
            while time.monotonic() - t0 < timeout_s:
                st = self.mmio.read(CSR_STATUS)
                if (st & 1) == 0:
                    break
            else:
                self.disarm_injector()
                raise RuntimeError("MBIST abort recovery timed out (mbist_busy stayed high)")
        self.disarm_injector()
        if restore_ctrl is not None:
            self.mmio.write(CSR_CTRL, restore_ctrl & 0x183)
        return {"aborted": aborted, "mbist_busy": st & 1, "mbist_done": (st >> 1) & 1}

    def run_mbist(self, bg_sel: int | None = None, timeout_s: float = 1.0) -> dict[str, Any]:
        saved_ctrl = self.mmio.read(CSR_CTRL) & 0x183
        saved_ext = self.mmio.read(CSR_MBIST_CTRL_EXT) & 0xF
        st_before = self.mmio.read(CSR_STATUS)
        if st_before & 1:
            raise RuntimeError("MBIST already busy; refusing overlapping start")
        seq_before = (st_before >> 20) & 0xF
        if bg_sel is None:
            expected_bg = saved_ext & 0x7
            ctrl = CTRL_CMD_ONLY | (1 << 5) | (1 << 4) | (1 << 2)
        else:
            if not 0 <= bg_sel <= 6:
                raise ValueError(f"bg_sel must be in [0, 6], got {bg_sel}")
            expected_bg = bg_sel
            if bg_sel <= 3:
                self.mmio.write(CSR_MBIST_CTRL_EXT, bg_sel)
                ctrl = (saved_ctrl & 0x3) | (1 << 5) | (1 << 4) | (1 << 2) | (bg_sel << 7)
            else:
                self.mmio.write(CSR_MBIST_CTRL_EXT, bg_sel)
                ctrl = CTRL_CMD_ONLY | (1 << 5) | (1 << 4) | (1 << 2)
        started = False
        try:
            self.mmio.write(CSR_CTRL, ctrl)
            started = True
            t0 = time.monotonic()
            while time.monotonic() - t0 < timeout_s:
                st = self.mmio.read(CSR_STATUS)
                if (st >> 16) & 1:
                    raise RuntimeError("Hardware rejected overlapping MBIST start (start_rej=1)")
                seq_now = (st >> 20) & 0xF
                if (st & 1) == 0 and ((st >> 1) & 1) == 1 and seq_now != seq_before:
                    bg_done = (st >> 17) & 0x7
                    if bg_done != expected_bg:
                        raise RuntimeError(
                            f"MBIST background mismatch: requested {expected_bg}, completed {bg_done}"
                        )
                    info = self.mmio.read(CSR_MBIST_FAIL_INFO)
                    mlo = self.mmio.read(CSR_MBIST_MASK_LO)
                    mhi = self.mmio.read(CSR_MBIST_MASK_HI) & 0x7F
                    ext = self.mmio.read(CSR_MBIST_STAT_EXT)
                    return {
                        "pass": int(((st >> 2) & 1) == 0),
                        "seq": seq_now,
                        "bg_done": bg_done,
                        "bg_fail_mask": (ext >> 12) & 0x7F,
                        "first_fail_bg": (ext >> 19) & 0x7,
                        "march_cyc": self.mmio.read(CSR_MBIST_MARCH_CYC),
                        "init_cyc": self.mmio.read(CSR_MBIST_INIT_CYC),
                        "fail_addr": info & 0xFFFF,
                        "fail_elem": (info >> 16) & 0x7,
                        "fail_cnt": (info >> 20) & 0xFFF,
                        "fail_mask": mlo | (mhi << 32),
                    }
            raise TimeoutError(f"March C- MBIST timed out after {timeout_s}s")
        except BaseException as exc:
            if started:
                try:
                    self.recover_mbist(timeout_s=max(timeout_s, 0.1), restore_ctrl=saved_ctrl)
                except Exception as rec_exc:
                    raise RuntimeError(
                        f"MBIST failed ({exc}) AND recovery failed ({rec_exc})"
                    ) from exc
            raise
        finally:
            if bg_sel is not None and bg_sel > 3:
                self.mmio.write(CSR_MBIST_CTRL_EXT, saved_ext)

    def run_mbist_all_bg(self, timeout_s: float = 2.0) -> dict[str, Any]:
        """Run sequential 7-background March C- sweep (plus final zero-init recovery)."""
        saved_ctrl = self.mmio.read(CSR_CTRL) & 0x183
        saved_ext = self.mmio.read(CSR_MBIST_CTRL_EXT) & 0xF
        st_before = self.mmio.read(CSR_STATUS)
        if st_before & 1:
            raise RuntimeError("MBIST already busy; refusing overlapping start")
        seq_before = (st_before >> 20) & 0xF
        started = False
        try:
            self.mmio.write(CSR_MBIST_CTRL_EXT, 0x8)  # all_bg_en=1, start bg=0
            self.mmio.write(CSR_CTRL, CTRL_CMD_ONLY | (1 << 5) | (1 << 4) | (1 << 2))
            started = True
            t0 = time.monotonic()
            while time.monotonic() - t0 < timeout_s:
                st = self.mmio.read(CSR_STATUS)
                if (st >> 16) & 1:
                    raise RuntimeError("Hardware rejected overlapping 7-BG MBIST start")
                seq_now = (st >> 20) & 0xF
                if (st & 1) == 0 and ((st >> 1) & 1) == 1 and seq_now != seq_before:
                    ext = self.mmio.read(CSR_MBIST_STAT_EXT)
                    info = self.mmio.read(CSR_MBIST_FAIL_INFO)
                    mlo = self.mmio.read(CSR_MBIST_MASK_LO)
                    mhi = self.mmio.read(CSR_MBIST_MASK_HI) & 0x7F
                    return {
                        "pass": int(((st >> 2) & 1) == 0),
                        "seq": seq_now,
                        "bg_all_done": (ext >> 6) & 1,
                        "bg_fail_mask": (ext >> 12) & 0x7F,
                        "first_fail_bg": (ext >> 19) & 0x7,
                        "march_cyc": self.mmio.read(CSR_MBIST_MARCH_CYC),
                        "init_cyc": self.mmio.read(CSR_MBIST_INIT_CYC),
                        "fail_addr": info & 0xFFFF,
                        "fail_elem": (info >> 16) & 0x7,
                        "fail_cnt": (info >> 20) & 0xFFF,
                        "fail_mask": mlo | (mhi << 32),
                    }
            raise TimeoutError(f"7-BG March C- MBIST timed out after {timeout_s}s")
        except BaseException as exc:
            if started:
                try:
                    self.recover_mbist(timeout_s=max(timeout_s, 0.1), restore_ctrl=saved_ctrl)
                except Exception as rec_exc:
                    raise RuntimeError(
                        f"7-BG MBIST failed ({exc}) AND recovery failed ({rec_exc})"
                    ) from exc
            raise
        finally:
            self.mmio.write(CSR_MBIST_CTRL_EXT, saved_ext)

    def bisr_caps(self) -> dict[str, int]:
        c = self.mmio.read(CSR_BISR_CAPS)
        return {
            "num_spares": c & 0xFF,
            "granularity": "word" if ((c >> 8) & 0xFF) == 0 else "row",
            "phy_addr_w": (c >> 16) & 0xFF,
            "nonvolatile": (c >> 24) & 1,
            "parity_protected": (c >> 25) & 1,
        }

    def bisr_status(self) -> dict[str, int]:
        s = self.mmio.read(CSR_BISR_STATUS)
        return {
            "bisr_en": s & 1,
            "spares_tested": (s >> 1) & 1,
            "spares_pass": (s >> 2) & 1,
            "repairable": (s >> 3) & 1,
            "unrepairable": (s >> 4) & 1,
            "spare_exhausted": (s >> 5) & 1,
            "tbl_parity_err": (s >> 6) & 1,
            "post_repair_verified": (s >> 7) & 1,
            "num_spares": (s >> 8) & 0xF,
            "spares_healthy": (s >> 12) & 0xF,
            "spares_used": (s >> 16) & 0xF,
            "defects_detected": (s >> 20) & 0xF,
            "defects_unrepaired": (s >> 24) & 0xF,
            "spare_bad_mask": (s >> 28) & 0xF,
        }

    def bisr_table(self) -> list[dict[str, int]]:
        n = self.bisr_caps()["num_spares"]
        rows = []
        for idx in range(n):
            self.mmio.write(CSR_BISR_CTRL, CTRL_CMD_ONLY | (idx << 8))
            e = self.mmio.read(CSR_BISR_ENTRY)
            rows.append({
                "idx": idx,
                "bad_log_addr": e & 0xFFFF,
                "spare_idx": (e >> 16) & 0x1F,
                "valid": (e >> 21) & 1,
                "spare_ok": (e >> 22) & 1,
                "parity": (e >> 23) & 1,
                "multi_hit": (e >> 24) & 1,
            })
        return rows

    def clear_bisr(self) -> None:
        self.mmio.write(CSR_BISR_CTRL, 1 << 2)  # bisr_clr, disables bisr_en/auto_alloc

    def _wait_mbist_seq(self, seq_before: int, timeout_s: float) -> dict[str, Any]:
        t0 = time.monotonic()
        while time.monotonic() - t0 < timeout_s:
            st = self.mmio.read(CSR_STATUS)
            if (st >> 16) & 1:
                raise RuntimeError("Hardware rejected overlapping BISR/MBIST start")
            seq_now = (st >> 20) & 0xF
            if (st & 1) == 0 and ((st >> 1) & 1) == 1 and seq_now != seq_before:
                return {
                    "pass": int(((st >> 2) & 1) == 0),
                    "seq": seq_now,
                    "march_cyc": self.mmio.read(CSR_MBIST_MARCH_CYC),
                    "init_cyc": self.mmio.read(CSR_MBIST_INIT_CYC),
                }
        raise TimeoutError(f"BISR MBIST operation timed out after {timeout_s}s")

    def test_spares(self, timeout_s: float = 1.0) -> dict[str, Any]:
        if self.bisr_caps()["num_spares"] == 0:
            raise RuntimeError("NUM_SPARES=0; no spare words available")
        st_before = self.mmio.read(CSR_STATUS)
        if st_before & 1:
            raise RuntimeError("MBIST already busy; refusing spare test")
        seq_before = (st_before >> 20) & 0xF
        self.mmio.write(CSR_BISR_CTRL, (1 << 6) | (1 << 1) | 1)  # spare_test_start | auto_alloc | bisr_en
        res = self._wait_mbist_seq(seq_before, timeout_s)
        res["bisr"] = self.bisr_status()
        return res

    def verify_post_repair(self, bg_sel: int = 0, timeout_s: float = 1.0) -> dict[str, Any]:
        if self.bisr_caps()["num_spares"] == 0:
            raise RuntimeError("NUM_SPARES=0; no spare words available")
        st_before = self.mmio.read(CSR_STATUS)
        if st_before & 1:
            raise RuntimeError("MBIST already busy; refusing post-repair verification")
        seq_before = (st_before >> 20) & 0xF
        self.mmio.write(CSR_MBIST_CTRL_EXT, bg_sel & 0x7)
        self.mmio.write(CSR_BISR_CTRL, (1 << 5) | 1)  # verify_start | bisr_en
        res = self._wait_mbist_seq(seq_before, timeout_s)
        res["bisr"] = self.bisr_status()
        return res

    def scrub_ext_status(self) -> dict[str, int]:
        st = self.mmio.read(CSR_SCRUB_STAT_EXT)
        tr = self.mmio.read(CSR_SCRUB_ERR_TRACK)
        return {
            "scrub_addr": st & 0xFFFF,
            "eff_interval": (st >> 16) & 0xFFFF,
            "repeat_err_addr": tr & 0xFFFF,
            "repeat_err_cnt": (tr >> 16) & 0xFF,
            "ce_thresh_hit": (tr >> 24) & 1,
            "repeat_err_flag": (tr >> 25) & 1,
            "defer_max": self.mmio.read(CSR_SCRUB_DEFER_MAX) & 0xFFFF,
            "irq_mask": self.mmio.read(CSR_IRQ_MASK) & 0xF,
        }

    def repair_flow(self, word_idx: int = 9, bit_idx: int = 35, stuck_val: int = 1,
                    pattern: int = 0xCAFE_BABE) -> dict[str, Any]:
        """7-step live BISR demo: healthy -> inject -> test spares -> detect/alloc -> verify -> host R/W."""
        self._check_word(word_idx)
        caps = self.bisr_caps()
        if caps["num_spares"] == 0:
            return {"status": "SKIPPED (NUM_SPARES=0)", "caps": caps}
        saved_ctrl = self.mmio.read(CSR_CTRL) & 0x183
        try:
            self.disarm_injector()
            self.clear_bisr()
            self.clear(demand_scrub=True, scrub_en=False)
            self.write_word(word_idx, pattern)
            assert self.read_word(word_idx) == pattern
            self.arm_stuck_at(word_idx, bit_idx, stuck_val)
            sp = self.test_spares()
            if not sp["bisr"]["spares_tested"] or sp["bisr"]["spares_healthy"] == 0:
                raise RuntimeError(f"No healthy spares available: {sp}")
            diag = self.run_mbist(bg_sel=0)
            bs_after_diag = self.bisr_status()
            if not (diag["pass"] == 0 and diag["fail_addr"] == word_idx
                    and bs_after_diag["spares_used"] >= 1 and bs_after_diag["repairable"] == 1):
                raise AssertionError(f"Unexpected BISR diagnosis: {diag}, {bs_after_diag}")
            ver = self.verify_post_repair(bg_sel=0)
            if not (ver["pass"] == 1 and ver["bisr"]["post_repair_verified"] == 1):
                raise AssertionError(f"Post-repair verification failed: {ver}")
            self.clear(demand_scrub=True, scrub_en=False)
            self.write_word(word_idx, pattern)
            got = self.read_word(word_idx)
            st_rw = self.status()
            if got != pattern or st_rw["ce_cnt"] != 0 or st_rw["ue_cnt"] != 0:
                raise AssertionError(f"Repaired host R/W failed: {got:#x}, {st_rw}")
            return {
                "status": "PASS",
                "caps": caps,
                "diag": {"pass": diag["pass"], "fail_addr": diag["fail_addr"],
                         "fail_mask": hex(diag["fail_mask"])},
                "bisr_status": ver["bisr"],
                "table": self.bisr_table(),
                "host_rw_after_repair": hex(got),
            }
        finally:
            self.recover_mbist(timeout_s=1.0, restore_ctrl=saved_ctrl)
            self.clear_bisr()
            self.write_word(word_idx, 0)

    def verify_all_39_741(self, word_idx: int = 0, pattern: int = 0xCAFE_BABE) -> dict[str, int]:
        """Inject all 39 single-bit and all 741 double-bit faults on real PYNQ-Z2 BRAM."""
        self._check_word(word_idx)
        saved_ctrl = self.mmio.read(CSR_CTRL) & 0x183
        try:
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
            return {
                "single_ok": single_ok,
                "single_ce_cnt": s1["ce_cnt"],
                "single_scrub_fix_cnt": s1["scrub_fix_cnt"],
                "double_ue_cnt": s2["ue_cnt"],
                "double_ce_cnt": s2["ce_cnt"],
            }
        finally:
            self.disarm_injector()
            self.mmio.write(CSR_CTRL, saved_ctrl)


    def run_full_validation(self, report_path: str | None = None) -> dict[str, Any]:
        """Turnkey PYNQ-Z2 silicon bring-up suite; exports JSON report for docs/."""
        import json
        from pathlib import Path

        report: dict[str, Any] = {"board": "PYNQ-Z2 (xc7z020clg400-1)", "checks": {}}
        saved_ctrl = self.mmio.read(CSR_CTRL) & 0x183
        try:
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

            # 5. March C- across all 7 data backgrounds (clean) + full 7-BG sweep
            mbist_bg = {}
            for bg in range(7):
                t_s = time.perf_counter()
                res = self.run_mbist(bg_sel=bg)
                dt_ms = (time.perf_counter() - t_s) * 1e3
                if res["pass"] != 1:
                    raise AssertionError(f"Clean MBIST failed for background {bg}: {res}")
                mbist_bg[f"bg{bg}"] = {"pass": 1, "wall_ms": round(dt_ms, 3),
                                       "march_cyc": res["march_cyc"], "init_cyc": res["init_cyc"]}
            report["checks"]["mbist_7bg_clean"] = mbist_bg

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

            # 7. BISR spare test, detection, transparent repair, post-repair verify & host R/W
            report["checks"]["bisr_repair_demo"] = self.repair_flow(word_idx=9, bit_idx=35, stuck_val=1)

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
        finally:
            self.recover_mbist(timeout_s=1.0, restore_ctrl=saved_ctrl)


class _SecdedMockMMIO:
    """SECDED(39,32) behavioral mock backed by scripts/secded_ref.py."""

    def __init__(self, depth: int = 1024, hang_mbist: bool = False):
        import sys
        from pathlib import Path
        root = Path(__file__).resolve().parent.parent
        if str(root / "scripts") not in sys.path:
            sys.path.insert(0, str(root / "scripts"))
        import secded_ref
        self._enc = secded_ref.encode
        self._dec = secded_ref.decode
        self.depth = depth
        self.hang_mbist = hang_mbist
        self.mem = [0] * depth
        self.ctrl = 0x2  # demand_scrub_en=1
        self.ce_cnt = 0
        self.ue_cnt = 0
        self.scrub_fix_cnt = 0
        self.ce_alert = 0
        self.ue_alert = 0
        self.inj_mask = 0
        self.inj_mode = 0
        self.inj_arm = 0
        self.inj_addr = 0
        self.inj_match = 0
        self.inj_bit = 0
        self.inj_sa_val = 0
        self.mbist_ext = 0
        self.mbist_busy = 0
        self.mbist_done = 0
        self.mbist_fail = 0
        self.mbist_seq = 0
        self.mbist_bg_done = 0
        self.mbist_rej = 0
        self.mbist_aborted = 0
        self.abort_seen = False
        self.bisr_en = 0
        self.bisr_auto = 0
        self.bisr_idx = 0
        self.spares_tested = 0
        self.bisr_tbl: list[dict[str, int]] = []
        self.post_repair_ver = 0
        self.num_spares = 2

    def read(self, offset: int) -> int:
        if offset == CSR_VERSION:
            return 0x4D53_0100
        if offset == CSR_VERSION_EXT:
            return 0x4D53_0200
        if offset == CSR_BISR_CAPS:
            return (1 << 25) | (11 << 16) | self.num_spares
        if offset == CSR_BISR_STATUS:
            used = len(self.bisr_tbl)
            return (
                self.bisr_en
                | (self.spares_tested << 1)
                | (self.spares_tested << 2)
                | (int(used > 0) << 3)
                | (self.post_repair_ver << 7)
                | (self.num_spares << 8)
                | ((self.num_spares if self.spares_tested else 0) << 12)
                | (used << 16)
                | (used << 20)
            )
        if offset == CSR_BISR_ENTRY:
            if self.bisr_idx < len(self.bisr_tbl):
                e = self.bisr_tbl[self.bisr_idx]
                return (1 << 22) | (1 << 21) | (e["spare"] << 16) | e["addr"]
            return 0
        if offset == CSR_MBIST_CTRL_EXT:
            return self.mbist_ext
        if offset == CSR_CONFIG:
            return (7 << 24) | (32 << 16) | self.depth
        if offset == CSR_CTRL:
            return self.ctrl
        if offset == CSR_STATUS:
            return (
                self.mbist_busy
                | (self.mbist_done << 1)
                | (self.mbist_fail << 2)
                | (self.ce_alert << 4)
                | (self.ue_alert << 5)
                | (self.inj_arm << 15)
                | (self.mbist_rej << 16)
                | ((self.mbist_bg_done & 7) << 17)
                | ((self.mbist_seq & 0xF) << 20)
                | (self.mbist_aborted << 24)
            )
        if offset == CSR_ERR_CNT:
            return (self.ue_cnt << 16) | self.ce_cnt
        if offset == CSR_SCRUB_CNT:
            return self.scrub_fix_cnt
        if offset == CSR_MBIST_MARCH_CYC:
            return 10 * self.depth
        if offset == CSR_MBIST_INIT_CYC:
            return self.depth
        if offset >= CSR_BASE:
            return 0
        idx = offset // 4
        cw = self.mem[idx]
        if self.inj_arm and self.inj_mode == INJ_RD_ONCE and (not self.inj_match or idx == self.inj_addr):
            cw ^= self.inj_mask
            self.inj_arm = 0
        data, _, err = self._dec(cw)
        if err == 1:
            self.ce_alert = 1
            self.ce_cnt += 1
            if self.ctrl & 2:
                self.mem[idx] = self._enc(data)
                self.scrub_fix_cnt += 1
        elif err == 2:
            self.ue_alert = 1
            self.ue_cnt += 1
        return data

    def write(self, offset: int, value: int) -> None:
        value &= 0xFFFFFFFF
        if offset == CSR_INJ_MASK_LO:
            self.inj_mask = (self.inj_mask & ~0xFFFFFFFF) | value
            return
        if offset == CSR_INJ_MASK_HI:
            self.inj_mask = (self.inj_mask & 0xFFFFFFFF) | ((value & 0x7F) << 32)
            return
        if offset == CSR_INJ_CTRL:
            self.inj_mode = value & 3
            self.inj_match = (value >> 2) & 1
            self.inj_arm = (value >> 3) & 1
            self.inj_addr = (value >> 8) & 0xFFFF
            self.inj_bit = (value >> 24) & 0x3F
            self.inj_sa_val = (value >> 30) & 1
            return
        if offset == CSR_MBIST_CTRL_EXT:
            self.mbist_ext = value & 0xF
            return
        if offset == CSR_BISR_CTRL:
            if value & (1 << 2):
                self.bisr_en = self.bisr_auto = self.spares_tested = self.post_repair_ver = 0
                self.bisr_tbl = []
            if value & CTRL_CMD_ONLY:
                self.bisr_idx = (value >> 8) & 0xF
                return
            self.bisr_en = value & 1
            self.bisr_auto = (value >> 1) & 1
            self.bisr_idx = (value >> 8) & 0xF
            if value & (1 << 6):
                self.mbist_seq = (self.mbist_seq + 1) & 0xF
                self.spares_tested = 1
                self.mbist_done = 1
                self.mbist_fail = 0
                self.mbist_busy = 0
            elif value & (1 << 5):
                self.mbist_seq = (self.mbist_seq + 1) & 0xF
                self.mbist_done = 1
                self.mbist_fail = 0
                self.mbist_busy = 0
                self.post_repair_ver = 1
            return
        if offset == CSR_CTRL:
            want_start = bool((value >> 2) & 1)
            if want_start and self.mbist_busy:
                self.mbist_rej = 1
                return
            if not (value & CTRL_CMD_ONLY):
                self.ctrl = value & 0x183
                self.mbist_ext = (self.mbist_ext & 0x8) | ((value >> 7) & 3)
            if (value >> 4) & 1:
                self.ce_cnt = self.ue_cnt = self.scrub_fix_cnt = 0
            if (value >> 5) & 1:
                self.ce_alert = self.ue_alert = self.mbist_rej = self.mbist_aborted = 0
            if (value >> 6) & 1 and self.mbist_busy:
                self.abort_seen = True
                self.mbist_aborted = 1
                self.mbist_busy = 0
                self.mbist_done = 0
                self.mem = [0] * self.depth
            if want_start:
                self.mbist_rej = 0
                self.mbist_aborted = 0
                self.mbist_seq = (self.mbist_seq + 1) & 0xF
                bg = 6 if (self.mbist_ext & 0x8) else (self.mbist_ext & 7)
                if self.hang_mbist:
                    self.mbist_busy = 1
                    self.mbist_done = 0
                else:
                    self.mbist_busy = 0
                    self.mbist_done = 1
                    self.mbist_fail = 0
                    self.mbist_bg_done = bg
                    self.mem = [0] * self.depth
            return
        if offset >= CSR_BASE:
            return
        idx = offset // 4
        cw = self._enc(value)
        if self.inj_arm and self.inj_mode == INJ_WR_ONCE and (not self.inj_match or idx == self.inj_addr):
            cw ^= self.inj_mask
            self.inj_arm = 0
        self.mem[idx] = cw


def _selftest() -> None:
    mock = _SecdedMockMMIO()
    ms = MemShield(mock)
    assert ms.depth == 1024 and ms.data_bits == 32 and ms.ecc_bits == 7
    # Real SECDED single-bit correction + demand scrub heal
    ms.arm_xor_inject(42, 1 << 13)
    ms.write_word(42, 0x1234_5678)
    assert ms.read_word(42) == 0x1234_5678
    assert ms.status()["ce_cnt"] == 1 and ms.status()["scrub_fix_cnt"] == 1
    assert ms.read_word(42) == 0x1234_5678 and ms.status()["ce_cnt"] == 1
    # Real SECDED double-bit detection + non-writeback
    ms.clear()
    ms.arm_xor_inject(42, 0x3)
    ms.write_word(42, 0xDEAD_BEEF)
    _ = ms.read_word(42)
    _ = ms.read_word(42)
    assert ms.status()["ue_cnt"] == 2 and ms.status()["ce_cnt"] == 0
    # Overlapping MBIST refusal
    mock.mbist_busy = 1
    try:
        ms.run_mbist(bg_sel=1)
    except RuntimeError:
        pass
    else:
        raise AssertionError("run_mbist accepted overlapping start while busy")
    mock.mbist_busy = 0
    # Normal MBIST preserves scrub config when bg_sel=None and verifies seq/bg
    mock.ctrl = 0x0103
    mock.mbist_ext = 2
    r = ms.run_mbist()
    assert r["pass"] == 1 and r["bg_done"] == 2 and mock.ctrl == 0x0103
    assert ms.run_mbist(bg_sel=6)["bg_done"] == 6
    assert ms.run_mbist_all_bg()["bg_all_done"] == 0
    assert ms.bisr_caps()["num_spares"] == 2
    assert ms.test_spares()["bisr"]["spares_healthy"] == 2
    # Timeout + exception-safe abort and injector disarm
    hang_mock = _SecdedMockMMIO(hang_mbist=True)
    ms_hang = MemShield(hang_mock)
    ms_hang.arm_xor_inject(5, 1)
    try:
        ms_hang.run_mbist(bg_sel=1, timeout_s=0.01)
    except TimeoutError:
        pass
    else:
        raise AssertionError("Expected TimeoutError on hung MBIST")
    assert hang_mock.abort_seen and hang_mock.mbist_busy == 0 and hang_mock.inj_arm == 0
    print("PASS: memshield_pynq SECDED mock selftest ok (depth=1024, ECC+overlap+timeout)")


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--selftest", action="store_true")
    args = parser.parse_args()
    if args.selftest:
        _selftest()
