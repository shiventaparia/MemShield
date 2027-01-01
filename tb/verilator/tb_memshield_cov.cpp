// Copyright 2026 Shiven Taparia
// Licensed under the Apache License, Version 2.0 (SPDX-License-Identifier: Apache-2.0)
//
// Verilator C++ verification & line/toggle coverage harness for memshield_top.
// Exercises every FSM state, all 16 CSRs, all 4 fault-injector modes (incl.
// out-of-range inj_bit >= 39), all 4 March C- backgrounds, MBIST abort,
// background + demand scrubbing, and real 16-bit counter saturation at 0xFFFF.

#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <memory>

#include "Vmemshield_top.h"
#include "verilated.h"
#include "verilated_cov.h"

static constexpr uint32_t CSR_CTRL            = 0x0;
static constexpr uint32_t CSR_STATUS          = 0x1;
static constexpr uint32_t CSR_SCRUB_INTERVAL  = 0x2;
static constexpr uint32_t CSR_ERR_CNT         = 0x3;
static constexpr uint32_t CSR_SCRUB_CNT       = 0x4;
static constexpr uint32_t CSR_LAST_ERR        = 0x5;
static constexpr uint32_t CSR_MBIST_FAIL_INFO = 0x6;
static constexpr uint32_t CSR_MBIST_MASK_LO   = 0x7;
static constexpr uint32_t CSR_MBIST_MASK_HI   = 0x8;
static constexpr uint32_t CSR_INJ_MASK_LO     = 0x9;
static constexpr uint32_t CSR_INJ_MASK_HI     = 0xA;
static constexpr uint32_t CSR_INJ_CTRL        = 0xB;
static constexpr uint32_t CSR_INJ_COUNT       = 0xC;
static constexpr uint32_t CSR_VERSION         = 0xD;
static constexpr uint32_t CSR_CONFIG          = 0xE;
static constexpr uint32_t CSR_RAW_ECC_LAST    = 0xF;

struct Harness {
  Vmemshield_top dut;
  uint64_t ticks = 0;
  int checks = 0;
  int fails = 0;

  void step() {
    dut.clk = 0;
    dut.eval();
    dut.clk = 1;
    dut.eval();
    ticks++;
  }

  void check(bool ok, const char* name) {
    checks++;
    if (!ok) {
      fails++;
      std::fprintf(stderr, "FAIL: %s (tick=%llu)\n", name,
                   static_cast<unsigned long long>(ticks));
    }
  }

  void reset() {
    dut.rst_n = 0;
    dut.req_valid = 0;
    dut.req_we = 0;
    dut.req_is_csr = 0;
    dut.req_csr_bank = 0;
    dut.req_addr = 0;
    dut.req_wdata = 0;
    dut.req_wstrb = 0xF;
    for (int i = 0; i < 4; i++) step();
    dut.rst_n = 1;
    step();
  }

  void txn(bool is_csr, bool we, uint32_t addr, uint32_t wdata,
           uint32_t* rdata_out = nullptr, uint32_t* err_out = nullptr) {
    dut.req_valid = 1;
    dut.req_is_csr = is_csr ? 1 : 0;
    dut.req_we = we ? 1 : 0;
    dut.req_addr = addr & 0xF;
    dut.req_wdata = wdata;

    bool accepted = false;
    for (int i = 0; i < 200; i++) {
      dut.clk = 0;
      dut.eval();
      bool rdy = (dut.req_ready != 0);
      dut.clk = 1;
      dut.eval();
      ticks++;
      if (rdy) {
        accepted = true;
        break;
      }
    }
    if (!accepted) {
      fails++;
      std::fprintf(stderr, "FATAL: req_ready timeout\n");
      std::exit(1);
    }

    dut.req_valid = 0;
    // Check response registered on the accept edge or subsequent cycles
    for (int i = 0; i < 30; i++) {
      if (dut.rsp_valid != 0) {
        if (rdata_out) *rdata_out = dut.rsp_rdata;
        if (err_out) *err_out = dut.rsp_err;
        return;
      }
      step();
    }
    fails++;
    std::fprintf(stderr, "FATAL: rsp_valid timeout\n");
    std::exit(1);
  }

  void csr_wr(uint32_t addr, uint32_t val) { txn(true, true, addr, val); }
  uint32_t csr_rd(uint32_t addr) {
    uint32_t rv = 0, er = 0;
    txn(true, false, addr, 0, &rv, &er);
    return rv;
  }
  void mem_wr(uint32_t addr, uint32_t val) { txn(false, true, addr, val); }
  uint32_t mem_rd(uint32_t addr, uint32_t* err_out = nullptr) {
    uint32_t rv = 0, er = 0;
    txn(false, false, addr, 0, &rv, &er);
    if (err_out) *err_out = er;
    return rv;
  }

  void arm_inj(uint32_t mode, bool match_addr, uint32_t addr, uint64_t mask,
               uint32_t bit_idx = 0, uint32_t sa_val = 0) {
    csr_wr(CSR_INJ_MASK_LO, static_cast<uint32_t>(mask & 0xFFFFFFFFULL));
    csr_wr(CSR_INJ_MASK_HI, static_cast<uint32_t>((mask >> 32) & 0x7FULL));
    uint32_t ctrl = (mode & 3U) | ((match_addr ? 1U : 0U) << 2) | (1U << 3) |
                    ((addr & 0xFFFFU) << 8) | ((bit_idx & 0x3FU) << 24) |
                    ((sa_val & 1U) << 30);
    csr_wr(CSR_INJ_CTRL, ctrl);
  }

  void wait_mbist_done() {
    for (int i = 0; i < 600; i++) {
      if (dut.mbist_done && !dut.mbist_busy) return;
      step();
    }
    fails++;
    std::fprintf(stderr, "FATAL: MBIST timeout (busy=%d done=%d fail=%d tick=%llu)\n",
                 dut.mbist_busy, dut.mbist_done, dut.mbist_fail,
                 static_cast<unsigned long long>(ticks));
    std::exit(1);
  }
};

int main(int argc, char** argv) {
  Verilated::commandArgs(argc, argv);
  Verilated::traceEverOn(false);

  auto h = std::make_unique<Harness>();
  h->reset();

  // 1. Read every CSR and verify identity / config
  h->check(h->csr_rd(CSR_VERSION) == 0x4D530100U, "cov_version");
  h->check(h->csr_rd(CSR_CONFIG) == ((7U << 24) | (32U << 16) | 16U), "cov_config");
  h->mem_wr(3, 0xCAFEBABEU);
  h->check(h->csr_rd(CSR_RAW_ECC_LAST) <= 0x7FU, "cov_raw_ecc_last");
  uint32_t err = 0;
  h->check(h->mem_rd(3, &err) == 0xCAFEBABEU && err == 0, "cov_clean_rw");

  // 2. Write-path XOR CE + demand scrub on data & ECC bits
  h->csr_wr(CSR_CTRL, 0x32U);
  for (int b = 0; b < 39; b++) {
    uint32_t a = static_cast<uint32_t>(b & 0xF);
    uint32_t d = 0x12345678U ^ (static_cast<uint32_t>(b) * 0x01010101U);
    h->arm_inj(1, true, a, 1ULL << b);
    h->mem_wr(a, d);
    h->check(h->mem_rd(a, &err) == d && err == 1, "cov_wr_xor_ce");
    h->step(); h->step();
    h->check(h->mem_rd(a, &err) == d && err == 0, "cov_wr_xor_healed");
  }
  h->check((h->csr_rd(CSR_ERR_CNT) & 0xFFFFU) == 39U, "cov_ce_cnt_39");
  h->check((h->csr_rd(CSR_SCRUB_CNT) & 0xFFFFU) == 39U, "cov_scrub_fix_39");

  // 3. Read-path XOR disturb (single-bit CE and double-bit UE, match_addr=0 & 1)
  h->csr_wr(CSR_CTRL, 0x30U); // demand_scrub_en = 0
  h->mem_wr(5, 0xA5A55A5AU);
  h->arm_inj(2, true, 5, 1ULL << 10);
  h->check(h->mem_rd(5, &err) == 0xA5A55A5AU && err == 1, "cov_rd_disturb_ce");
  h->check(h->mem_rd(5, &err) == 0xA5A55A5AU && err == 0, "cov_rd_disturb_clean_after");
  h->arm_inj(2, false, 0, (1ULL << 2) | (1ULL << 33));
  (void)h->mem_rd(2, &err);
  h->check(err == 2 && h->dut.irq_ue != 0, "cov_rd_disturb_ue_nomatch");

  // 4. Write-path double-bit UE (no writeback) + background scrub sees UE
  h->csr_wr(CSR_CTRL, 0x32U);
  h->arm_inj(1, true, 6, (1ULL << 0) | (1ULL << 38));
  h->mem_wr(6, 0xDEADBEEFU);
  h->csr_wr(CSR_SCRUB_INTERVAL, 0);
  h->csr_wr(CSR_CTRL, 0x0BU); // scrub_once + scrub_en + demand_scrub
  for (int i = 0; i < 80; i++) h->step();
  h->check((h->csr_rd(CSR_ERR_CNT) >> 16) >= 1U, "cov_bg_scrub_ue");

  // 5. Background scrub heals ECC bit 36 silently
  h->csr_wr(CSR_CTRL, 0x30U);
  h->arm_inj(1, true, 12, 1ULL << 36);
  h->mem_wr(12, 0x55AA1234U);
  h->csr_wr(CSR_SCRUB_INTERVAL, 1);
  h->csr_wr(CSR_CTRL, 0x09U);
  for (int i = 0; i < 120; i++) h->step();
  h->check(h->mem_rd(12, &err) == 0x55AA1234U && err == 0, "cov_bg_scrub_healed");
  h->check(((h->csr_rd(CSR_LAST_ERR) >> 7) & 1U) == 1U, "cov_last_err_from_scrub");
  h->check((h->csr_rd(CSR_SCRUB_CNT) >> 16) >= 1U, "cov_scrub_pass_cnt");

  // 5b. Scrubber interval clamp + scrub-path read-disturb & stuck-at fault hits
  h->csr_wr(CSR_CTRL, 0x30U);
  h->csr_wr(CSR_SCRUB_INTERVAL, 500);
  h->csr_wr(CSR_CTRL, 0x01U); // enable periodic scrub (timer_q starts counting)
  h->step(); h->step();
  h->csr_wr(CSR_SCRUB_INTERVAL, 2); // lowers interval < timer_q -> clamp branch
  h->arm_inj(2, false, 0, 1ULL << 4);
  for (int i = 0; i < 16; i++) h->step();
  h->check((h->csr_rd(CSR_ERR_CNT) & 0xFFFFU) >= 1U, "cov_scrub_rd_disturb_hit");
  h->arm_inj(3, true, 0, 0, 2, 1);
  h->csr_wr(CSR_CTRL, 0x09U); // scrub_once visits word 0 with stuck-at-1
  for (int i = 0; i < 80; i++) h->step();
  h->check((h->csr_rd(CSR_INJ_COUNT) & 0xFFFFU) >= 2U, "cov_scrub_sa_hit");

  // 6. Stuck-at-0, stuck-at-1, and invalid bit index >= 39 (must be ignored)
  h->csr_wr(CSR_CTRL, 0x30U);
  h->arm_inj(3, true, 4, 0, 19, 0);
  h->mem_wr(4, 1U << 19);
  h->check(h->mem_rd(4, &err) == (1U << 19) && err == 1, "cov_sa0_corrected");
  h->arm_inj(3, true, 4, 0, 45, 1); // out-of-range bit index -> no fault
  h->check(h->mem_rd(4, &err) == (1U << 19) && err == 0, "cov_sa_oob_ignored");

  // 7. All 4 March C- backgrounds, ECC stuck-at catch, and live abort
  h->csr_wr(CSR_INJ_CTRL, 0);
  for (uint32_t bg = 0; bg < 4; bg++) {
    h->csr_wr(CSR_CTRL, 0x36U | (bg << 7));
    h->wait_mbist_done();
    h->check(h->dut.mbist_done && !h->dut.mbist_fail, "cov_mbist_bg_pass");
  }
  h->arm_inj(3, true, 9, 0, 35, 1);
  h->csr_wr(CSR_CTRL, 0x36U);
  h->wait_mbist_done();
  h->check(h->dut.mbist_fail != 0, "cov_mbist_ecc_sa1_fail");
  h->check((h->csr_rd(CSR_MBIST_FAIL_INFO) & 0xFFFFU) == 9U, "cov_mbist_fail_addr");
  h->check((h->csr_rd(CSR_MBIST_MASK_HI) & 0x7FU) == (1U << 3), "cov_mbist_mask_hi");
  (void)h->csr_rd(CSR_MBIST_MASK_LO);
  (void)h->csr_rd(CSR_STATUS);
  (void)h->csr_rd(CSR_SCRUB_INTERVAL);
  (void)h->csr_rd(CSR_INJ_MASK_LO);
  (void)h->csr_rd(CSR_INJ_MASK_HI);
  (void)h->csr_rd(CSR_INJ_CTRL);
  (void)h->csr_rd(CSR_INJ_COUNT);

  // Exercise core req_wstrb (partial RMW clean, old-CE, UE abort, zero-strobe no-op)
  h->csr_wr(CSR_CTRL, 0x32U);
  h->mem_wr(8, 0x11223344U);
  h->dut.req_wstrb = 0x2;
  h->mem_wr(8, 0x0000EE00U);
  h->dut.req_wstrb = 0x0;
  h->mem_wr(8, 0xFFFFFFFFU);
  h->dut.req_wstrb = 0xF;
  h->check(h->mem_rd(8, &err) == 0x1122EE44U && err == 0, "cov_wstrb_rmw_clean");
  h->arm_inj(1, true, 8, 1ULL << 6);
  h->mem_wr(8, 0x55667788U);
  h->dut.req_wstrb = 0x8;
  h->mem_wr(8, 0xAA000000U);
  h->dut.req_wstrb = 0xF;
  h->check(h->mem_rd(8, &err) == 0xAA667788U && err == 0, "cov_wstrb_rmw_ce");
  h->arm_inj(1, true, 8, 0x3ULL);
  h->mem_wr(8, 0xDEADBEEFU);
  h->dut.req_wstrb = 0x1;
  uint32_t rmw_ue_err = 0;
  h->txn(false, true, 8, 0xFFU, nullptr, &rmw_ue_err);
  h->dut.req_wstrb = 0xF;
  h->check(rmw_ue_err == 2 && h->dut.irq_ue != 0, "cov_wstrb_rmw_ue_abort");

  // Abort mid-MBIST while polling CSR_STATUS
  h->csr_wr(CSR_INJ_CTRL, 0);
  h->csr_wr(CSR_CTRL, 0x36U);
  for (int i = 0; i < 10; i++) h->step();
  h->check(h->dut.mbist_busy != 0, "cov_mbist_busy_midrun");
  h->check(((h->csr_rd(CSR_STATUS) >> 12) & 7U) <= 5U, "cov_status_mbist_elem");
  h->csr_wr(CSR_CTRL, 0x42U); // mbist_abort (runs zero-init sweep before releasing busy)
  for (int i = 0; i < 40 && h->dut.mbist_busy != 0; i++) h->step();
  h->check(h->dut.mbist_busy == 0, "cov_mbist_aborted");

  // Exercise bank-1 CSRs, 7-BG sweep, overlapping start rejection, and BISR spare test
  auto csr1_wr = [&](uint32_t a, uint32_t v) {
    h->dut.req_csr_bank = 1; h->csr_wr(a, v); h->dut.req_csr_bank = 0;
  };
  auto csr1_rd = [&](uint32_t a) {
    h->dut.req_csr_bank = 1; uint32_t r = h->csr_rd(a); h->dut.req_csr_bank = 0; return r;
  };
  h->check(csr1_rd(0xF) == 0x4D530200U, "cov_version_ext");
  h->check(csr1_rd(0x3) == 0x02050002U, "cov_bisr_caps");
  csr1_wr(0x0, 0x42U); // spare test
  for (int i = 0; i < 10 && h->dut.mbist_busy == 0; i++) h->step();
  for (int i = 0; i < 200 && h->dut.mbist_busy != 0; i++) h->step();
  h->step(); h->step();
  h->check((csr1_rd(0x1) & 0x6U) == 0x6U, "cov_bisr_spares_tested");
  csr1_wr(0x4, 0x8U); // all_bg_en=1
  h->csr_wr(CSR_CTRL, 0x80000034U);
  for (int i = 0; i < 5; i++) h->step();
  uint32_t rej_err = 0;
  h->txn(true, true, CSR_CTRL, 0x36U, nullptr, &rej_err);
  h->check(rej_err == 2U, "cov_mbist_overlap_rej");
  for (int i = 0; i < 2200 && h->dut.mbist_busy != 0; i++) h->step();
  h->check(csr1_rd(0x6) == 1680U && csr1_rd(0x7) == 16U, "cov_7bg_cycles");
  csr1_wr(0x4, 0x0U);
  (void)csr1_rd(0x2); (void)csr1_rd(0x5); (void)csr1_rd(0x8);
  (void)csr1_rd(0x9); (void)csr1_rd(0xA); (void)csr1_rd(0xB); (void)csr1_rd(0xD);
  csr1_wr(0x8, 0x04020001U); // adaptive + thresh
  csr1_wr(0xB, 0x00000008U);
  h->csr_wr(CSR_CTRL, 0x33U);
  h->csr_wr(CSR_SCRUB_INTERVAL, 0x4U);
  h->dut.req_valid = 1; h->dut.req_is_csr = 0; h->dut.req_we = 0; h->dut.req_addr = 0;
  for (int i = 0; i < 120; i++) h->step();
  h->dut.req_valid = 0;
  for (int i = 0; i < 10; i++) h->step();
  h->check(csr1_rd(0xD) >= 64U, "cov_scrub_defer_max");
  csr1_wr(0x8, 0x0U);
  h->csr_wr(CSR_CTRL, 0x32U);

  // 8. Real 16-bit saturating counter proof (65,538 CE events -> stays 0xFFFF!)
  h->csr_wr(CSR_CTRL, 0x30U); // demand_scrub_en=0 so 1 word triggers repeated CE
  h->arm_inj(3, true, 1, 0, 7, 1);
  h->mem_wr(1, 0x00000000U);
  for (int i = 0; i < 65540; i++) {
    uint32_t rv = h->mem_rd(1, &err);
    if (rv != 0U || err != 1U) {
      h->check(false, "cov_sat_ce_read");
      break;
    }
  }
  uint32_t ec = h->csr_rd(CSR_ERR_CNT);
  uint32_t ic = h->csr_rd(CSR_INJ_COUNT);
  h->check((ec & 0xFFFFU) == 0xFFFFU, "cov_ce_saturates_ffff");
  h->check((ic & 0xFFFFU) == 0xFFFFU, "cov_inj_saturates_ffff");

  // Also test UE saturation path quickly (65,540 UE reads)
  h->csr_wr(CSR_CTRL, 0x30U);
  h->arm_inj(1, true, 2, (1ULL << 0) | (1ULL << 1));
  h->mem_wr(2, 0x0U);
  h->csr_wr(CSR_INJ_CTRL, 0);
  for (int i = 0; i < 65540; i++) {
    (void)h->mem_rd(2, &err);
    if (err != 2U) {
      h->check(false, "cov_sat_ue_read");
      break;
    }
  }
  ec = h->csr_rd(CSR_ERR_CNT);
  h->check((ec >> 16) == 0xFFFFU, "cov_ue_saturates_ffff");

  VerilatedCov::write("build/verilator_coverage.dat");
  std::printf("SUMMARY: verilator_cov checks=%d failed=%d ticks=%llu\n",
              h->checks, h->fails, static_cast<unsigned long long>(h->ticks));
  return h->fails == 0 ? 0 : 1;
}
