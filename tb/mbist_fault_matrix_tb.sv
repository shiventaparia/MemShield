// Copyright 2026 Shiven Taparia
// Licensed under the Apache License, Version 2.0 (SPDX-License-Identifier: Apache-2.0)
//
// Quantitative fault-coverage matrix testbench comparing 1-BG (bg0), 4-BG (bg0..3),
// and 7-BG (bg0..6) March C- across 11 fault classes, including ALL C(39,2)=741
// unordered intra-word bit pairs for CFid1. Emits machine-parseable FMX lines.

`timescale 1ns/1ps

module mbist_fault_matrix_tb;
  localparam integer ADDR_W = 3; // 8 words -> fast exhaustive campaign
  localparam integer DATA_W = 39;

  reg              clk = 1'b0;
  reg              rst_n = 1'b0;
  reg              start = 1'b0;
  reg              abort = 1'b0;
  reg              clr_status = 1'b0;
  reg  [2:0]       bg_sel = 3'd0;
  reg              all_bg_en = 1'b0;

  wire             sram_req, sram_we;
  wire [ADDR_W-1:0] sram_addr;
  wire [DATA_W-1:0] sram_wdata, sram_rdata;
  wire             busy, done, fail;
  wire [2:0]       elem, fail_elem;
  wire [ADDR_W-1:0] fail_addr;
  wire [DATA_W-1:0] fail_mask;
  wire [11:0]      fail_cnt;
  wire             fail_pulse;
  wire [ADDR_W-1:0] fail_pulse_addr;
  wire [2:0]       bg_cur, bg_last_done, first_fail_bg;
  wire             bg_all_done;
  wire [6:0]       bg_fail_mask;
  wire [31:0]      march_cyc, init_cyc;

  reg  [3:0]       fault_mode = 4'd0;
  reg  [ADDR_W-1:0] fault_addr = 3'd0;
  reg  [5:0]       fault_bit = 6'd0;
  reg  [ADDR_W-1:0] agg_addr = 3'd0;
  reg  [5:0]       agg_bit = 6'd0;
  reg              agg_on_fall = 1'b0;

  always #1 clk = ~clk;

  memshield_mbist #(
    .ADDR_W (ADDR_W),
    .DATA_W (DATA_W),
    .NUM_BG (7)
  ) u_dut (
    .clk             (clk),
    .rst_n           (rst_n),
    .start           (start),
    .abort           (abort),
    .clr_status      (clr_status),
    .bg_sel          (bg_sel),
    .all_bg_en       (all_bg_en),
    .range_en        (1'b0),
    .range_base      ({ADDR_W{1'b0}}),
    .range_last      ({ADDR_W{1'b1}}),
    .sram_req        (sram_req),
    .sram_we         (sram_we),
    .sram_addr       (sram_addr),
    .sram_wdata      (sram_wdata),
    .sram_rdata      (sram_rdata),
    .busy            (busy),
    .done            (done),
    .fail            (fail),
    .elem            (elem),
    .fail_addr       (fail_addr),
    .fail_elem       (fail_elem),
    .fail_mask       (fail_mask),
    .fail_cnt        (fail_cnt),
    .fail_pulse      (fail_pulse),
    .fail_pulse_addr (fail_pulse_addr),
    .bg_cur          (bg_cur),
    .bg_last_done    (bg_last_done),
    .bg_all_done     (bg_all_done),
    .bg_fail_mask    (bg_fail_mask),
    .first_fail_bg   (first_fail_bg),
    .march_cyc       (march_cyc),
    .init_cyc        (init_cyc)
  );

  sram_fault_model #(
    .ADDR_W (ADDR_W),
    .DATA_W (DATA_W)
  ) u_sram (
    .clk         (clk),
    .rst_n       (rst_n),
    .req         (sram_req),
    .we          (sram_we),
    .addr        (sram_addr),
    .wdata       (sram_wdata),
    .rdata       (sram_rdata),
    .fault_mode  (fault_mode),
    .fault_addr  (fault_addr),
    .fault_bit   (fault_bit),
    .agg_addr    (agg_addr),
    .agg_bit     (agg_bit),
    .agg_on_fall (agg_on_fall)
  );

  task run_7bg(
    input [3:0] mode,
    input [2:0] faddr,
    input [5:0] fbit,
    input [2:0] aaddr,
    input [5:0] abit,
    input       afall,
    output [6:0] mask_out,
    output [31:0] mcyc_out,
    output [31:0] icyc_out
  );
    integer wc;
    begin
      fault_mode  = mode;
      fault_addr  = faddr;
      fault_bit   = fbit;
      agg_addr    = aaddr;
      agg_bit     = abit;
      agg_on_fall = afall;
      all_bg_en   = 1'b1;
      bg_sel      = 3'd0;
      rst_n       = 1'b0;
      start       = 1'b0;
      @(posedge clk); @(posedge clk);
      rst_n       = 1'b1;
      @(posedge clk);
      start       = 1'b1;
      @(posedge clk);
      start       = 1'b0;
      wc = 0;
      while (!done && wc < 2000) begin
        @(posedge clk);
        wc = wc + 1;
      end
      if (!done || !bg_all_done) $fatal(1, "7-BG sweep timeout mode=%0d", mode);
      mask_out = bg_fail_mask;
      mcyc_out = march_cyc;
      icyc_out = init_cyc;
    end
  endtask

  integer b, i, j;
  integer inj, d1, d4, d7;
  reg [6:0] fm;
  reg [31:0] mc, ic;

  task report_class(input [8*24-1:0] cls, input integer n_inj, input integer n_d1, input integer n_d4, input integer n_d7);
    $display("FMX %0s %0d %0d %0d %0d", cls, n_inj, n_d1, n_d4, n_d7);
  endtask

  initial begin
    // 0. Fault-free 7-BG baseline (must have 0 failures and exact cycle split)
    run_7bg(4'd0, 3'd0, 6'd0, 3'd0, 6'd0, 1'b0, fm, mc, ic);
    if (fm !== 7'd0 || mc !== 32'd840 || ic !== 32'd8) begin
      $display("FAIL: fault_free_7bg fm=%b march=%0d init=%0d", fm, mc, ic);
      $fatal(1, "7-BG baseline failed");
    end
    $display("PASS: fault_free_7bg march=%0d init=%0d", mc, ic);

    // 1. SAF0 (all 39 bits: 32 data + 7 ECC)
    inj = 0; d1 = 0; d4 = 0; d7 = 0;
    for (b = 0; b < 39; b = b + 1) begin
      run_7bg(4'd1, b[2:0], b[5:0], 3'd0, 6'd0, 1'b0, fm, mc, ic);
      inj = inj + 1; if (fm[0]) d1 = d1 + 1; if (|fm[3:0]) d4 = d4 + 1; if (|fm) d7 = d7 + 1;
    end
    report_class("SAF0_all39", inj, d1, d4, d7);

    // 2. SAF1 (all 39 bits)
    inj = 0; d1 = 0; d4 = 0; d7 = 0;
    for (b = 0; b < 39; b = b + 1) begin
      run_7bg(4'd2, b[2:0], b[5:0], 3'd0, 6'd0, 1'b0, fm, mc, ic);
      inj = inj + 1; if (fm[0]) d1 = d1 + 1; if (|fm[3:0]) d4 = d4 + 1; if (|fm) d7 = d7 + 1;
    end
    report_class("SAF1_all39", inj, d1, d4, d7);

    // 3. ECC parity-bit faults (SAF0/SAF1/TF_RISE/TF_FALL on bits 32..38 = 28 cases)
    inj = 0; d1 = 0; d4 = 0; d7 = 0;
    for (b = 32; b < 39; b = b + 1) begin
      for (i = 1; i <= 4; i = i + 1) begin
        run_7bg(i[3:0], b[2:0], b[5:0], 3'd0, 6'd0, 1'b0, fm, mc, ic);
        inj = inj + 1; if (fm[0]) d1 = d1 + 1; if (|fm[3:0]) d4 = d4 + 1; if (|fm) d7 = d7 + 1;
      end
    end
    report_class("ECC_parity_bits", inj, d1, d4, d7);

    // 4. TF_RISE (all 39 bits)
    inj = 0; d1 = 0; d4 = 0; d7 = 0;
    for (b = 0; b < 39; b = b + 1) begin
      run_7bg(4'd3, b[2:0], b[5:0], 3'd0, 6'd0, 1'b0, fm, mc, ic);
      inj = inj + 1; if (fm[0]) d1 = d1 + 1; if (|fm[3:0]) d4 = d4 + 1; if (|fm) d7 = d7 + 1;
    end
    report_class("TF_RISE_all39", inj, d1, d4, d7);

    // 5. TF_FALL (all 39 bits)
    inj = 0; d1 = 0; d4 = 0; d7 = 0;
    for (b = 0; b < 39; b = b + 1) begin
      run_7bg(4'd4, b[2:0], b[5:0], 3'd0, 6'd0, 1'b0, fm, mc, ic);
      inj = inj + 1; if (fm[0]) d1 = d1 + 1; if (|fm[3:0]) d4 = d4 + 1; if (|fm) d7 = d7 + 1;
    end
    report_class("TF_FALL_all39", inj, d1, d4, d7);

    // 6. AF_ALIAS (all distinct ordered pairs (i, j) among 8 words = 56 pairs)
    inj = 0; d1 = 0; d4 = 0; d7 = 0;
    for (i = 0; i < 8; i = i + 1) begin
      for (j = 0; j < 8; j = j + 1) begin
        if (i != j) begin
          run_7bg(4'd8, i[2:0], 6'd0, j[2:0], 6'd0, 1'b0, fm, mc, ic);
          inj = inj + 1; if (fm[0]) d1 = d1 + 1; if (|fm[3:0]) d4 = d4 + 1; if (|fm) d7 = d7 + 1;
        end
      end
    end
    report_class("AF_ALIAS_all56", inj, d1, d4, d7);

    // 7. CF_IN inter-word (sampled 16 cases across agg<vic, agg>vic, rise/fall, data/ECC)
    inj = 0; d1 = 0; d4 = 0; d7 = 0;
    for (i = 0; i < 4; i = i + 1) begin
      for (j = 0; j < 2; j = j + 1) begin
        run_7bg(4'd5, 3'd6, (i * 9), 3'd1, (i * 5 + 2), j[0], fm, mc, ic);
        inj = inj + 1; if (fm[0]) d1 = d1 + 1; if (|fm[3:0]) d4 = d4 + 1; if (|fm) d7 = d7 + 1;
        run_7bg(4'd5, 3'd1, (i * 8 + 3), 3'd6, (i * 7), j[0], fm, mc, ic);
        inj = inj + 1; if (fm[0]) d1 = d1 + 1; if (|fm[3:0]) d4 = d4 + 1; if (|fm) d7 = d7 + 1;
      end
    end
    report_class("CF_IN_inter_16", inj, d1, d4, d7);

    // 8. CF_ID inter-word (16 cases: ID0/ID1, agg<vic/agg>vic, rise/fall)
    inj = 0; d1 = 0; d4 = 0; d7 = 0;
    for (i = 0; i < 2; i = i + 1) begin
      for (j = 0; j < 2; j = j + 1) begin
        run_7bg(i ? 4'd7 : 4'd6, 3'd5, 6'd4, 3'd2, 6'd9, j[0], fm, mc, ic);
        inj = inj + 1; if (fm[0]) d1 = d1 + 1; if (|fm[3:0]) d4 = d4 + 1; if (|fm) d7 = d7 + 1;
        run_7bg(i ? 4'd7 : 4'd6, 3'd2, 6'd35, 3'd5, 6'd1, j[0], fm, mc, ic);
        inj = inj + 1; if (fm[0]) d1 = d1 + 1; if (|fm[3:0]) d4 = d4 + 1; if (|fm) d7 = d7 + 1;
        run_7bg(i ? 4'd7 : 4'd6, 3'd7, 6'd38, 3'd0, 6'd0, j[0], fm, mc, ic);
        inj = inj + 1; if (fm[0]) d1 = d1 + 1; if (|fm[3:0]) d4 = d4 + 1; if (|fm) d7 = d7 + 1;
        run_7bg(i ? 4'd7 : 4'd6, 3'd0, 6'd0, 3'd7, 6'd38, j[0], fm, mc, ic);
        inj = inj + 1; if (fm[0]) d1 = d1 + 1; if (|fm[3:0]) d4 = d4 + 1; if (|fm) d7 = d7 + 1;
      end
    end
    report_class("CF_ID_inter_16", inj, d1, d4, d7);

    // 9. CF_ID intra-word (EXHAUSTIVE over ALL C(39,2) = 741 distinct bit pairs!)
    inj = 0; d1 = 0; d4 = 0; d7 = 0;
    for (i = 0; i < 39; i = i + 1) begin
      for (j = i + 1; j < 39; j = j + 1) begin
        run_7bg(4'd7, 3'd3, j[5:0], 3'd3, i[5:0], 1'b0, fm, mc, ic);
        inj = inj + 1; if (fm[0]) d1 = d1 + 1; if (|fm[3:0]) d4 = d4 + 1; if (|fm) d7 = d7 + 1;
      end
    end
    report_class("CF_ID_intra_all741", inj, d1, d4, d7);

    // 10. CF_ST state coupling (inter-word + intra-word, 16 cases)
    inj = 0; d1 = 0; d4 = 0; d7 = 0;
    for (i = 0; i < 2; i = i + 1) begin
      for (j = 0; j < 2; j = j + 1) begin
        run_7bg(i ? 4'd10 : 4'd9, 3'd5, 6'd3, 3'd2, 6'd7, j[0], fm, mc, ic);
        inj = inj + 1; if (fm[0]) d1 = d1 + 1; if (|fm[3:0]) d4 = d4 + 1; if (|fm) d7 = d7 + 1;
        run_7bg(i ? 4'd10 : 4'd9, 3'd2, 6'd15, 3'd5, 6'd33, j[0], fm, mc, ic);
        inj = inj + 1; if (fm[0]) d1 = d1 + 1; if (|fm[3:0]) d4 = d4 + 1; if (|fm) d7 = d7 + 1;
        run_7bg(i ? 4'd10 : 4'd9, 3'd4, 6'd1, 3'd4, 6'd0, j[0], fm, mc, ic);
        inj = inj + 1; if (fm[0]) d1 = d1 + 1; if (|fm[3:0]) d4 = d4 + 1; if (|fm) d7 = d7 + 1;
        run_7bg(i ? 4'd10 : 4'd9, 3'd4, 6'd32, 3'd4, 6'd0, j[0], fm, mc, ic);
        inj = inj + 1; if (fm[0]) d1 = d1 + 1; if (|fm[3:0]) d4 = d4 + 1; if (|fm) d7 = d7 + 1;
      end
    end
    report_class("CF_ST_16", inj, d1, d4, d7);

    // 11. RD_DISTURB (inter-word agg<vic, agg>vic, and intra-word, 8 cases)
    inj = 0; d1 = 0; d4 = 0; d7 = 0;
    run_7bg(4'd11, 3'd6, 6'd4,  3'd1, 6'd0,  1'b0, fm, mc, ic); inj=inj+1; if(fm[0])d1=d1+1; if(|fm[3:0])d4=d4+1; if(|fm)d7=d7+1;
    run_7bg(4'd11, 3'd1, 6'd18, 3'd6, 6'd0,  1'b0, fm, mc, ic); inj=inj+1; if(fm[0])d1=d1+1; if(|fm[3:0])d4=d4+1; if(|fm)d7=d7+1;
    run_7bg(4'd11, 3'd3, 6'd36, 3'd2, 6'd0,  1'b0, fm, mc, ic); inj=inj+1; if(fm[0])d1=d1+1; if(|fm[3:0])d4=d4+1; if(|fm)d7=d7+1;
    run_7bg(4'd11, 3'd3, 6'd1,  3'd3, 6'd0,  1'b0, fm, mc, ic); inj=inj+1; if(fm[0])d1=d1+1; if(|fm[3:0])d4=d4+1; if(|fm)d7=d7+1;
    run_7bg(4'd11, 3'd0, 6'd38, 3'd7, 6'd0,  1'b0, fm, mc, ic); inj=inj+1; if(fm[0])d1=d1+1; if(|fm[3:0])d4=d4+1; if(|fm)d7=d7+1;
    run_7bg(4'd11, 3'd7, 6'd0,  3'd0, 6'd0,  1'b0, fm, mc, ic); inj=inj+1; if(fm[0])d1=d1+1; if(|fm[3:0])d4=d4+1; if(|fm)d7=d7+1;
    run_7bg(4'd11, 3'd4, 6'd33, 3'd4, 6'd10, 1'b0, fm, mc, ic); inj=inj+1; if(fm[0])d1=d1+1; if(|fm[3:0])d4=d4+1; if(|fm)d7=d7+1;
    run_7bg(4'd11, 3'd5, 6'd20, 3'd5, 6'd3,  1'b0, fm, mc, ic); inj=inj+1; if(fm[0])d1=d1+1; if(|fm[3:0])d4=d4+1; if(|fm)d7=d7+1;
    report_class("RD_DISTURB_8", inj, d1, d4, d7);

    // 12. MULTI simultaneous faults (8 cases: same word + different words, data + ECC)
    inj = 0; d1 = 0; d4 = 0; d7 = 0;
    run_7bg(4'd12, 3'd2, 6'd0,  3'd2, 6'd1,  1'b0, fm, mc, ic); inj=inj+1; if(fm[0])d1=d1+1; if(|fm[3:0])d4=d4+1; if(|fm)d7=d7+1;
    run_7bg(4'd12, 3'd2, 6'd5,  3'd2, 6'd35, 1'b0, fm, mc, ic); inj=inj+1; if(fm[0])d1=d1+1; if(|fm[3:0])d4=d4+1; if(|fm)d7=d7+1;
    run_7bg(4'd12, 3'd0, 6'd38, 3'd7, 6'd0,  1'b0, fm, mc, ic); inj=inj+1; if(fm[0])d1=d1+1; if(|fm[3:0])d4=d4+1; if(|fm)d7=d7+1;
    run_7bg(4'd12, 3'd3, 6'd12, 3'd4, 6'd12, 1'b0, fm, mc, ic); inj=inj+1; if(fm[0])d1=d1+1; if(|fm[3:0])d4=d4+1; if(|fm)d7=d7+1;
    run_7bg(4'd12, 3'd5, 6'd31, 3'd6, 6'd32, 1'b0, fm, mc, ic); inj=inj+1; if(fm[0])d1=d1+1; if(|fm[3:0])d4=d4+1; if(|fm)d7=d7+1;
    run_7bg(4'd12, 3'd1, 6'd33, 3'd1, 6'd34, 1'b0, fm, mc, ic); inj=inj+1; if(fm[0])d1=d1+1; if(|fm[3:0])d4=d4+1; if(|fm)d7=d7+1;
    run_7bg(4'd12, 3'd6, 6'd7,  3'd6, 6'd37, 1'b0, fm, mc, ic); inj=inj+1; if(fm[0])d1=d1+1; if(|fm[3:0])d4=d4+1; if(|fm)d7=d7+1;
    run_7bg(4'd12, 3'd4, 6'd19, 3'd0, 6'd20, 1'b0, fm, mc, ic); inj=inj+1; if(fm[0])d1=d1+1; if(|fm[3:0])d4=d4+1; if(|fm)d7=d7+1;
    report_class("MULTI_simul_8", inj, d1, d4, d7);

    $display("SUMMARY: mbist_fault_matrix complete=12/12");
    $finish;
  end
endmodule
