// Copyright 2026 Shiven Taparia
// Licensed under the Apache License, Version 2.0 (SPDX-License-Identifier: Apache-2.0)
//
// chipflow-compatible self-checking testbench (runs on both RTL and routed
// gate-level netlist with min/typ/max SDF delays).
// Uses default parameters (ADDR_W=4) and half-cycle sampling so all assertions
// hold with real cell/interconnect delays. Prints exactly 8 PASS:/FAIL: lines.

`timescale 1ns/1ps

module memshield_chipflow_tb;
  reg         clk = 1'b0;
  reg         rst_n = 1'b0;
  reg         req_valid = 1'b0;
  wire        req_ready;
  reg         req_we = 1'b0;
  reg         req_is_csr = 1'b0;
  reg  [3:0]  req_addr = 4'd0;
  reg  [31:0] req_wdata = 32'd0;
  wire        rsp_valid;
  wire [31:0] rsp_rdata;
  wire [1:0]  rsp_err;
  wire        irq_ce;
  wire        irq_ue;
  wire        mbist_busy;
  wire        mbist_done;
  wire        mbist_fail;

  memshield_top dut (
    .clk        (clk),
    .rst_n      (rst_n),
    .req_valid  (req_valid),
    .req_ready  (req_ready),
    .req_we     (req_we),
    .req_is_csr (req_is_csr),
    .req_csr_bank (1'b0),
    .req_addr   (req_addr),
    .req_wdata  (req_wdata),
    .req_wstrb  (4'hF),
    .rsp_valid  (rsp_valid),
    .rsp_rdata  (rsp_rdata),
    .rsp_err    (rsp_err),
    .irq_ce     (irq_ce),
    .irq_ue     (irq_ue),
    .mbist_busy (mbist_busy),
    .mbist_done (mbist_done),
    .mbist_fail (mbist_fail)
  );

  // 20 ns clock period (matches chip.toml nominal period)
  always #10 clk = ~clk;

  reg [31:0] rval;
  reg [1:0]  rerr;
  reg [31:0] tmp;
  integer    wcyc;

  task check(input ok, input [8*32-1:0] name);
    begin
      if (ok) $display("PASS: %0s", name);
      else    $display("FAIL: %0s (rdata=%08h err=%b)", name, rsp_rdata, rsp_err);
    end
  endtask

  task txn(
    input         is_csr,
    input         we,
    input  [3:0]  addr,
    input  [31:0] wdata,
    output [31:0] o_data,
    output [1:0]  o_err
  );
    begin
      @(negedge clk);
      req_valid  = 1'b1;
      req_is_csr = is_csr;
      req_we     = we;
      req_addr   = addr;
      req_wdata  = wdata;
      wcyc = 0;
      while (!req_ready && wcyc < 32) begin
        @(negedge clk);
        wcyc = wcyc + 1;
      end
      @(posedge clk);
      @(negedge clk);
      req_valid = 1'b0;
      wcyc = 0;
      while (!rsp_valid && wcyc < 16) begin
        @(negedge clk);
        wcyc = wcyc + 1;
      end
      o_data = rsp_rdata;
      o_err  = rsp_err;
    end
  endtask

  initial begin
    repeat (4) @(posedge clk);
    @(negedge clk);
    check(req_ready === 1'b1 && !irq_ce && !irq_ue && !mbist_busy, "sync_reset_clean");

    rst_n = 1'b1;
    @(posedge clk);

    // 2. CSR version check
    txn(1'b1, 1'b0, 4'hD, 32'd0, rval, rerr);
    check(rval === 32'h4D53_0100 && rerr === 2'b00, "csr_version_read");

    // 3. Clean ECC write and read
    txn(1'b0, 1'b1, 4'h2, 32'hCAFE_1234, tmp, rerr);
    txn(1'b0, 1'b0, 4'h2, 32'd0, rval, rerr);
    check(rval === 32'hCAFE_1234 && rerr === 2'b00, "clean_ecc_rw");

    // 4. Single-bit write fault corrected and demand-scrubbed
    txn(1'b1, 1'b1, 4'h9, 32'h0000_0040, tmp, rerr); // mask bit 6
    txn(1'b1, 1'b1, 4'hA, 32'h0000_0000, tmp, rerr);
    txn(1'b1, 1'b1, 4'hB, 32'h0000_040D, tmp, rerr); // mode=01, match=1, arm=1, addr=4
    txn(1'b0, 1'b1, 4'h4, 32'hDEAD_BEEF, tmp, rerr);
    txn(1'b0, 1'b0, 4'h4, 32'd0, rval, rerr);
    check(rval === 32'hDEAD_BEEF && rerr === 2'b01 && irq_ce === 1'b1, "single_bit_corrected");

    // 5. Second read confirms demand scrub healed stored word
    @(posedge clk); @(posedge clk);
    txn(1'b0, 1'b0, 4'h4, 32'd0, rval, rerr);
    check(rval === 32'hDEAD_BEEF && rerr === 2'b00, "demand_scrub_healed");

    // 6. Double-bit fault detected as UE without silent write-back
    txn(1'b1, 1'b1, 4'h9, 32'h0000_0003, tmp, rerr); // bits 0 and 1
    txn(1'b1, 1'b1, 4'hA, 32'h0000_0000, tmp, rerr);
    txn(1'b1, 1'b1, 4'hB, 32'h0000_060D, tmp, rerr); // mode=01, match=1, arm=1, addr=6
    txn(1'b0, 1'b1, 4'h6, 32'h1234_5678, tmp, rerr);
    txn(1'b0, 1'b0, 4'h6, 32'd0, rval, rerr);
    check(rerr === 2'b10 && irq_ue === 1'b1, "double_bit_detected_ue");

    // 7. Clean March C- MBIST passes
    txn(1'b1, 1'b1, 4'h0, 32'h0000_0036, tmp, rerr); // clr + mbist_start
    wcyc = 0;
    while (!mbist_done && wcyc < 400) begin
      @(negedge clk);
      wcyc = wcyc + 1;
    end
    check(mbist_done === 1'b1 && mbist_fail === 1'b0, "march_c_minus_pass");

    // 8. Stuck-at fault on ECC bit 35 caught by March C-
    txn(1'b1, 1'b1, 4'hB, 32'h6300_090B, tmp, rerr); // sa_val=1, bit=35 (0x23), addr=9, arm=1, mode=11
    txn(1'b1, 1'b1, 4'h0, 32'h0000_0036, tmp, rerr); // mbist_start
    wcyc = 0;
    while (!mbist_done && wcyc < 400) begin
      @(negedge clk);
      wcyc = wcyc + 1;
    end
    check(mbist_done === 1'b1 && mbist_fail === 1'b1, "march_c_minus_catches_saf");

    $finish;
  end
endmodule
