// Copyright 2026 Shiven Taparia
// Licensed under the Apache License, Version 2.0 (SPDX-License-Identifier: Apache-2.0)
//
// Comprehensive 10-scenario verification bench for MemShield word-level BISR/BIRA:
//   1. Fault-free memory
//   2. One defective data bit repaired
//   3. One defective ECC parity bit repaired
//   4. Multiple defects at the same physical address (duplicate suppression + multi_hit)
//   5. Multiple defective addresses within spare capacity (2 spares allocated)
//   6. Defective spare location skipped cleanly in favor of healthy spare
//   7. More defective addresses than available spares (exhaustion + unrepairable)
//   8. Successful logical reads, writes, and partial-byte RMW after repair
//   9. Background scrubbing transparently heals a fault stored in a spare word
//  10. Diagnostic raw MBIST bypass, abort, re-diagnosis, bisr_clr, and reset

`timescale 1ns/1ps

module memshield_bisr_tb;
  localparam integer ADDR_W     = 4;
  localparam integer DEPTH      = 16;
  localparam integer NUM_SPARES = 2;
  localparam integer PHY_DEPTH  = DEPTH + NUM_SPARES; // 18 real words
  localparam integer PHY_ADDR_W = 5;

  // Bank 0 CSRs
  localparam [3:0] CSR_CTRL       = 4'h0;
  localparam [3:0] CSR_STATUS     = 4'h1;
  localparam [3:0] CSR_SCRUB_INT  = 4'h2;
  localparam [3:0] CSR_ERR_CNT    = 4'h3;
  localparam [3:0] CSR_SCRUB_CNT  = 4'h4;
  localparam [3:0] CSR_LAST_ERR   = 4'h5;
  localparam [3:0] CSR_INJ_MASKLO = 4'h9;
  localparam [3:0] CSR_INJ_MASKHI = 4'hA;
  localparam [3:0] CSR_INJ_CTRL   = 4'hB;

  // Bank 1 CSRs
  localparam [3:0] CSR_BISR_CTRL   = 4'h0; // 0x1080
  localparam [3:0] CSR_BISR_STATUS = 4'h1; // 0x1084
  localparam [3:0] CSR_BISR_ENTRY  = 4'h2; // 0x1088
  localparam [3:0] CSR_BISR_CAPS   = 4'h3; // 0x108C

  reg                   clk = 1'b0;
  reg                   rst_n = 1'b0;
  reg                   req_valid = 1'b0;
  wire                  req_ready;
  reg                   req_we = 1'b0;
  reg                   req_is_csr = 1'b0;
  reg                   req_csr_bank = 1'b0;
  reg  [ADDR_W-1:0]     req_addr = 4'd0;
  reg  [31:0]           req_wdata = 32'd0;
  reg  [3:0]            req_wstrb = 4'hF;
  wire                  rsp_valid;
  wire [31:0]           rsp_rdata;
  wire [1:0]            rsp_err;
  wire                  irq_ce, irq_ue, mbist_busy, mbist_done, mbist_fail;
  wire                  sram_req, sram_we;
  wire [PHY_ADDR_W-1:0] sram_addr;
  wire [38:0]           sram_wdata;
  reg  [38:0]           sram_rdata;

  always #5 clk = ~clk;

  memshield_ctrl #(
    .ADDR_W     (ADDR_W),
    .NUM_SPARES (NUM_SPARES)
  ) u_dut (
    .clk          (clk),
    .rst_n        (rst_n),
    .req_valid    (req_valid),
    .req_ready    (req_ready),
    .req_we       (req_we),
    .req_is_csr   (req_is_csr),
    .req_csr_bank (req_csr_bank),
    .req_addr     (req_addr),
    .req_wdata    (req_wdata),
    .req_wstrb    (req_wstrb),
    .rsp_valid    (rsp_valid),
    .rsp_rdata    (rsp_rdata),
    .rsp_err      (rsp_err),
    .irq_ce       (irq_ce),
    .irq_ue       (irq_ue),
    .mbist_busy   (mbist_busy),
    .mbist_done   (mbist_done),
    .mbist_fail   (mbist_fail),
    .sram_req     (sram_req),
    .sram_we      (sram_we),
    .sram_addr    (sram_addr),
    .sram_wdata   (sram_wdata),
    .sram_rdata   (sram_rdata)
  );

  // Real 18 x 39-bit physical SRAM with programmable per-word stuck-at fault masks
  reg [38:0] mem [0:PHY_DEPTH-1];
  reg [38:0] sa0_mask [0:PHY_DEPTH-1];
  reg [38:0] sa1_mask [0:PHY_DEPTH-1];
  integer mi;

  always @(posedge clk) begin
    if (!rst_n) begin
      sram_rdata <= 39'd0;
      for (mi = 0; mi < PHY_DEPTH; mi = mi + 1) mem[mi] <= 39'd0;
    end else if (sram_req && sram_addr < PHY_DEPTH) begin
      if (sram_we) begin
        mem[sram_addr] <= (sram_wdata & ~sa0_mask[sram_addr]) | sa1_mask[sram_addr];
      end else begin
        sram_rdata <= (mem[sram_addr] & ~sa0_mask[sram_addr]) | sa1_mask[sram_addr];
      end
    end
  end

  task clear_faults;
    integer k;
    for (k = 0; k < PHY_DEPTH; k = k + 1) begin
      sa0_mask[k] = 39'd0;
      sa1_mask[k] = 39'd0;
    end
  endtask

  task do_reset;
    begin
      clear_faults();
      req_valid = 0; req_we = 0; req_is_csr = 0; req_csr_bank = 0;
      req_addr = 0; req_wdata = 0; req_wstrb = 4'hF;
      rst_n = 0;
      repeat (4) @(posedge clk);
      @(negedge clk); rst_n = 1;
      @(posedge clk);
    end
  endtask

  task bus_txn(input bank, input is_csr, input we, input [3:0] addr, input [31:0] wdata, input [3:0] strb,
               output [31:0] o_data, output [1:0] o_err);
    integer wc;
    begin
      @(negedge clk);
      req_valid = 1; req_csr_bank = bank; req_is_csr = is_csr; req_we = we;
      req_addr = addr; req_wdata = wdata; req_wstrb = strb;
      wc = 0;
      while (!req_ready && wc < 100) begin @(negedge clk); wc = wc + 1; end
      if (!req_ready) $fatal(1, "req_ready timeout");
      @(posedge clk); @(negedge clk);
      req_valid = 0;
      wc = 0;
      while (!rsp_valid && wc < 20) begin @(negedge clk); wc = wc + 1; end
      if (!rsp_valid) $fatal(1, "rsp_valid timeout");
      o_data = rsp_rdata; o_err = rsp_err;
      req_wstrb = 4'hF; req_csr_bank = 1'b0;
    end
  endtask

  task csr0_wr(input [3:0] a, input [31:0] d);
    reg [31:0] tmp; reg [1:0] e;
    bus_txn(1'b0, 1'b1, 1'b1, a, d, 4'hF, tmp, e);
  endtask
  task csr0_rd(input [3:0] a, output [31:0] d);
    reg [1:0] e;
    bus_txn(1'b0, 1'b1, 1'b0, a, 32'd0, 4'hF, d, e);
  endtask
  task csr1_wr(input [3:0] a, input [31:0] d);
    reg [31:0] tmp; reg [1:0] e;
    bus_txn(1'b1, 1'b1, 1'b1, a, d, 4'hF, tmp, e);
  endtask
  task csr1_rd(input [3:0] a, output [31:0] d);
    reg [1:0] e;
    bus_txn(1'b1, 1'b1, 1'b0, a, 32'd0, 4'hF, d, e);
  endtask
  task mem_wr(input [3:0] a, input [31:0] d, input [3:0] strb);
    reg [31:0] tmp; reg [1:0] e;
    bus_txn(1'b0, 1'b0, 1'b1, a, d, strb, tmp, e);
  endtask
  task mem_rd(input [3:0] a, output [31:0] d, output [1:0] e);
    bus_txn(1'b0, 1'b0, 1'b0, a, 32'd0, 4'hF, d, e);
  endtask

  task wait_mbist;
    integer wc;
    begin
      wc = 0;
      while (!mbist_busy && wc < 10) begin @(posedge clk); wc = wc + 1; end
      wc = 0;
      while (mbist_busy && wc < 1000) begin @(posedge clk); wc = wc + 1; end
      repeat (2) @(posedge clk);
    end
  endtask

  task run_repair_seq;
    begin
      // Enable auto_alloc=1, bisr_en=0 during physical diagnosis
      csr1_wr(CSR_BISR_CTRL, 32'h0000_0042); // bit6=test_spares, bit1=auto_alloc
      wait_mbist();
      // Raw physical MBIST on main array [0..15] (bypass=1 inside controller)
      csr0_wr(CSR_CTRL, 32'h0000_0036); // clr + mbist_start
      wait_mbist();
      // Enable transparent translation bisr_en=1, auto_alloc=1, then run logical verify
      csr1_wr(CSR_BISR_CTRL, 32'h0000_0023); // bit5=verify_start, bit1=auto_alloc, bit0=bisr_en
      wait_mbist();
    end
  endtask

  integer pass_cnt = 0;
  integer fail_cnt = 0;
  task check(input ok, input [8*36-1:0] name);
    begin
      if (ok) begin pass_cnt = pass_cnt + 1; $display("PASS: %0s", name); end
      else    begin fail_cnt = fail_cnt + 1; $display("FAIL: %0s", name); end
    end
  endtask

  reg [31:0] st, ent0, ent1, caps, rv, sc, le;
  reg [1:0]  er;
  integer i, bad;

  initial begin
    // 1. Fault-free memory + capability register honesty check
    do_reset();
    csr1_rd(CSR_BISR_CAPS, caps);
    // NUM_SPARES=2, granularity=0 (spare word), PHY_ADDR_W=5, nonvolatile=0, parity=1
    check(caps === 32'h0205_0002, "bisr_caps_volatile_word_parity");
    run_repair_seq();
    csr1_rd(CSR_BISR_STATUS, st);
    check(st[1] === 1'b1 && st[2] === 1'b1 && st[7] === 1'b1 &&
          st[15:12] === 4'd2 && st[19:16] === 4'd0 && st[23:20] === 4'd0,
          "s1_fault_free_2_healthy_0_used");

    // 2. One defective data bit repaired (word 5, data bit 11 SA0)
    do_reset();
    sa0_mask[5] = 39'd1 << 11;
    run_repair_seq();
    csr1_rd(CSR_BISR_STATUS, st);
    csr1_wr(CSR_BISR_CTRL, 32'h0000_0003); // tbl_idx=0
    csr1_rd(CSR_BISR_ENTRY, ent0);
    mem_wr(4'd5, 32'hCAFE_BABE, 4'hF);
    mem_rd(4'd5, rv, er);
    check(st[3] === 1'b1 && st[4] === 1'b0 && st[7] === 1'b1 && st[19:16] === 4'd1 &&
          ent0[21] === 1'b1 && ent0[15:0] === 16'd5 && ent0[20:16] === 5'd0 &&
          rv === 32'hCAFE_BABE && er === 2'b00,
          "s2_single_data_bit_repaired");

    // 3. One defective ECC parity bit repaired (word 9, check bit 35 SA1)
    do_reset();
    sa1_mask[9] = 39'd1 << 35;
    run_repair_seq();
    csr1_rd(CSR_BISR_STATUS, st);
    csr1_rd(CSR_BISR_ENTRY, ent0);
    mem_wr(4'd9, 32'h55AA_1234, 4'hF);
    mem_rd(4'd9, rv, er);
    check(st[3] === 1'b1 && st[7] === 1'b1 && st[19:16] === 4'd1 &&
          ent0[15:0] === 16'd9 && rv === 32'h55AA_1234 && er === 2'b00,
          "s3_single_ecc_bit_repaired");

    // 4. Multiple defects at same physical address (word 7: bit 3 SA0 + bit 34 SA1)
    do_reset();
    sa0_mask[7] = 39'd1 << 3;
    sa1_mask[7] = 39'd1 << 34;
    run_repair_seq();
    csr1_rd(CSR_BISR_STATUS, st);
    csr1_rd(CSR_BISR_ENTRY, ent0);
    mem_wr(4'd7, 32'hDEAD_BEEF, 4'hF);
    mem_rd(4'd7, rv, er);
    check(st[19:16] === 4'd1 && st[23:20] === 4'd1 && ent0[24] === 1'b1 &&
          ent0[15:0] === 16'd7 && st[7] === 1'b1 && rv === 32'hDEAD_BEEF && er === 2'b00,
          "s4_multi_defect_same_word_1_spare");

    // 5. Multiple defective addresses within spare capacity (words 3 SA0 and 12 SA1)
    // SA1@12 is detected in M1 (r0) before SA0@3 is detected in M2 (r1), so ent0=12, ent1=3.
    do_reset();
    sa0_mask[3]  = 39'd1 << 4;
    sa1_mask[12] = 39'd1 << 37;
    run_repair_seq();
    csr1_rd(CSR_BISR_STATUS, st);
    csr1_wr(CSR_BISR_CTRL, 32'h0000_0003); csr1_rd(CSR_BISR_ENTRY, ent0);
    csr1_wr(CSR_BISR_CTRL, 32'h0000_0103); csr1_rd(CSR_BISR_ENTRY, ent1);
    check(st[3] === 1'b1 && st[4] === 1'b0 && st[5] === 1'b0 && st[7] === 1'b1 &&
          st[19:16] === 4'd2 && ent0[15:0] === 16'd12 && ent0[20:16] === 5'd0 &&
          ent1[15:0] === 16'd3 && ent1[20:16] === 5'd1,
          "s5_two_defective_words_repaired");

    // 6. Defective spare location (spare 0 = physical word 16 bad, main word 4 bad)
    do_reset();
    sa1_mask[16] = 39'd1 << 20;
    sa0_mask[4]  = 39'd1 << 8;
    run_repair_seq();
    csr1_rd(CSR_BISR_STATUS, st);
    csr1_wr(CSR_BISR_CTRL, 32'h0000_0103); // tbl_idx=1 (spare 1 should hold word 4!)
    csr1_rd(CSR_BISR_ENTRY, ent1);
    mem_wr(4'd4, 32'h1357_2468, 4'hF);
    mem_rd(4'd4, rv, er);
    check(st[1] === 1'b1 && st[2] === 1'b0 && st[31:28] === 4'b0001 &&
          st[15:12] === 4'd1 && st[19:16] === 4'd1 && st[7] === 1'b1 &&
          ent1[21] === 1'b1 && ent1[15:0] === 16'd4 && ent1[20:16] === 5'd1 &&
          rv === 32'h1357_2468 && er === 2'b00,
          "s6_bad_spare_skipped_uses_spare1");

    // 7. More defective addresses than spares (words 1, 6, 11 with NUM_SPARES=2)
    do_reset();
    sa0_mask[1]  = 39'd1 << 0;
    sa0_mask[6]  = 39'd1 << 5;
    sa1_mask[11] = 39'd1 << 36;
    run_repair_seq();
    csr1_rd(CSR_BISR_STATUS, st);
    check(st[3] === 1'b0 && st[4] === 1'b1 && st[5] === 1'b1 && st[7] === 1'b0 &&
          st[19:16] === 4'd2 && st[23:20] === 4'd3 && st[27:24] === 4'd1 && irq_ue === 1'b0,
          "s7_spare_exhausted_unrepairable");

    // 8. Successful logical R/W + partial-byte RMW across ALL 16 words after repair (words 3 & 12)
    do_reset();
    sa0_mask[3]  = 39'd1 << 4;
    sa1_mask[12] = 39'd1 << 37;
    run_repair_seq();
    bad = 0;
    for (i = 0; i < DEPTH; i = i + 1) begin
      mem_wr(i[3:0], 32'hA000_0000 | i[31:0], 4'hF);
    end
    mem_wr(4'd3,  32'h00BB_CC00, 4'b0110);
    mem_wr(4'd12, 32'hDD00_00EE, 4'b1001);
    for (i = 0; i < DEPTH; i = i + 1) begin
      mem_rd(i[3:0], rv, er);
      if (i == 3) begin
        if (rv !== 32'hA0BB_CC03 || er !== 2'b00) bad = bad + 1;
      end else if (i == 12) begin
        if (rv !== 32'hDD00_00EE || er !== 2'b00) bad = bad + 1;
      end else begin
        if (rv !== (32'hA000_0000 | i[31:0]) || er !== 2'b00) bad = bad + 1;
      end
    end
    check(bad == 0, "s8_logical_rw_rmw_all16_repaired");

    // 9. Background scrubbing transparently repairs a 1-bit fault in remapped spare word 16 (log addr 5)
    do_reset();
    sa0_mask[5] = 39'd1 << 11;
    run_repair_seq();
    csr0_wr(CSR_CTRL, 32'h0000_0030); // clr alerts+counters, demand_scrub=0
    csr0_wr(CSR_INJ_MASKLO, 32'h0000_0100);
    csr0_wr(CSR_INJ_MASKHI, 32'd0);
    csr0_wr(CSR_INJ_CTRL, 32'h0000_100D); // wr_once at PHYSICAL spare 16 (0x10)
    mem_wr(4'd5, 32'hFEED_FACE, 4'hF);
    csr0_wr(CSR_SCRUB_INT, 32'd1);
    csr0_wr(CSR_CTRL, 32'h0000_0009); // scrub_once=1, scrub_en=1, demand_scrub=0
    repeat (90) @(posedge clk);
    csr0_rd(CSR_SCRUB_CNT, sc);
    csr0_rd(CSR_LAST_ERR, le);
    mem_rd(4'd5, rv, er);
    check(sc[31:16] >= 16'd1 && sc[15:0] === 16'd1 && le[7] === 1'b1 &&
          le[23:8] === 16'd5 && rv === 32'hFEED_FACE && er === 2'b00,
          "s9_bg_scrub_through_repaired_spare");

    // 10. Diagnostic raw MBIST bypass still detects physical fault 5; abort & bisr_clr reset cleanly
    csr0_wr(CSR_CTRL, 32'h0000_0036); // raw physical MBIST (must NOT hide fault 5!)
    wait_mbist();
    check(mbist_fail === 1'b1 && mbist_done === 1'b1, "s10a_raw_mbist_bypasses_remap");

    csr1_wr(CSR_BISR_CTRL, 32'h0000_0042); // abort test
    repeat (10) @(posedge clk);
    csr0_wr(CSR_CTRL, 32'h8000_0040); // cmd_only | abort
    wait_mbist();
    csr1_wr(CSR_BISR_CTRL, 32'h0000_0004); // bisr_clr
    csr1_rd(CSR_BISR_STATUS, st);
    check(!mbist_busy && st[0] === 1'b0 && st[1] === 1'b0 && st[19:16] === 4'd0,
          "s10b_abort_and_bisr_clr_clean");

    $display("SUMMARY: memshield_bisr passed=%0d failed=%0d", pass_cnt, fail_cnt);
    if (fail_cnt != 0) $fatal(1, "BISR testbench failed");
    $finish;
  end
endmodule
