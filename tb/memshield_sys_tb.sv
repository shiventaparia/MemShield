// Copyright 2026 Shiven Taparia
// Licensed under the Apache License, Version 2.0 (SPDX-License-Identifier: Apache-2.0)
//
// Full-system verification bench for memshield_top (DEPTH=16, 32b data + 7b ECC).
// Covers:
//   - CSR identity/config registers
//   - Clean write/read across full memory
//   - All 39 single-bit fault injections through full controller + syndrome check
//   - All 741 double-bit fault injections through full controller + UE alert check
//   - Demand scrubbing (read repair heals stored codeword)
//   - Background periodic scrubbing & scrub_once sweep
//   - UE non-writeback reliability invariant (second read still reports UE)
//   - Host strict priority during continuous scrubbing (interval=0)
//   - Persistent stuck-at fault detection by March C- MBIST (including ECC bit)
//   - MBIST mid-run abort & clean recovery
//   - Counter & alert clearing
// Generates VCD traces when +DUMP_VCD is passed.

`timescale 1ns/1ps

module memshield_sys_tb;
  localparam integer ADDR_W = 4;
  localparam integer DEPTH  = 16;

  // CSR addresses
  localparam [3:0] CSR_CTRL            = 4'h0;
  localparam [3:0] CSR_STATUS          = 4'h1;
  localparam [3:0] CSR_SCRUB_INTERVAL  = 4'h2;
  localparam [3:0] CSR_ERR_CNT         = 4'h3;
  localparam [3:0] CSR_SCRUB_CNT       = 4'h4;
  localparam [3:0] CSR_LAST_ERR        = 4'h5;
  localparam [3:0] CSR_MBIST_FAIL_INFO = 4'h6;
  localparam [3:0] CSR_MBIST_MASK_LO   = 4'h7;
  localparam [3:0] CSR_MBIST_MASK_HI   = 4'h8;
  localparam [3:0] CSR_INJ_MASK_LO     = 4'h9;
  localparam [3:0] CSR_INJ_MASK_HI     = 4'hA;
  localparam [3:0] CSR_INJ_CTRL        = 4'hB;
  localparam [3:0] CSR_INJ_COUNT       = 4'hC;
  localparam [3:0] CSR_VERSION         = 4'hD;
  localparam [3:0] CSR_CONFIG          = 4'hE;
  localparam [3:0] CSR_RAW_ECC_LAST    = 4'hF;

  reg         clk = 1'b0;
  reg         rst_n = 1'b0;
  reg         req_valid = 1'b0;
  wire        req_ready;
  reg         req_we = 1'b0;
  reg         req_is_csr = 1'b0;
  reg         req_csr_bank = 1'b0;
  reg  [3:0]  req_addr = 4'd0;
  reg  [31:0] req_wdata = 32'd0;
  reg  [3:0]  req_wstrb = 4'hF;
  wire        rsp_valid;
  wire [31:0] rsp_rdata;
  wire [1:0]  rsp_err;
  wire        irq_ce, irq_ue, mbist_busy, mbist_done, mbist_fail;

  always #5 clk = ~clk;

  memshield_top #(
    .ADDR_W (ADDR_W)
  ) u_dut (
    .clk        (clk),
    .rst_n      (rst_n),
    .req_valid  (req_valid),
    .req_ready  (req_ready),
    .req_we     (req_we),
    .req_is_csr (req_is_csr),
    .req_csr_bank (req_csr_bank),
    .req_addr   (req_addr),
    .req_wdata  (req_wdata),
    .req_wstrb  (req_wstrb),
    .rsp_valid  (rsp_valid),
    .rsp_rdata  (rsp_rdata),
    .rsp_err    (rsp_err),
    .irq_ce     (irq_ce),
    .irq_ue     (irq_ue),
    .mbist_busy (mbist_busy),
    .mbist_done (mbist_done),
    .mbist_fail (mbist_fail)
  );

  integer pass_cnt = 0;
  integer fail_cnt = 0;
  integer i, j, k;
  reg [31:0] rval;
  reg [1:0]  rerr;
  reg [38:0] mask;
  reg [31:0] tmp;
  reg [31:0] ref_data;

  task do_reset;
    begin
      req_valid    = 1'b0;
      req_we       = 1'b0;
      req_is_csr   = 1'b0;
      req_csr_bank = 1'b0;
      req_addr     = 4'd0;
      req_wdata  = 32'd0;
      req_wstrb  = 4'hF;
      rst_n      = 1'b0;
      repeat (4) @(posedge clk);
      @(negedge clk);
      rst_n = 1'b1;
      @(posedge clk);
    end
  endtask

  task bus_txn(
    input        is_csr,
    input        we,
    input [3:0]  addr,
    input [31:0] wdata,
    output [31:0] o_data,
    output [1:0]  o_err
  );
    integer wait_c;
    begin
      @(negedge clk);
      req_valid  = 1'b1;
      req_is_csr = is_csr;
      req_we     = we;
      req_addr   = addr;
      req_wdata  = wdata;
      wait_c = 0;
      while (!req_ready && wait_c < 100) begin
        @(negedge clk);
        wait_c = wait_c + 1;
      end
      if (!req_ready) $fatal(1, "Timeout waiting for req_ready");
      @(posedge clk);
      @(negedge clk);
      req_valid = 1'b0;
      wait_c = 0;
      while (!rsp_valid && wait_c < 20) begin
        @(negedge clk);
        wait_c = wait_c + 1;
      end
      if (!rsp_valid) $fatal(1, "Timeout waiting for rsp_valid");
      o_data = rsp_rdata;
      o_err  = rsp_err;
    end
  endtask

  task csr_wr(input [3:0] a, input [31:0] d);
    reg [31:0] dummy; reg [1:0] derr;
    bus_txn(1'b1, 1'b1, a, d, dummy, derr);
  endtask

  task csr_rd(input [3:0] a, output [31:0] d);
    reg [1:0] derr;
    bus_txn(1'b1, 1'b0, a, 32'd0, d, derr);
  endtask

  task mem_wr(input [3:0] a, input [31:0] d);
    reg [31:0] dummy; reg [1:0] derr;
    bus_txn(1'b0, 1'b1, a, d, dummy, derr);
  endtask

  task mem_rd(input [3:0] a, output [31:0] d, output [1:0] e);
    bus_txn(1'b0, 1'b0, a, 32'd0, d, e);
  endtask

  task check_cond(input ok, input [8*32-1:0] name);
    begin
      if (ok) begin
        pass_cnt = pass_cnt + 1;
        $display("PASS: %0s", name);
      end else begin
        fail_cnt = fail_cnt + 1;
        $display("FAIL: %0s", name);
      end
    end
  endtask

  task arm_inj(input [1:0] mode, input match_addr, input [3:0] addr, input [38:0] m, input [5:0] bit_i, input sa_v);
    begin
      csr_wr(CSR_INJ_MASK_LO, m[31:0]);
      csr_wr(CSR_INJ_MASK_HI, {25'd0, m[38:32]});
      csr_wr(CSR_INJ_CTRL, {1'b0, sa_v, bit_i, 12'd0, addr, 4'd0, 1'b1, match_addr, mode});
    end
  endtask

  initial begin
    if ($test$plusargs("DUMP_VCD")) begin
      $dumpfile("build/memshield_sys.vcd");
      $dumpvars(0, memshield_sys_tb);
    end

    do_reset();

    // 1. Identity & config CSRs
    csr_rd(CSR_VERSION, rval);
    check_cond(rval === 32'h4D53_0100, "csr_version_id");
    csr_rd(CSR_CONFIG, rval);
    check_cond(rval === {8'd7, 8'd32, 16'd16}, "csr_config_geometry");

    // 2. Clean write/read across all 16 words
    for (i = 0; i < DEPTH; i = i + 1) begin
      mem_wr(i[3:0], 32'hA500_0000 ^ (i * 32'h0101_1011));
    end
    for (i = 0; i < DEPTH; i = i + 1) begin
      mem_rd(i[3:0], rval, rerr);
      if (rval !== (32'hA500_0000 ^ (i * 32'h0101_1011)) || rerr !== 2'b00) begin
        $display("FAIL: mem rw mismatch addr=%0d got=%08h err=%b", i, rval, rerr);
        fail_cnt = fail_cnt + 1;
      end
    end
    check_cond(!irq_ce && !irq_ue, "clean_rw_no_alerts");

    // 3. Demand scrubbing heals single-bit write-path fault on first read
    ref_data = 32'hCAFE_BABE;
    csr_wr(CSR_CTRL, 32'h0000_0032); // clr_alerts | clr_counters | demand_scrub_en=1
    arm_inj(2'b01, 1'b1, 4'd5, 39'd1 << 11, 6'd0, 1'b0);
    mem_wr(4'd5, ref_data);
    mem_rd(4'd5, rval, rerr);
    check_cond(rval === ref_data && rerr === 2'b01 && irq_ce && !irq_ue, "demand_scrub_first_read_ce");
    repeat (2) @(posedge clk);
    mem_rd(4'd5, rval, rerr);
    check_cond(rval === ref_data && rerr === 2'b00, "demand_scrub_healed_second_read");
    csr_rd(CSR_ERR_CNT, rval);
    check_cond(rval === 32'h0000_0001, "err_cnt_ce1_ue0");
    csr_rd(CSR_SCRUB_CNT, rval);
    check_cond(rval[15:0] === 16'd1, "scrub_fix_cnt_1");

    // 4. Exhaustive single-bit faults (all 39 positions) through full controller
    csr_wr(CSR_CTRL, 32'h0000_0032); // demand_scrub_en=1, clear alerts+counters
    ref_data = 32'hDEAD_BEEF;
    k = 0;
    for (i = 0; i < 39; i = i + 1) begin
      arm_inj(2'b01, 1'b1, i[3:0], 39'd1 << i, 6'd0, 1'b0);
      mem_wr(i[3:0], ref_data ^ i);
      mem_rd(i[3:0], rval, rerr);
      if (rval === (ref_data ^ i) && rerr === 2'b01) k = k + 1;
      else $display("FAIL: ctrl single bit=%0d got=%08h err=%b", i, rval, rerr);
      repeat (2) @(posedge clk);
      mem_rd(i[3:0], rval, rerr);
      if (rval !== (ref_data ^ i) || rerr !== 2'b00) begin
        $display("FAIL: ctrl single heal bit=%0d got=%08h err=%b", i, rval, rerr);
        fail_cnt = fail_cnt + 1;
      end
    end
    csr_rd(CSR_ERR_CNT, rval);
    check_cond(k == 39 && rval === 32'h0000_0027, "ctrl_all_39_single_corrected");

    // 5. Exhaustive double-bit pairs (all 741 pairs) + UE non-writeback invariant
    csr_wr(CSR_CTRL, 32'h0000_0032); // clr alerts+counters, demand_scrub_en=1
    k = 0;
    for (i = 0; i < 39; i = i + 1) begin
      for (j = i + 1; j < 39; j = j + 1) begin
        mask = (39'd1 << i) | (39'd1 << j);
        arm_inj(2'b01, 1'b1, 4'd3, mask, 6'd0, 1'b0);
        mem_wr(4'd3, 32'h1357_9BDF);
        mem_rd(4'd3, rval, rerr);
        if (rerr === 2'b10) k = k + 1;
        else $display("FAIL: ctrl double pair=(%0d,%0d) err=%b", i, j, rerr);
      end
    end
    // Confirm UE word was NOT written back as repaired
    mem_rd(4'd3, rval, rerr);
    check_cond(k == 741 && rerr === 2'b10 && irq_ue, "ctrl_all_741_double_ue_no_wb");
    csr_rd(CSR_ERR_CNT, rval);
    check_cond(rval[31:16] === 16'd742 && rval[15:0] === 16'd0, "err_cnt_ue_742_ce_0");

    // 6. Background scrubbing heals silent errors without host reading them
    csr_wr(CSR_CTRL, 32'h0000_0030); // clr alerts+counters, demand_scrub_en=0, scrub_en=0
    mem_wr(4'd3, 32'h0000_0000);     // overwrite previous UE word cleanly
    arm_inj(2'b01, 1'b1, 4'd7, 39'd1 << 34, 6'd0, 1'b0); // corrupt ECC bit 34!
    mem_wr(4'd7, 32'h55AA_33CC);
    csr_wr(CSR_SCRUB_INTERVAL, 32'd2);
    csr_wr(CSR_CTRL, 32'h0000_0009); // scrub_once=1, scrub_en=1, demand_scrub_en=0
    repeat (80) @(posedge clk);
    csr_rd(CSR_SCRUB_CNT, rval);
    check_cond(rval[31:16] >= 16'd1 && rval[15:0] === 16'd1, "bg_scrub_healed_ecc_bit");
    csr_rd(CSR_LAST_ERR, rval);
    check_cond(rval[7] === 1'b1 && rval[23:8] === 16'd7, "bg_scrub_last_err_source_addr");
    // Host reads addr 7: now completely clean (err==0)!
    mem_rd(4'd7, rval, rerr);
    check_cond(rval === 32'h55AA_33CC && rerr === 2'b00, "bg_scrub_clean_host_read");

    // 7. Continuous scrubbing (interval=0) does not corrupt back-to-back host traffic
    csr_wr(CSR_SCRUB_INTERVAL, 32'd0);
    csr_wr(CSR_CTRL, 32'h0000_0003); // scrub_en=1, demand_scrub_en=1
    for (i = 0; i < DEPTH; i = i + 1) begin
      mem_wr(i[3:0], 32'hF0F0_0000 + i);
      mem_rd(i[3:0], rval, rerr);
      if (rval !== (32'hF0F0_0000 + i) || rerr !== 2'b00) begin
        $display("FAIL: host priority rw addr=%0d got=%08h err=%b", i, rval, rerr);
        fail_cnt = fail_cnt + 1;
      end
    end
    check_cond(1'b1, "host_priority_under_scrub");
    csr_wr(CSR_CTRL, 32'h0000_0002); // disable bg scrub for MBIST tests

    // 8. One-shot read-path injection
    csr_wr(CSR_CTRL, 32'h0000_0030); // clr, demand_scrub_en=0
    mem_wr(4'd10, 32'h89AB_CDEF);
    arm_inj(2'b10, 1'b1, 4'd10, 39'd1 << 0, 6'd0, 1'b0);
    mem_rd(4'd10, rval, rerr);
    check_cond(rval === 32'h89AB_CDEF && rerr === 2'b01, "rd_once_inj_corrected");
    mem_rd(4'd10, rval, rerr);
    check_cond(rval === 32'h89AB_CDEF && rerr === 2'b00, "rd_once_auto_disarmed");

    // 9. Clean March C- MBIST run
    csr_wr(CSR_CTRL, 32'h0000_0036); // clr alerts+counters, mbist_start=1, demand_scrub_en=1
    wait (mbist_busy);
    // Verify CSR access works while MBIST runs!
    csr_rd(CSR_STATUS, tmp);
    check_cond(tmp[0] === 1'b1, "csr_readable_during_mbist");
    wait (mbist_done);
    repeat (2) @(posedge clk);
    check_cond(mbist_done && !mbist_fail && !mbist_busy, "mbist_clean_pass");

    // 10. Persistent stuck-at-1 on ECC check bit 36 caught by March C-
    arm_inj(2'b11, 1'b1, 4'd11, 39'd0, 6'd36, 1'b1);
    csr_wr(CSR_CTRL, 32'h0000_0036); // mbist_start
    wait (mbist_done);
    repeat (2) @(posedge clk);
    csr_rd(CSR_MBIST_FAIL_INFO, rval);
    csr_rd(CSR_MBIST_MASK_HI, tmp);
    check_cond(mbist_fail && rval[15:0] === 16'd11 && tmp[6:0] === (7'd1 << 4),
               "mbist_catches_stuck_at_ecc_bit");
    // Disarm injector
    csr_wr(CSR_INJ_CTRL, 32'd0);

    // 11. MBIST abort mid-run (now runs zero-init sweep before releasing busy)
    csr_wr(CSR_CTRL, 32'h0000_0036); // start
    repeat (20) @(posedge clk);
    csr_wr(CSR_CTRL, 32'h0000_0042); // abort
    k = 0;
    while (mbist_busy && k < 40) begin @(posedge clk); k = k + 1; end
    check_cond(!mbist_busy && !mbist_done, "mbist_abort_returns_idle");

    // 12. Phase 1.1: All 4 MBIST backgrounds leave valid zero codewords on every address
    csr_wr(CSR_INJ_CTRL, 32'd0);
    for (j = 0; j < 4; j = j + 1) begin
      csr_wr(CSR_CTRL, 32'h0000_0036 | (j << 7));
      wait (mbist_done && !mbist_busy);
      repeat (2) @(posedge clk);
      k = 0;
      for (i = 0; i < DEPTH; i = i + 1) begin
        mem_rd(i[3:0], rval, rerr);
        if (rval === 32'd0 && rerr === 2'b00) k = k + 1;
        else if (i == 0)
          $display("INFO: post-MBIST bg=%0d word=0 got=%08h err=%b", j, rval, rerr);
      end
      if (k != DEPTH) $display("FAIL: mbist_bg%0d_leaves_zero (%0d/%0d clean)", j, k, DEPTH);
      check_cond(k == DEPTH, "mbist_bg_leaves_valid_zero");
    end

    // 13. Phase 1.2: Abort in every March element (M0..M5) and read/write states
    //     must run zero-init sweep before releasing memory (no test patterns left).
    begin : b_abort_matrix
      integer elem_i, st_i, st_tgt, ok_cases, tot_cases, bad_w, wc;
      ok_cases  = 0;
      tot_cases = 0;
      for (elem_i = 0; elem_i < 6; elem_i = elem_i + 1) begin
        for (st_i = 0; st_i < 2; st_i = st_i + 1) begin
          // st_i=0: read state (BIST_READ=1); st_i=1: write state (BIST_WRITE=3)
          // M0 is write-only; M5 is read-only
          if (!((elem_i == 0 && st_i == 0) || (elem_i == 5 && st_i == 1))) begin
            st_tgt = (st_i == 0) ? 1 : 3;
            tot_cases = tot_cases + 1;
            // Preload non-zero pattern and run bg=1 (invalid ECC codewords if left behind)
            mem_wr(4'd0, 32'hDEAD_BEEF);
            csr_wr(CSR_CTRL, 32'h0000_00B6); // clr + bg=1 + mbist_start
            wc = 0;
            while (!(u_dut.u_ctrl.u_mbist.elem_q == elem_i[2:0] &&
                     u_dut.u_ctrl.u_mbist.state_q == st_tgt[2:0]) && wc < 500) begin
              @(posedge clk);
              wc = wc + 1;
            end
            if (wc >= 500) begin
              $display("FAIL: abort_reach elem=%0d st=%0d timeout", elem_i, st_tgt);
            end else begin
              csr_wr(CSR_CTRL, 32'h0000_0042); // abort
              wc = 0;
              while (mbist_busy && wc < 40) begin @(posedge clk); wc = wc + 1; end
              bad_w = 0;
              for (i = 0; i < DEPTH; i = i + 1) begin
                mem_rd(i[3:0], rval, rerr);
                if (rval !== 32'd0 || rerr !== 2'b00) bad_w = bad_w + 1;
              end
              if (mbist_busy || mbist_done || bad_w != 0)
                $display("FAIL: abort_clean elem=%0d st=%0d busy=%b done=%b bad=%0d",
                         elem_i, st_tgt, mbist_busy, mbist_done, bad_w);
              else
                ok_cases = ok_cases + 1;
            end
          end
        end
      end
      check_cond(ok_cases == tot_cases && tot_cases == 10, "mbist_abort_all_elems_rw_clean");
    end

    // 14. Phase 1.3: Core req_wstrb (all 16 strobes clean & with old CE, UE abort, WSTRB=0 no-op)
    begin : b_core_wstrb
      integer si, ok_c, ok_ce;
      reg [31:0] bw, nw, ew;
      reg [1:0]  we;
      ok_c = 0; ok_ce = 0;
      bw = 32'h1234_5678;
      nw = 32'hA5B6_C7D8;
      csr_wr(CSR_INJ_CTRL, 32'd0);
      for (si = 0; si < 16; si = si + 1) begin
        ew = {si[3] ? nw[31:24] : bw[31:24],
              si[2] ? nw[23:16] : bw[23:16],
              si[1] ? nw[15:8]  : bw[15:8],
              si[0] ? nw[7:0]   : bw[7:0]};
        // Clean
        csr_wr(CSR_CTRL, 32'h0000_0032);
        mem_wr(4'd8, bw);
        req_wstrb = si[3:0];
        bus_txn(1'b0, 1'b1, 4'd8, nw, rval, we);
        req_wstrb = 4'hF;
        mem_rd(4'd8, rval, rerr);
        csr_rd(CSR_SCRUB_CNT, tmp);
        if (we === 2'b00 && rval === ew && rerr === 2'b00 && tmp[15:0] === 16'd0)
          ok_c = ok_c + 1;
        else
          $display("FAIL: core_wstrb_clean s=%b we=%b got=%08h exp=%08h fix=%0d",
                   si[3:0], we, rval, ew, tmp[15:0]);
        // Old word has 1-bit fault (bit 9)
        csr_wr(CSR_CTRL, 32'h0000_0032);
        arm_inj(2'b01, 1'b1, 4'd8, 39'd1 << 9, 6'd0, 1'b0);
        mem_wr(4'd8, bw);
        req_wstrb = si[3:0];
        bus_txn(1'b0, 1'b1, 4'd8, nw, rval, we);
        req_wstrb = 4'hF;
        mem_rd(4'd8, rval, rerr);
        if (rval === ew && rerr === ((si == 0) ? 2'b01 : 2'b00) &&
            ((si == 0 || si == 15) ? 1'b1 : (we === 2'b01)))
          ok_ce = ok_ce + 1;
        else
          $display("FAIL: core_wstrb_ce s=%b we=%b got=%08h exp=%08h rerr=%b",
                   si[3:0], we, rval, ew, rerr);
      end
      check_cond(ok_c == 16, "core_wstrb_all_16_clean");
      check_cond(ok_ce == 16, "core_wstrb_all_16_old_ce");

      // WSTRB=0 must not consume write injector or overwrite word
      csr_wr(CSR_CTRL, 32'h0000_0032);
      arm_inj(2'b01, 1'b1, 4'd8, 39'd1 << 0, 6'd0, 1'b0);
      req_wstrb = 4'h0;
      bus_txn(1'b0, 1'b1, 4'd8, 32'hFFFF_FFFF, rval, we);
      req_wstrb = 4'hF;
      csr_rd(CSR_INJ_COUNT, tmp);
      check_cond(we === 2'b00 && tmp === 32'd0, "core_wstrb0_noop_no_inj");
      csr_wr(CSR_INJ_CTRL, 32'd0);

      // Partial write to UE word must NOT write and must raise UE
      csr_wr(CSR_CTRL, 32'h0000_0032);
      arm_inj(2'b01, 1'b1, 4'd9, 39'h3, 6'd0, 1'b0);
      mem_wr(4'd9, 32'hCAFE_BABE);
      req_wstrb = 4'b0010;
      bus_txn(1'b0, 1'b1, 4'd9, 32'h0000_EE00, rval, we);
      req_wstrb = 4'hF;
      mem_rd(4'd9, rval, rerr);
      csr_rd(CSR_ERR_CNT, tmp);
      check_cond(we === 2'b10 && rerr === 2'b10 && irq_ue && tmp[31:16] === 16'd2,
                 "core_wstrb_ue_no_write");
    end

    // 15. Phase 1.4: Host traffic must not starve the background scrubber
    begin : b_scrub_no_starve
      integer cyc, rds, max_stall, cur_stall, wait_c, data_bad;
      reg [31:0] pass_after;
      reg [3:0]  exp_addr;
      csr_wr(CSR_INJ_CTRL, 32'd0);
      for (i = 0; i < DEPTH; i = i + 1) begin
        mem_wr(i[3:0], 32'h5A00_0000 | i[31:0]);
      end
      csr_wr(CSR_SCRUB_INTERVAL, 32'd4);
      csr_wr(CSR_CTRL, 32'h0000_003B); // clr alerts+counters, scrub_once=1 (addr->0), scrub_en=1, demand_scrub_en=1
      rds = 0;
      max_stall = 0;
      cur_stall = 0;
      data_bad = 0;
      exp_addr = 4'd0;
      @(negedge clk);
      req_valid  = 1'b1;
      req_is_csr = 1'b0;
      req_we     = 1'b0;
      req_wstrb  = 4'hF;
      req_addr   = 4'd0;
      for (cyc = 0; cyc < 3000; cyc = cyc + 1) begin
        if (rsp_valid && (rsp_err !== 2'b00 || rsp_rdata !== (32'h5A00_0000 | {28'd0, exp_addr}))) begin
          data_bad = data_bad + 1;
        end
        if (req_ready) begin
          exp_addr = req_addr;
          rds = rds + 1;
          if (cur_stall > max_stall) max_stall = cur_stall;
          cur_stall = 0;
        end else begin
          cur_stall = cur_stall + 1;
        end
        @(posedge clk);
        @(negedge clk);
        if (cur_stall == 0) req_addr = rds[3:0];
      end
      req_valid = 1'b0;
      wait_c = 0;
      while (!req_ready && wait_c < 20) begin @(negedge clk); wait_c = wait_c + 1; end
      csr_rd(CSR_SCRUB_CNT, rval);
      pass_after = rval[31:16];
      csr_wr(CSR_CTRL, 32'h0000_0002); // disable bg scrub
      $display("INFO: scrub_no_starve reads=%0d scrub_passes=%0d max_stall=%0d data_bad=%0d",
               rds, pass_after, max_stall, data_bad);
      check_cond(pass_after >= 32'd1 && max_stall <= 3 && data_bad == 0,
                 "scrub_not_starved_by_host_reads");
    end

    // 16. Phase 1.5: CTRL[31] command-only writes must preserve config fields
    begin : b_ctrl_cmd_only
      reg [31:0] ctrl_rb, st_rb, ec_rb;
      reg [1:0]  bg_seen;
      integer    wc;
      csr_wr(CSR_INJ_CTRL, 32'd0);
      mem_wr(4'd0, 32'h1234_5678);
      // Enable scrub_en=1, demand_scrub_en=1, mbist_bg_sel=2'b10 (0x0103)
      csr_wr(CSR_SCRUB_INTERVAL, 32'd16);
      csr_wr(CSR_CTRL, 32'h0000_0133); // clr + bg=2 + demand_scrub=1 + scrub_en=1
      csr_rd(CSR_CTRL, ctrl_rb);
      check_cond(ctrl_rb === 32'h0000_0103, "ctrl_cfg_set_before_cmd_only");

      // Generate a CE alert so we confirm clr_alerts still executes under CTRL[31]
      arm_inj(2'b10, 1'b1, 4'd0, 39'd1 << 2, 6'd0, 1'b0);
      mem_rd(4'd0, rval, rerr);
      csr_wr(CSR_CTRL, 32'h8000_0020); // CTRL[31] | clr_alerts
      csr_rd(CSR_CTRL, ctrl_rb);
      csr_rd(CSR_STATUS, st_rb);
      csr_rd(CSR_ERR_CNT, ec_rb);
      check_cond(ctrl_rb === 32'h0000_0103 && st_rb[4] === 1'b0 && ec_rb[15:0] === 16'd1,
                 "ctrl_cmd_only_clr_alerts_ok");

      // Start MBIST via CTRL[31] | mbist_start; must keep cfg and use bg_sel_q (2'b10)
      csr_wr(CSR_CTRL, 32'h8000_0004);
      wc = 0;
      while (!mbist_busy && wc < 10) begin @(posedge clk); wc = wc + 1; end
      bg_seen = u_dut.u_ctrl.u_mbist.bg_sel_q;
      wait (mbist_done && !mbist_busy);
      repeat (2) @(posedge clk);
      csr_rd(CSR_CTRL, ctrl_rb);
      check_cond(ctrl_rb === 32'h0000_0103 && bg_seen === 2'b10 && !mbist_fail,
                 "ctrl_cmd_only_mbist_keeps_bg");

      // Clear counters via CTRL[31] | clr_counters
      csr_wr(CSR_CTRL, 32'h8000_0010);
      csr_rd(CSR_CTRL, ctrl_rb);
      csr_rd(CSR_ERR_CNT, ec_rb);
      check_cond(ctrl_rb === 32'h0000_0103 && ec_rb === 32'd0,
                 "ctrl_cmd_only_clr_cnt_keeps_cfg");

      // Legacy write with CTRL[31]==0 still overwrites config fields
      csr_wr(CSR_CTRL, 32'h0000_0002);
      csr_rd(CSR_CTRL, ctrl_rb);
      check_cond(ctrl_rb === 32'h0000_0002, "ctrl_legacy_write_updates_cfg");
    end

    // 17. Phase 1.2 (v2): Overlapping MBIST start rejection, seq tracking & cycle split
    begin : b_mbist_overlap
      reg [31:0] st0, st1, st2, mcyc, icyc, ver_ext, ctrl_rb;
      reg [1:0]  oerr;
      reg [3:0]  seq0, seq1, seq2;
      integer    wc;

      req_csr_bank = 1'b1;
      bus_txn(1'b1, 1'b0, 4'hF, 32'd0, ver_ext, oerr);
      req_csr_bank = 1'b0;
      check_cond(ver_ext === 32'h4D53_0200 && oerr === 2'b00, "csr_version_ext_v2");

      csr_rd(CSR_STATUS, st0);
      seq0 = st0[23:20];
      // Start MBIST with bg=1
      csr_wr(CSR_CTRL, 32'h0000_00B6); // clr + bg=1 + mbist_start
      wc = 0;
      while (!mbist_busy && wc < 10) begin @(posedge clk); wc = wc + 1; end

      // Overlapping start with bg=2 and clr_alerts MUST be rejected (rsp_err=2'b10)
      bus_txn(1'b1, 1'b1, CSR_CTRL, 32'h0000_0136, st1, oerr);
      check_cond(oerr === 2'b10, "mbist_overlap_rsp_err");

      csr_rd(CSR_STATUS, st1);
      csr_rd(CSR_CTRL, ctrl_rb);
      seq1 = st1[23:20];
      check_cond(st1[16] === 1'b1 && seq1 === (seq0 + 4'd1) && ctrl_rb[8:7] === 2'b01,
                 "mbist_overlap_rej_no_clobber");

      // Original bg=1 run completes with exact March/init cycle split & bg_last_done==1
      wait (mbist_done && !mbist_busy);
      repeat (2) @(posedge clk);
      csr_rd(CSR_STATUS, st2);
      req_csr_bank = 1'b1;
      bus_txn(1'b1, 1'b0, 4'h6, 32'd0, mcyc, oerr);
      bus_txn(1'b1, 1'b0, 4'h7, 32'd0, icyc, oerr);
      req_csr_bank = 1'b0;
      check_cond(st2[19:17] === 3'd1 && !mbist_fail && mcyc === 32'd240 && icyc === 32'd16,
                 "mbist_bg_done_and_cyc_split");

      // Immediate restart with bg=2 succeeds, clears rej flag, increments seq
      csr_wr(CSR_CTRL, 32'h0000_0136);
      wait (mbist_busy);
      wait (mbist_done && !mbist_busy);
      repeat (2) @(posedge clk);
      csr_rd(CSR_STATUS, st2);
      seq2 = st2[23:20];
      check_cond(st2[16] === 1'b0 && seq2 === (seq1 + 4'd1) && st2[19:17] === 3'd2,
                 "mbist_restart_seq_and_bg2");
    end

    // 18. Phase 3: 7-background March C- sweep & single bg=6 via bank 1 CSRs
    begin : b_mbist_7bg
      reg [31:0] st_ext, mcyc, icyc;
      reg [1:0]  oerr;
      csr_wr(CSR_INJ_CTRL, 32'd0);
      // Enable all_bg_en (bit 3) via bank-1 CSR_MBIST_CTRL_EXT (0x14)
      req_csr_bank = 1'b1;
      bus_txn(1'b1, 1'b1, 4'h4, 32'h0000_0008, st_ext, oerr);
      req_csr_bank = 1'b0;
      csr_wr(CSR_CTRL, 32'h8000_0034); // cmd_only | clr | mbist_start
      wait (mbist_busy);
      wait (mbist_done && !mbist_busy);
      repeat (2) @(posedge clk);
      req_csr_bank = 1'b1;
      bus_txn(1'b1, 1'b0, 4'h5, 32'd0, st_ext, oerr);
      bus_txn(1'b1, 1'b0, 4'h6, 32'd0, mcyc, oerr);
      bus_txn(1'b1, 1'b0, 4'h7, 32'd0, icyc, oerr);
      req_csr_bank = 1'b0;
      check_cond(!mbist_fail && st_ext[6] === 1'b1 && st_ext[18:12] === 7'd0 &&
                 mcyc === 32'd1680 && icyc === 32'd16,
                 "mbist_7bg_sweep_clean_cycles");

      // Single bg=6 run via CTRL[31] preserves bg_sel=6
      req_csr_bank = 1'b1;
      bus_txn(1'b1, 1'b1, 4'h4, 32'h0000_0006, st_ext, oerr); // single bg=6, all_bg_en=0
      req_csr_bank = 1'b0;
      csr_wr(CSR_CTRL, 32'h8000_0034);
      wait (mbist_busy);
      wait (mbist_done && !mbist_busy);
      repeat (2) @(posedge clk);
      req_csr_bank = 1'b1;
      bus_txn(1'b1, 1'b0, 4'h5, 32'd0, st_ext, oerr);
      req_csr_bank = 1'b0;
      check_cond(!mbist_fail && st_ext[5:3] === 3'd6 && st_ext[6] === 1'b0,
                 "mbist_single_bg6_via_cmd_only");
    end

    // 19. Phase 5: Scrubber priority, adaptive interval, repeat-err, CE threshold & IRQ mask
    begin : b_scrub_v2
      reg [31:0] dmax, sstat, strk, ctrl_v;
      reg [1:0]  oerr;
      // defer_max recorded from Test 15 continuous-read starvation run
      req_csr_bank = 1'b1;
      bus_txn(1'b1, 1'b0, 4'hD, 32'd0, dmax, oerr); // CSR_SCRUB_DEFER_MAX
      req_csr_bank = 1'b0;
      check_cond(dmax >= 32'd64, "scrub_defer_max_recorded_64");

      // Configure adaptive_en=1, min=4, ce_thresh=2, scrub_high_prio=0
      csr_wr(CSR_SCRUB_INTERVAL, 32'd16);
      csr_wr(CSR_CTRL, 32'h0000_0032); // clr alerts+cnt, demand_scrub=1, scrub_en=0
      req_csr_bank = 1'b1;
      bus_txn(1'b1, 1'b1, 4'h8, 32'h0402_0002, ctrl_v, oerr); // min=4, adaptive=1, thresh=2
      bus_txn(1'b1, 1'b1, 4'hB, 32'h0000_0009, ctrl_v, oerr); // mask_ce=1, mask_bisr_unrep=1
      req_csr_bank = 1'b0;

      // Two repeated CE hits on word 6 -> repeat_err_flag=1, ce_thresh_hit=1, irq_ce still 1 (thresh unmasked)
      mem_wr(4'd6, 32'h2244_6688);
      arm_inj(2'b01, 1'b1, 4'd6, 39'd1 << 4, 6'd0, 1'b0);
      mem_wr(4'd6, 32'h2244_6688);
      mem_rd(4'd6, rval, rerr); // CE #1 (demand scrub heals, adaptive halves 16->8)
      repeat (2) @(posedge clk);
      arm_inj(2'b01, 1'b1, 4'd6, 39'd1 << 5, 6'd0, 1'b0);
      mem_wr(4'd6, 32'h2244_6688);
      mem_rd(4'd6, rval, rerr); // CE #2 (repeat_err_cnt=2, repeat_err_flag=1, ce_thresh_hit=1)
      repeat (2) @(posedge clk);
      req_csr_bank = 1'b1;
      bus_txn(1'b1, 1'b0, 4'h9, 32'd0, sstat, oerr); // CSR_SCRUB_STAT_EXT
      bus_txn(1'b1, 1'b0, 4'hA, 32'd0, strk, oerr);  // CSR_SCRUB_ERR_TRACK
      req_csr_bank = 1'b0;
      check_cond(sstat[31:16] === 16'd4 && strk[15:0] === 16'd6 &&
                 strk[23:16] === 8'd2 && strk[24] === 1'b1 && strk[25] === 1'b1 &&
                 irq_ce === 1'b1,
                 "scrub_adaptive_repeat_thresh_ok");

      // Masking ce_thresh too (mask_ce=1, mask_ce_thresh=1) drops irq_ce to 0
      req_csr_bank = 1'b1;
      bus_txn(1'b1, 1'b1, 4'hB, 32'h0000_000D, ctrl_v, oerr);
      req_csr_bank = 1'b0;
      check_cond(irq_ce === 1'b0, "irq_mask_suppresses_ce_irq");

      // Clean full pass relaxes adaptive effective interval back upward (4 -> 8)
      csr_wr(CSR_CTRL, 32'h0000_0029); // clr_alerts, scrub_once=1, scrub_en=1, demand=0
      repeat (160) @(posedge clk);
      req_csr_bank = 1'b1;
      bus_txn(1'b1, 1'b0, 4'h9, 32'd0, sstat, oerr);
      req_csr_bank = 1'b0;
      check_cond(sstat[31:16] >= 16'd8, "scrub_adaptive_relaxes_on_clean");

      // Restore defaults
      req_csr_bank = 1'b1;
      bus_txn(1'b1, 1'b1, 4'h8, 32'd0, ctrl_v, oerr);
      bus_txn(1'b1, 1'b1, 4'hB, 32'h0000_0008, ctrl_v, oerr);
      req_csr_bank = 1'b0;
      csr_wr(CSR_CTRL, 32'h0000_0032);
    end

    $display("SUMMARY: memshield_sys passed=%0d failed=%0d", pass_cnt, fail_cnt);
    if (fail_cnt != 0) $fatal(1, "System testbench failed");
    $finish;
  end
endmodule
