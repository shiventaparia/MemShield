// Copyright 2026 Shiven Taparia
// Licensed under the Apache License, Version 2.0 (SPDX-License-Identifier: Apache-2.0)
//
// Formal harness for memshield_mbist verifying legal March C- state/element
// progression, exact raw 39-bit test patterns, and fail-counter saturation.

module mbist_formal (
  input wire        clk,
  input wire        rst_n,
  input wire        start,
  input wire        abort,
  input wire        clr_status,
  input wire [2:0]  bg_sel,
  input wire        all_bg_en,
  input wire [38:0] sram_rdata
);

  wire        sram_req, sram_we;
  wire [3:0]  sram_addr;
  wire [38:0] sram_wdata;
  wire        busy, done, fail;
  wire [2:0]  elem, fail_elem;
  wire [3:0]  fail_addr;
  wire [38:0] fail_mask;
  wire [11:0] fail_cnt;
  wire        fail_pulse;
  wire [3:0]  fail_pulse_addr;
  wire [2:0]  bg_cur, bg_last_done, first_fail_bg;
  wire        bg_all_done;
  wire [6:0]  bg_fail_mask;
  wire [31:0] march_cyc, init_cyc;

  memshield_mbist #(
    .ADDR_W (4),
    .DATA_W (39),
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
    .range_base      (4'd0),
    .range_last      (4'd15),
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

  reg [2:0]  f_bg_q = 3'd0;
  reg [38:0] f_bg_word;
  always @(*) begin
    case (f_bg_q)
      3'd0:    f_bg_word = 39'h00_0000_0000;
      3'd1:    f_bg_word = 39'h2A_AAAA_AAAA;
      3'd2:    f_bg_word = 39'h33_3333_3333;
      3'd3:    f_bg_word = 39'h0F_0F0F_0F0F;
      3'd4:    f_bg_word = 39'h00_FF00_FF00;
      3'd5:    f_bg_word = 39'h00_FFFF_0000;
      3'd6:    f_bg_word = 39'h7F_0000_0000;
      default: f_bg_word = 39'h00_0000_0000;
    endcase
  end

  reg f_past_valid = 1'b0;
  initial assume(!rst_n);

  always @(posedge clk) begin
    f_past_valid <= 1'b1;
    if (!f_past_valid) assume(!rst_n);
    if (!rst_n) f_bg_q <= 3'd0;
    else if (!busy && start) f_bg_q <= all_bg_en ? 3'd0 : ((bg_sel <= 3'd6) ? bg_sel : 3'd0);

    if (f_past_valid && $past(rst_n) && rst_n) begin
      // Element index is always a legal March C- element M0..M5 or ELEM_CLR (6)
      assert(elem <= 3'd6);

      // SRAM request only asserted when MBIST is busy
      if (!busy) assert(!sram_req);

      // Write patterns are strictly bg_word (M0, M2, M4), ~bg_word (M1, M3), or 0 (ELEM_CLR)
      if (sram_req && sram_we) begin
        if (elem == 3'd0 || elem == 3'd2 || elem == 3'd4) assert(sram_wdata == f_bg_word);
        if (elem == 3'd1 || elem == 3'd3)                 assert(sram_wdata == ~f_bg_word);
        if (elem == 3'd6)                                 assert(sram_wdata == 39'd0);
        // M5 is read-only
        assert(elem != 3'd5);
      end

      // Elements advance monotonically by 1 while busy, or wrap M5->M0 when all_bg_en advances bg
      if ($past(busy) && busy && !$past(abort)) begin
        assert((elem == $past(elem)) || (elem == ($past(elem) + 3'd1)) ||
               ($past(elem) == 3'd5 && elem == 3'd0 && $past(bg_cur) < 3'd6));
      end

      // Abort while busy enters ELEM_CLR zero-init sweep and keeps busy asserted
      if ($past(busy && abort)) begin
        assert(busy && elem == 3'd6);
      end

      // fail_cnt saturates at 12'hFFF (never wraps)
      if ($past(busy) && $past(fail_cnt) == 12'hFFF && !$past(start) && !$past(clr_status)) begin
        assert(fail_cnt == 12'hFFF);
      end

      // Sticky fail only clears on new start or explicit clr_status
      if ($past(fail) && !$past(start) && !$past(clr_status)) begin
        assert(fail);
      end
    end
  end

endmodule
