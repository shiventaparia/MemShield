# Copyright 2026 Shiven Taparia
# SPDX-License-Identifier: Apache-2.0
"""Run the PYNQ notebook's MMIO client against the actual 1,024-word RTL."""
import json
from pathlib import Path
import subprocess

from memshield_pynq import (MemShield, CSR_CTRL, CSR_INJ_COUNT,
                            CSR_SCRUB_INTERVAL, CSR_STATUS)

OKAY, SLVERR = 0, 2


class OverlayMMIO:
    def __init__(self, sim):
        self.sim = sim
        self.count = 0

    def transfer(self, offset, value=None, mask=15, order=0, *, response=OKAY, requests=1):
        command = f"{int(value is not None)} {offset:x} {value or 0:x} {mask:x} {order}"
        print(command, file=self.sim.stdin, flush=True)
        reply = self.sim.stdout.readline()
        try:
            resp, data, accepted, busy = (int(field, 16) for field in reply.split())
        except ValueError as exc:
            raise RuntimeError(f"vvp failed on {command!r}: {reply!r}") from exc
        if (resp, accepted) != (response, requests) or (response == SLVERR and data):
            raise AssertionError(f"{command}: expected RESP={response}, requests={requests}, "
                                 f"got {reply.strip()}")
        if not requests and busy:
            raise AssertionError(f"Unexpected MBIST start on {command}")
        self.count += 1
        return data

    def read(self, offset):
        return self.transfer(offset)

    def write(self, offset, value):
        self.transfer(offset, value)


def check_decode(bus):
    # Check every byte offset on the block-design port, including misalignment.
    # Use the destructive March command as the payload on all invalid writes.
    rejected = 0
    for addr in range(65536):
        if addr % 4 == 0 and (addr <= 0x103C or 0x1080 <= addr <= 0x10BC):
            bus.read(addr)
        else:
            bus.transfer(addr, response=SLVERR, requests=0)
            bus.transfer(addr, 0x36, response=SLVERR, requests=0)
            rejected += 1
    bus.transfer(0x1040, 0x36, 0, response=SLVERR, requests=0)

    # Simultaneous, AW first and W first.
    # RAM: WSTRB=0 no-op (OKAY, 0 reqs); 1..15 issue 1 req (ECC-safe RMW, OKAY).
    # CSR: WSTRB=0 no-op (OKAY, 0 reqs); 1..14 rejected (SLVERR, 0 reqs); 15 writes.
    cases = 0
    for order in range(3):
        bus.write(0, 0x11223344)
        for mask in range(16):
            exp = sum((((0x55667788 if (mask >> b) & 1 else 0x11223344) >> (8 * b)) & 0xFF) << (8 * b)
                      for b in range(4))
            bus.transfer(0, 0x55667788, mask, order,
                         response=OKAY, requests=int(mask != 0))
            assert bus.read(0) == exp
            bus.write(0, 0x11223344)
            cases += 1
        bus.write(CSR_SCRUB_INTERVAL, 0x1234)
        for mask in range(16):
            bus.transfer(CSR_SCRUB_INTERVAL, 0x5678, mask, order,
                         response=OKAY if mask in (0, 15) else SLVERR,
                         requests=int(mask == 15))
            assert bus.read(CSR_SCRUB_INTERVAL) == (0x5678 if mask == 15 else 0x1234)
            cases += 1
        for mask in range(15):
            bus.transfer(CSR_CTRL, 0x36, mask, order,
                         response=SLVERR if mask else OKAY, requests=0)

    # Neither a discarded zero-strobe write nor an aliased read may consume a one-shot.
    ms = MemShield(bus)
    for read_path in (False, True):
        ms.clear()
        ms.arm_xor_inject(0, 1, read_path=read_path)
        bus.transfer(0, 0x36, 0, requests=0)
        bus.transfer(CSR_SCRUB_INTERVAL, 0x36, 1, response=SLVERR, requests=0)
        bus.transfer(0x2000, response=SLVERR, requests=0)
        assert bus.read(CSR_INJ_COUNT) == 0 and bus.read(CSR_STATUS) & 0x8000
        if not read_path:
            ms.write_word(0, 0x5678)
        assert ms.read_word(0) == 0x5678
        assert bus.read(CSR_INJ_COUNT) == 1 and ms.status()["ce_cnt"] == 1
    # The driver's word API must reject bad indices before any MMIO, even
    # for multi-register injection helpers that would otherwise leave state.
    count = bus.count
    for index in (-1, ms.depth, 65536):
        for fn, args in ((ms.read_word, ()), (ms.write_word, (0x36,)),
                         (ms.arm_xor_inject, (1,)), (ms.arm_stuck_at, (0, 1)),
                         (ms.verify_all_39_741, ())):
            try:
                fn(index, *args)
            except ValueError:
                assert bus.count == count
            else:
                raise AssertionError(f"{fn.__name__} accepted index {index}")
    # Verify CTRL[31] command-only writes via clear() and run_mbist() preserve scrub config.
    bus.write(CSR_CTRL, 0x0103)  # bg_sel=2, demand_scrub=1, scrub_en=1
    ms.clear()
    assert bus.read(CSR_CTRL) == 0x0103
    assert ms.run_mbist()["pass"] == 1
    assert bus.read(CSR_CTRL) == 0x0103
    assert ms.run_mbist(bg_sel=1)["pass"] == 1
    assert bus.read(CSR_CTRL) == 0x0083
    bus.write(CSR_CTRL, 0x0002)

    # Verify overlapping MBIST start while busy returns SLVERR and sets start_rej.
    bus.write(CSR_CTRL, 0x00B6)  # clr + bg=1 + start
    bus.transfer(CSR_CTRL, 0x0136, 0xF, 0, response=SLVERR, requests=1)
    assert (bus.read(CSR_STATUS) >> 16) & 1 == 1
    assert ms.recover_mbist()["aborted"] is True
    assert bus.read(CSR_CTRL) & 0x3 == 0x2  # scrub_en=0, demand_scrub_en=1 restored/kept

    return {"offsets": 65536, "rejected_offsets": rejected, "strobe_cases": cases,
            "blocked_ctrl_writes": 45, "one_shots": 2, "driver_bounds": 15,
            "ctrl_preserve": 3, "overlap_reject": 1}


def main():
    if not __debug__:
        raise RuntimeError("Enable Python assertions for the validation suite")
    with subprocess.Popen(["vvp", "build/overlay.vvp"], stdin=subprocess.PIPE,
                          stdout=subprocess.PIPE, text=True) as sim:
        bus = OverlayMMIO(sim)
        decode = check_decode(bus)
        print("PASS overlay decode", decode, flush=True)
        report = MemShield(bus).run_full_validation()
        sim.stdin.close()
        if sim.wait(timeout=5):
            raise RuntimeError("vvp exited abnormally")

    # Never emit a hardware report or use simulator wall time as board latency.
    checks = report["checks"]
    for background in checks["mbist_7bg_clean"].values():
        del background["wall_ms"]
    summary = {"source": "Icarus RTL simulation of memshield_axil_bd",
               "transactions": bus.count, "decode": decode,
               "identity": report["identity"], "checks": checks}
    Path("build/overlay_sim.json").write_text(json.dumps(summary, indent=2) + "\n")
    print("PASS overlay driver", summary["transactions"], "transactions", checks)


if __name__ == "__main__":
    main()
