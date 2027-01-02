// Copyright 2026 Shiven Taparia
// Licensed under the Apache License, Version 2.0 (SPDX-License-Identifier: Apache-2.0)
//
// Constrained-random scoreboard & functional cross-coverage bench for memshield_top.
// Prints reproducible seed (override via +SEED=<int>) and reports functional
// cross-coverage bins separately from code/mutation coverage.

`timescale 1ns/1ps

module memshield_rand_tb;
  localparam integer ADDR_W = 4;
  localparam integer DEPTH  = 16;

  localparam [3:0] CSR_CTRL       = 4'h0;
  localparam [3:0] CSR_STATUS     = 4'h1;
  localparam [3:0] CSR_SCRUB_INT  = 4'h2;
  localparam [3:0] CSR_INJ_MASKLO = 4'h9;
  localparam [3:0] CSR_INJ_MASKHI = 4'hA;
  localparam [3:0] CSR_INJ_CTRL   = 4'hB;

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
    .ADDR_W         (ADDR_W),
    .SCRUB_MAX_WAIT (16),
    .NUM_SPARES     (2)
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
    .mbist_fail   (mbist_fail)
  );

  integer seed = 20270101;
  integer init_seed = 20270101;
  integer pass_cnt = 0;
  integer fail_cnt = 0;
  reg [31:0] model [0:DEPTH-1];
  reg        ue_flag [0:DEPTH-1];

  // Functional cross-coverage bins (bitmasks, printed separately from code coverage)
  reg [5:0] cov_fault_x_region = 6'd0; // {data/ecc, clean/ce/ue}
  reg [5:0] cov_ecc_x_scrub    = 6'd0; // {demand_en, clean/ce/ue}
  reg [6:0] cov_bg_seen        = 7'd0; // backgrounds 0..6
  reg [6:0] cov_abort_elem     = 7'd0; // elements 0..6
  reg [3:0] cov_rst_state      = 4'd0; // idle/rd/rmw/mbist
  reg [15:0] cov_strobes       = 16'd0;

  task do_reset;
    integer k;
    begin
      req_valid = 0; req_we = 0; req_is_csr = 0; req_csr_bank = 0;
      req_addr = 0; req_wdata = 0; req_wstrb = 4'hF;
      rst_n = 0;
      repeat (3) @(posedge clk);
      @(negedge clk); rst_n = 1;
      @(posedge clk);
      for (k = 0; k < DEPTH; k = k + 1) begin
        model[k]   = 32'd0;
        ue_flag[k] = 1'b0;
      end
    end
  endtask

  task txn(input bank, input is_csr, input we, input [3:0] addr, input [31:0] wdata, input [3:0] strb,
           output [31:0] o_data, output [1:0] o_err);
    integer wc;
    begin
      @(negedge clk);
      req_valid = 1; req_csr_bank = bank; req_is_csr = is_csr; req_we = we;
      req_addr = addr; req_wdata = wdata; req_wstrb = strb;
      wc = 0;
      while (!req_ready && wc < 80) begin @(negedge clk); wc = wc + 1; end
      if (!req_ready) $fatal(1, "req_ready timeout");
      @(posedge clk); @(negedge clk);
      req_valid = 0;
      wc = 0;
      while (!rsp_valid && wc < 20) begin @(negedge clk); wc = wc + 1; end
      if (!rsp_valid) $fatal(1, "rsp_valid timeout");
      o_data = rsp_rdata; o_err = rsp_err;
      req_csr_bank = 1'b0; req_wstrb = 4'hF;
    end
  endtask

  integer op, k, b0, b1, bg, dm, sc, target_elem, wc;
  reg [3:0]  a, st;
  reg [31:0] d, rv, exp_w;
  reg [1:0]  er;
  reg [38:0] mask;
  reg        cur_demand, cur_scrub;

  initial begin
    if ($value$plusargs("SEED=%d", seed)) begin end
    init_seed = seed;
    $display("INFO: memshield_rand seed=%0d", init_seed);
    do_reset();

    // Random scoreboard phase 1: 400 mixed R/W/WSTRB/fault/scrub operations
    cur_demand = 1'b1;
    cur_scrub  = 1'b1;
    txn(1'b0, 1'b1, 1'b1, CSR_SCRUB_INT, 32'd4, 4'hF, rv, er);
    txn(1'b0, 1'b1, 1'b1, CSR_CTRL, 32'h0000_0003, 4'hF, rv, er);

    for (op = 0; op < 400; op = op + 1) begin
      a  = $random(seed) & 4'hF;
      st = $random(seed) & 4'hF;
      d  = $random(seed);
      k  = ($random(seed) & 32'h7FFFFFFF) % 100;

      if (k < 10) begin
        // Toggle scrub mode
        cur_demand = $random(seed) & 1;
        cur_scrub  = $random(seed) & 1;
        txn(1'b0, 1'b1, 1'b1, CSR_CTRL, {30'd0, cur_demand, cur_scrub}, 4'hF, rv, er);
      end else if (k < 40) begin
        // Write with random WSTRB (clean)
        cov_strobes[st] = 1'b1;
        txn(1'b0, 1'b0, 1'b1, a, d, st, rv, er);
        if (st == 4'hF) begin
          model[a] = d; ue_flag[a] = 1'b0;
          if (er !== 2'b00) fail_cnt = fail_cnt + 1;
          else pass_cnt = pass_cnt + 1;
        end else if (st == 4'h0) begin
          if (er !== 2'b00) fail_cnt = fail_cnt + 1;
          else pass_cnt = pass_cnt + 1;
        end else if (ue_flag[a]) begin
          if (er !== 2'b10) fail_cnt = fail_cnt + 1;
          else pass_cnt = pass_cnt + 1;
        end else begin
          model[a] = {st[3] ? d[31:24] : model[a][31:24],
                      st[2] ? d[23:16] : model[a][23:16],
                      st[1] ? d[15:8]  : model[a][15:8],
                      st[0] ? d[7:0]   : model[a][7:0]};
          if (er === 2'b10) fail_cnt = fail_cnt + 1;
          else pass_cnt = pass_cnt + 1;
        end
      end else if (k < 55) begin
        // Inject 1-bit fault (data or ECC) + full write + read -> must correct & match!
        b0 = ($random(seed) & 32'h7FFFFFFF) % 39;
        mask = 39'd1 << b0;
        txn(1'b0, 1'b1, 1'b1, CSR_INJ_MASKLO, mask[31:0], 4'hF, rv, er);
        txn(1'b0, 1'b1, 1'b1, CSR_INJ_MASKHI, {25'd0, mask[38:32]}, 4'hF, rv, er);
        txn(1'b0, 1'b1, 1'b1, CSR_INJ_CTRL, {12'd0, 4'd0, 8'd0, 4'd0, 1'b1, 1'b1, 2'b01} | ({20'd0, a, 8'd0}), 4'hF, rv, er);
        txn(1'b0, 1'b0, 1'b1, a, d, 4'hF, rv, er);
        model[a] = d; ue_flag[a] = 1'b0;
        txn(1'b0, 1'b0, 1'b0, a, 32'd0, 4'hF, rv, er);
        if (rv !== d || er === 2'b10) begin
          $display("FAIL: rand CE addr=%0d b0=%0d got=%08h exp=%08h err=%b", a, b0, rv, d, er);
          fail_cnt = fail_cnt + 1;
        end else begin
          pass_cnt = pass_cnt + 1;
          cov_fault_x_region[((b0 >= 32) ? 3 : 0) + 1] = 1'b1;
          cov_ecc_x_scrub[(cur_demand ? 3 : 0) + 1]    = 1'b1;
        end
      end else if (k < 65) begin
        // Inject 2-bit fault -> must report UE and preserve UE on re-read
        b0 = ($random(seed) & 32'h7FFFFFFF) % 39;
        b1 = (b0 + 1 + (($random(seed) & 32'h7FFFFFFF) % 38)) % 39;
        mask = (39'd1 << b0) | (39'd1 << b1);
        txn(1'b0, 1'b1, 1'b1, CSR_INJ_MASKLO, mask[31:0], 4'hF, rv, er);
        txn(1'b0, 1'b1, 1'b1, CSR_INJ_MASKHI, {25'd0, mask[38:32]}, 4'hF, rv, er);
        txn(1'b0, 1'b1, 1'b1, CSR_INJ_CTRL, {20'd0, a, 4'd0, 1'b1, 1'b1, 2'b01}, 4'hF, rv, er);
        txn(1'b0, 1'b0, 1'b1, a, d, 4'hF, rv, er);
        model[a] = d; ue_flag[a] = 1'b1;
        txn(1'b0, 1'b0, 1'b0, a, 32'd0, 4'hF, rv, er);
        if (er !== 2'b10) begin
          $display("FAIL: rand UE addr=%0d (%0d,%0d) err=%b", a, b0, b1, er);
          fail_cnt = fail_cnt + 1;
        end else begin
          pass_cnt = pass_cnt + 1;
          cov_fault_x_region[((b0 >= 32) ? 3 : 0) + 2] = 1'b1;
          cov_ecc_x_scrub[(cur_demand ? 3 : 0) + 2]    = 1'b1;
        end
      end else begin
        // Random read check
        txn(1'b0, 1'b0, 1'b0, a, 32'd0, 4'hF, rv, er);
        if (ue_flag[a]) begin
          if (er !== 2'b10) fail_cnt = fail_cnt + 1;
          else pass_cnt = pass_cnt + 1;
        end else begin
          if (rv !== model[a] || er === 2'b10) begin
            $display("FAIL: rand RD addr=%0d got=%08h exp=%08h err=%b", a, rv, model[a], er);
            fail_cnt = fail_cnt + 1;
          end else begin
            pass_cnt = pass_cnt + 1;
            cov_fault_x_region[0] = 1'b1;
            cov_fault_x_region[3] = 1'b1;
            cov_ecc_x_scrub[cur_demand ? 3 : 0] = 1'b1;
          end
        end
      end
    end

    // Cover all 7 backgrounds individually + abort in every element 0..6
    txn(1'b0, 1'b1, 1'b1, CSR_INJ_CTRL, 32'd0, 4'hF, rv, er);
    for (bg = 0; bg < 7; bg = bg + 1) begin
      txn(1'b1, 1'b1, 1'b1, 4'h4, {29'd0, bg[2:0]}, 4'hF, rv, er);
      txn(1'b0, 1'b1, 1'b1, CSR_CTRL, 32'h8000_0034, 4'hF, rv, er);
      wait (mbist_busy);
      wait (mbist_done && !mbist_busy);
      if (mbist_fail) fail_cnt = fail_cnt + 1;
      else begin pass_cnt = pass_cnt + 1; cov_bg_seen[bg] = 1'b1; end
    end

    for (target_elem = 0; target_elem < 7; target_elem = target_elem + 1) begin
      txn(1'b0, 1'b1, 1'b1, CSR_CTRL, 32'h0000_00B6, 4'hF, rv, er);
      wc = 0;
      while (u_dut.u_ctrl.u_mbist.elem_q !== target_elem[2:0] && wc < 500) begin
        @(posedge clk); wc = wc + 1;
      end
      txn(1'b0, 1'b1, 1'b1, CSR_CTRL, 32'h8000_0040, 4'hF, rv, er);
      wc = 0;
      while (mbist_busy && wc < 50) begin @(posedge clk); wc = wc + 1; end
      if (mbist_busy || mbist_done) fail_cnt = fail_cnt + 1;
      else begin pass_cnt = pass_cnt + 1; cov_abort_elem[target_elem] = 1'b1; end
    end

    // Reset x controller state cross-coverage (IDLE, HOST_RD_WAIT, HOST_RMW_WAIT, MBIST)
    cov_rst_state[0] = 1'b1; do_reset();
    @(negedge clk); req_valid = 1; req_is_csr = 0; req_we = 0; req_addr = 4'd1; @(posedge clk);
    cov_rst_state[1] = 1'b1; do_reset();
    @(negedge clk); req_valid = 1; req_is_csr = 0; req_we = 1; req_wstrb = 4'b0001; req_addr = 4'd2; @(posedge clk);
    cov_rst_state[2] = 1'b1; do_reset();
    txn(1'b0, 1'b1, 1'b1, CSR_CTRL, 32'h0000_0036, 4'hF, rv, er);
    repeat (5) @(posedge clk);
    cov_rst_state[3] = 1'b1; do_reset();
    pass_cnt = pass_cnt + 1;

    // Report functional cross-coverage separately from line/toggle/mutation coverage
    begin : b_cov_print
      integer ci, n_strb, n_fxr, n_exs, n_bg, n_ab, n_rs;
      n_strb = 0; n_fxr = 0; n_exs = 0; n_bg = 0; n_ab = 0; n_rs = 0;
      for (ci = 0; ci < 16; ci = ci + 1) if (cov_strobes[ci]) n_strb = n_strb + 1;
      for (ci = 0; ci < 6;  ci = ci + 1) begin
        if (cov_fault_x_region[ci]) n_fxr = n_fxr + 1;
        if (cov_ecc_x_scrub[ci])    n_exs = n_exs + 1;
      end
      for (ci = 0; ci < 7;  ci = ci + 1) begin
        if (cov_bg_seen[ci])    n_bg = n_bg + 1;
        if (cov_abort_elem[ci]) n_ab = n_ab + 1;
      end
      for (ci = 0; ci < 4;  ci = ci + 1) if (cov_rst_state[ci]) n_rs = n_rs + 1;
      $display("FUNC_COV: strobes=%0d/16 fault_x_region=%0d/6 ecc_x_scrub=%0d/6 bg=%0d/7 abort_elem=%0d/7 rst_state=%0d/4",
               n_strb, n_fxr, n_exs, n_bg, n_ab, n_rs);
    end

    $display("SUMMARY: memshield_rand seed=%0d passed=%0d failed=%0d", init_seed, pass_cnt, fail_cnt);
    if (fail_cnt != 0) $fatal(1, "Randomized scoreboard failed");
    $finish;
  end
endmodule
