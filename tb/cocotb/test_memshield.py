# Copyright 2026 Shiven Taparia
# Licensed under the Apache License, Version 2.0 (SPDX-License-Identifier: Apache-2.0)
"""Cocotb verification suite for MemShield (ECC + scrubbing + MBIST + fault injection)."""
from __future__ import annotations

import itertools
import random

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import ClockCycles, RisingEdge

CSR_CTRL = 0x0
CSR_STATUS = 0x1
CSR_SCRUB_INTERVAL = 0x2
CSR_ERR_CNT = 0x3
CSR_SCRUB_CNT = 0x4
CSR_LAST_ERR = 0x5
CSR_MBIST_FAIL_INFO = 0x6
CSR_MBIST_MASK_LO = 0x7
CSR_MBIST_MASK_HI = 0x8
CSR_INJ_MASK_LO = 0x9
CSR_INJ_MASK_HI = 0xA
CSR_INJ_CTRL = 0xB
CSR_INJ_COUNT = 0xC
CSR_VERSION = 0xD
CSR_CONFIG = 0xE

DEPTH = 16


async def reset_dut(dut):
    dut.rst_n.value = 0
    dut.req_valid.value = 0
    dut.req_we.value = 0
    dut.req_is_csr.value = 0
    dut.req_csr_bank.value = 0
    dut.req_addr.value = 0
    dut.req_wdata.value = 0
    dut.req_wstrb.value = 0xF
    await ClockCycles(dut.clk, 4)
    dut.rst_n.value = 1
    await RisingEdge(dut.clk)


async def bus_txn(dut, is_csr: int, we: int, addr: int, wdata: int) -> tuple[int, int]:
    dut.req_valid.value = 1
    dut.req_is_csr.value = is_csr
    dut.req_we.value = we
    dut.req_addr.value = addr
    dut.req_wdata.value = wdata
    for _ in range(200):
        await RisingEdge(dut.clk)
        if int(dut.req_ready.value) == 1:
            break
    else:
        raise AssertionError("Timeout waiting for req_ready")
    dut.req_valid.value = 0
    for _ in range(30):
        if int(dut.rsp_valid.value) == 1:
            return int(dut.rsp_rdata.value), int(dut.rsp_err.value)
        await RisingEdge(dut.clk)
    raise AssertionError("Timeout waiting for rsp_valid")


async def csr_wr(dut, addr: int, data: int):
    await bus_txn(dut, 1, 1, addr, data)


async def csr_rd(dut, addr: int) -> int:
    val, err = await bus_txn(dut, 1, 0, addr, 0)
    assert err == 0
    return val


async def mem_wr(dut, addr: int, data: int):
    _, err = await bus_txn(dut, 0, 1, addr, data)
    assert err == 0


async def mem_rd(dut, addr: int) -> tuple[int, int]:
    return await bus_txn(dut, 0, 0, addr, 0)


async def arm_injector(dut, mode: int, match_addr: int, addr: int, mask: int, bit_idx: int = 0, sa_val: int = 0):
    await csr_wr(dut, CSR_INJ_MASK_LO, mask & 0xFFFFFFFF)
    await csr_wr(dut, CSR_INJ_MASK_HI, (mask >> 32) & 0x7F)
    ctrl = (
        (mode & 0x3)
        | ((match_addr & 1) << 2)
        | (1 << 3)
        | ((addr & 0xFFFF) << 8)
        | ((bit_idx & 0x3F) << 24)
        | ((sa_val & 1) << 30)
    )
    await csr_wr(dut, CSR_INJ_CTRL, ctrl)


@cocotb.test()
async def test_identity_and_scoreboard(dut):
    cocotb.start_soon(Clock(dut.clk, 10, units="ns").start())
    await reset_dut(dut)

    assert await csr_rd(dut, CSR_VERSION) == 0x4D530100
    assert await csr_rd(dut, CSR_CONFIG) == (7 << 24) | (32 << 16) | DEPTH

    rng = random.Random(2026)
    model = [0] * DEPTH
    # Random read/write scoreboard including under active scrubbing (interval=1)
    await csr_wr(dut, CSR_SCRUB_INTERVAL, 1)
    await csr_wr(dut, CSR_CTRL, 0x3)  # scrub_en=1, demand_scrub_en=1

    for _ in range(250):
        addr = rng.randrange(DEPTH)
        if rng.random() < 0.55:
            val = rng.getrandbits(32)
            await mem_wr(dut, addr, val)
            model[addr] = val
        else:
            got, err = await mem_rd(dut, addr)
            assert err == 0, f"Unexpected ECC error {err} at addr {addr}"
            assert got == model[addr], f"Mismatch addr={addr}: {got:#x} != {model[addr]:#x}"

    assert int(dut.irq_ce.value) == 0
    assert int(dut.irq_ue.value) == 0


@cocotb.test()
async def test_exhaustive_single_bit_and_demand_scrub(dut):
    cocotb.start_soon(Clock(dut.clk, 10, units="ns").start())
    await reset_dut(dut)
    await csr_wr(dut, CSR_CTRL, 0x32)  # clr alerts+counters, demand_scrub_en=1

    rng = random.Random(42)
    for bit in range(39):
        addr = bit % DEPTH
        data = rng.getrandbits(32)
        await arm_injector(dut, mode=1, match_addr=1, addr=addr, mask=1 << bit)
        await mem_wr(dut, addr, data)
        got, err = await mem_rd(dut, addr)
        assert got == data, f"Bit {bit} miscorrected: {got:#x} != {data:#x}"
        assert err == 1, f"Bit {bit} err expected 1 got {err}"
        await ClockCycles(dut.clk, 2)
        got2, err2 = await mem_rd(dut, addr)
        assert got2 == data and err2 == 0, f"Bit {bit} not healed by demand scrub"

    err_cnt = await csr_rd(dut, CSR_ERR_CNT)
    assert (err_cnt & 0xFFFF) == 39
    assert (err_cnt >> 16) == 0
    scrub_cnt = await csr_rd(dut, CSR_SCRUB_CNT)
    assert (scrub_cnt & 0xFFFF) == 39


@cocotb.test()
async def test_exhaustive_double_bit_and_no_writeback(dut):
    cocotb.start_soon(Clock(dut.clk, 10, units="ns").start())
    await reset_dut(dut)
    await csr_wr(dut, CSR_CTRL, 0x32)  # demand_scrub_en=1

    count = 0
    for i, j in itertools.combinations(range(39), 2):
        mask = (1 << i) | (1 << j)
        await arm_injector(dut, mode=1, match_addr=1, addr=7, mask=mask)
        await mem_wr(dut, 7, 0xA55A_5AA5 ^ count)
        _, err = await mem_rd(dut, 7)
        assert err == 2, f"Double-bit pair ({i},{j}) gave err={err}"
        count += 1

    # Confirm last UE word was NOT silently rewritten as valid
    _, err_again = await mem_rd(dut, 7)
    assert err_again == 2
    assert int(dut.irq_ue.value) == 1
    err_cnt = await csr_rd(dut, CSR_ERR_CNT)
    assert (err_cnt & 0xFFFF) == 0
    assert (err_cnt >> 16) == 742


@cocotb.test()
async def test_background_scrub_and_march_c_minus(dut):
    cocotb.start_soon(Clock(dut.clk, 10, units="ns").start())
    await reset_dut(dut)

    # Silent fault on ECC parity bit 37, repaired purely by background scrub
    await csr_wr(dut, CSR_CTRL, 0x30)  # demand_scrub_en=0
    await arm_injector(dut, mode=1, match_addr=1, addr=12, mask=1 << 37)
    await mem_wr(dut, 12, 0x1122_3344)
    await csr_wr(dut, CSR_SCRUB_INTERVAL, 1)
    await csr_wr(dut, CSR_CTRL, 0x09)  # scrub_once=1, scrub_en=1
    await ClockCycles(dut.clk, 100)

    got, err = await mem_rd(dut, 12)
    assert got == 0x1122_3344 and err == 0
    last_err = await csr_rd(dut, CSR_LAST_ERR)
    assert ((last_err >> 7) & 1) == 1  # from background scrub
    assert ((last_err >> 8) & 0xFFFF) == 12

    # Clean March C- run
    await csr_wr(dut, CSR_CTRL, 0x36)  # clear + mbist_start
    for _ in range(400):
        await RisingEdge(dut.clk)
        if int(dut.mbist_done.value) == 1:
            break
    assert int(dut.mbist_done.value) == 1 and int(dut.mbist_fail.value) == 0

    # Stuck-at-0 on data bit 19 at addr 4 caught by March C-
    await arm_injector(dut, mode=3, match_addr=1, addr=4, mask=0, bit_idx=19, sa_val=0)
    await csr_wr(dut, CSR_CTRL, 0x36)
    for _ in range(400):
        await RisingEdge(dut.clk)
        if int(dut.mbist_done.value) == 1:
            break
    assert int(dut.mbist_done.value) == 1 and int(dut.mbist_fail.value) == 1
    info = await csr_rd(dut, CSR_MBIST_FAIL_INFO)
    assert (info & 0xFFFF) == 4
    mask_lo = await csr_rd(dut, CSR_MBIST_MASK_LO)
    assert mask_lo == (1 << 19)


@cocotb.test()
async def test_rd_disturb_and_all_csrs(dut):
    cocotb.start_soon(Clock(dut.clk, 10, units="ns").start())
    await reset_dut(dut)
    await csr_wr(dut, CSR_CTRL, 0x30)  # demand_scrub_en=0

    await mem_wr(dut, 3, 0xBEEF_CAFE)
    raw_ecc = await csr_rd(dut, 0xF)
    assert 0 <= raw_ecc <= 0x7F

    # Read-path one-shot disturb: single bit corrected, second read clean
    await arm_injector(dut, mode=2, match_addr=1, addr=3, mask=1 << 14)
    got, err = await mem_rd(dut, 3)
    assert got == 0xBEEF_CAFE and err == 1
    got2, err2 = await mem_rd(dut, 3)
    assert got2 == 0xBEEF_CAFE and err2 == 0

    # Out-of-range stuck-at bit (>=39) must not corrupt reads
    await arm_injector(dut, mode=3, match_addr=1, addr=3, mask=0, bit_idx=40, sa_val=1)
    got3, err3 = await mem_rd(dut, 3)
    assert got3 == 0xBEEF_CAFE and err3 == 0


@cocotb.test()
async def test_all_mbist_backgrounds_and_abort(dut):
    cocotb.start_soon(Clock(dut.clk, 10, units="ns").start())
    await reset_dut(dut)
    await csr_wr(dut, CSR_INJ_CTRL, 0)

    for bg in range(4):
        await csr_wr(dut, CSR_CTRL, 0x36 | (bg << 7))
        for _ in range(400):
            await RisingEdge(dut.clk)
            if int(dut.mbist_done.value) == 1:
                break
        assert int(dut.mbist_done.value) == 1 and int(dut.mbist_fail.value) == 0

    # Live abort mid-run leaves FSM cleanly idle for host access
    await csr_wr(dut, CSR_CTRL, 0x36)
    await ClockCycles(dut.clk, 10)
    assert int(dut.mbist_busy.value) == 1
    await csr_wr(dut, CSR_CTRL, 0x42)  # mbist_abort -> runs zero-init sweep first
    for _ in range(40):
        await RisingEdge(dut.clk)
        if int(dut.mbist_busy.value) == 0:
            break
    assert int(dut.mbist_busy.value) == 0 and int(dut.mbist_done.value) == 0
    await mem_wr(dut, 1, 0x1357_9BDF)
    got, err = await mem_rd(dut, 1)
    assert got == 0x1357_9BDF and err == 0


@cocotb.test()
async def test_v2_cmd_only_overlap_7bg_bisr(dut):
    cocotb.start_soon(Clock(dut.clk, 10, units="ns").start())
    await reset_dut(dut)

    # Extended v2 version & BISR capabilities via bank 1
    dut.req_csr_bank.value = 1
    assert await csr_rd(dut, 0xF) == 0x4D530200
    assert await csr_rd(dut, 0x3) == 0x02050002
    dut.req_csr_bank.value = 0

    # CTRL[31] command-only preserves scrub/background config
    await csr_wr(dut, CSR_CTRL, 0x0133)
    await csr_wr(dut, CSR_CTRL, 0x8000_0020)
    assert await csr_rd(dut, CSR_CTRL) == 0x0103

    # Overlapping MBIST start rejected with rsp_err=2
    await csr_wr(dut, CSR_CTRL, 0x00B6)
    await ClockCycles(dut.clk, 3)
    _, err = await bus_txn(dut, 1, 1, CSR_CTRL, 0x0136)
    assert err == 2
    for _ in range(400):
        await RisingEdge(dut.clk)
        if int(dut.mbist_busy.value) == 0:
            break
    assert int(dut.mbist_done.value) == 1 and int(dut.mbist_fail.value) == 0

    # 7-BG sequential sweep
    dut.req_csr_bank.value = 1
    await csr_wr(dut, 0x4, 0x8)
    dut.req_csr_bank.value = 0
    await csr_wr(dut, CSR_CTRL, 0x8000_0034)
    for _ in range(2500):
        await RisingEdge(dut.clk)
        if int(dut.mbist_done.value) == 1 and int(dut.mbist_busy.value) == 0:
            break
    dut.req_csr_bank.value = 1
    mcyc = await csr_rd(dut, 0x6)
    icyc = await csr_rd(dut, 0x7)
    dut.req_csr_bank.value = 0
    assert mcyc == 1680 and icyc == 16 and int(dut.mbist_fail.value) == 0
