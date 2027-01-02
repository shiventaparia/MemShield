// Copyright 2026 Shiven Taparia
// Licensed under the Apache License, Version 2.0 (SPDX-License-Identifier: Apache-2.0)
//
// March C- MBIST fault-detection testbench across modeled SRAM fault classes:
//   - Fault-free baseline (must PASS)
//   - SAF0 / SAF1 on data bit and ECC parity bit
//   - TF_RISE (0->1) / TF_FALL (1->0)
//   - CFin (inversion coupling: agg<victim and agg>victim, rise and fall)
//   - CFid0 / CFid1 (idempotent coupling: agg<victim and agg>victim)
//   - AF_ALIAS (address decoder aliasing)

`timescale 1ns/1ps

module mbist_faults_tb;
  localparam integer ADDR_W = 4;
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
  reg  [ADDR_W-1:0] fault_addr = 4'd0;
  reg  [5:0]       fault_bit = 6'd0;
  reg  [ADDR_W-1:0] agg_addr = 4'd0;
  reg  [5:0]       agg_bit = 6'd0;
  reg              agg_on_fall = 1'b0;

  always #5 clk = ~clk;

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

  integer cases_pass = 0;
  integer cases_fail = 0;
  integer cyc;

  task run_case(
    input [8*28-1:0] name,
    input [3:0]      mode,
    input [3:0]      faddr,
    input [5:0]      fbit,
    input [3:0]      aaddr,
    input [5:0]      abit,
    input            afall,
    input [1:0]      bg,
    input            expect_fail
  );
    begin
      fault_mode  = mode;
      fault_addr  = faddr;
      fault_bit   = fbit;
      agg_addr    = aaddr;
      agg_bit     = abit;
      agg_on_fall = afall;
      bg_sel      = {1'b0, bg};
      all_bg_en   = 1'b0;

      rst_n = 1'b0;
      start = 1'b0;
      @(posedge clk); @(posedge clk);
      rst_n = 1'b1;
      @(posedge clk);
      // Preload word 0 and fault_addr with non-zero to ensure M0 initializes memory
      start = 1'b1;
      @(posedge clk);
      start = 1'b0;

      cyc = 0;
      while (!done && cyc < 500) begin
        @(posedge clk);
        cyc = cyc + 1;
      end

      if (!done) begin
        $display("FAIL: %0s timeout", name);
        cases_fail = cases_fail + 1;
      end else if (fail !== expect_fail) begin
        $display("FAIL: %0s expected_fail=%b got fail=%b addr=%0d elem=%0d mask=%010h",
                 name, expect_fail, fail, fail_addr, fail_elem, fail_mask);
        cases_fail = cases_fail + 1;
      end else if (march_cyc !== 32'd240 || init_cyc !== 32'd16) begin
        $display("FAIL: %0s bad cycle split march=%0d init=%0d", name, march_cyc, init_cyc);
        cases_fail = cases_fail + 1;
      end else begin
        $display("PASS: %0s fail=%b cyc=%0d march=%0d init=%0d faddr=%0d felem=%0d fmask=%010h fcnt=%0d",
                 name, fail, cyc, march_cyc, init_cyc, fail_addr, fail_elem, fail_mask, fail_cnt);
        cases_pass = cases_pass + 1;
      end
    end
  endtask

  initial begin
    // Mode numbers match sram_fault_model; bg=2'b00 is canonical solid 0/1 March C-
    run_case("fault_free_baseline",     4'd0, 4'd0,  6'd0,  4'd0,  6'd0, 1'b0, 2'b00, 1'b0);
    run_case("saf0_data_bit5",          4'd1, 4'd3,  6'd5,  4'd0,  6'd0, 1'b0, 2'b00, 1'b1);
    run_case("saf1_ecc_bit38",          4'd2, 4'd15, 6'd38, 4'd0,  6'd0, 1'b0, 2'b00, 1'b1);
    run_case("saf0_addr0_bit0",         4'd1, 4'd0,  6'd0,  4'd0,  6'd0, 1'b0, 2'b00, 1'b1);
    run_case("saf1_data_bit31",         4'd2, 4'd7,  6'd31, 4'd0,  6'd0, 1'b0, 2'b00, 1'b1);
    run_case("tf_rise_bit12",           4'd3, 4'd5,  6'd12, 4'd0,  6'd0, 1'b0, 2'b00, 1'b1);
    run_case("tf_fall_ecc_bit33",       4'd4, 4'd9,  6'd33, 4'd0,  6'd0, 1'b0, 2'b00, 1'b1);
    run_case("cfin_rise_agglt_vic",     4'd5, 4'd10, 6'd4,  4'd2,  6'd4, 1'b0, 2'b00, 1'b1);
    run_case("cfin_rise_agggt_vic",     4'd5, 4'd2,  6'd17, 4'd12, 6'd1, 1'b0, 2'b00, 1'b1);
    run_case("cfin_fall_agglt_vic",     4'd5, 4'd11, 6'd35, 4'd4,  6'd0, 1'b1, 2'b00, 1'b1);
    run_case("cfin_fall_agggt_vic",     4'd5, 4'd3,  6'd8,  4'd14, 6'd2, 1'b1, 2'b00, 1'b1);
    run_case("cfid1_agglt_vic",         4'd7, 4'd9,  6'd20, 4'd1,  6'd7, 1'b0, 2'b00, 1'b1);
    run_case("cfid0_agggt_vic",         4'd6, 4'd1,  6'd22, 4'd13, 6'd3, 1'b1, 2'b00, 1'b1);
    // Word-oriented March C- limitation: same-word same-polarity CFid masked by solid bg=00,
    // caught immediately when complementary background bg=10 (39'h33_3333_3333) is selected.
    run_case("cfid1_sameword_bg0_mask", 4'd7, 4'd6,  6'd34, 4'd6,  6'd0, 1'b0, 2'b00, 1'b0);
    run_case("cfid1_sameword_bg2_hit",  4'd7, 4'd6,  6'd34, 4'd6,  6'd0, 1'b0, 2'b10, 1'b1);
    run_case("af_alias_2_to_9",         4'd8, 4'd2,  6'd0,  4'd9,  6'd0, 1'b0, 2'b00, 1'b1);
    run_case("af_alias_15_to_0",        4'd8, 4'd15, 6'd0,  4'd0,  6'd0, 1'b0, 2'b00, 1'b1);
    run_case("fault_free_bg1_alt",      4'd0, 4'd0,  6'd0,  4'd0,  6'd0, 1'b0, 2'b01, 1'b0);
    run_case("cfid1_adj_bg1_hit",       4'd7, 4'd6,  6'd1,  4'd6,  6'd0, 1'b0, 2'b01, 1'b1);

    // bg=6 separates data bits (0..31) from ECC check bits (32..38)
    fault_mode = 4'd7; fault_addr = 4'd6; fault_bit = 6'd35;
    agg_addr = 4'd6; agg_bit = 6'd0; agg_on_fall = 1'b0;
    bg_sel = 3'd6; all_bg_en = 1'b0;
    rst_n = 1'b0; start = 1'b0; @(posedge clk); @(posedge clk); rst_n = 1'b1; @(posedge clk);
    start = 1'b1; @(posedge clk); start = 1'b0;
    cyc = 0; while (!done && cyc < 500) begin @(posedge clk); cyc = cyc + 1; end
    if (done && fail && march_cyc === 32'd240 && init_cyc === 32'd16) begin
      $display("PASS: cfid1_data_ecc_bg6_hit fail=%b cyc=%0d march=%0d init=%0d", fail, cyc, march_cyc, init_cyc);
      cases_pass = cases_pass + 1;
    end else begin
      $display("FAIL: cfid1_data_ecc_bg6_hit done=%b fail=%b", done, fail);
      cases_fail = cases_fail + 1;
    end

    $display("SUMMARY: mbist_faults passed=%0d failed=%0d", cases_pass, cases_fail);
    if (cases_fail != 0) $fatal(1, "MBIST fault detection suite failed");
    $finish;
  end
endmodule
