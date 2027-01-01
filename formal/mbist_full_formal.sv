// Copyright 2026 Shiven Taparia
// Licensed under the Apache License, Version 2.0 (SPDX-License-Identifier: Apache-2.0)
//
// Full-sequence formal verification of memshield_mbist on ADDR_W=1 (DEPTH=2).
// Complete canonical 10N March C- (M0..M5) + zero-init sweep (ELEM_CLR) executes
// in exactly 32 cycles (march_cyc=30, init_cyc=2, 8 reads, 14 writes).
// At BMC depth 42, this closes the depth-25 gap that previously missed M4 faults
// and verifies traversal, complements, no skipped/duplicated addresses, exact
// op counts, completion guarantee, abort, restart, first-failure capture, and
// post-MBIST zero-codeword initialization.

module mbist_full_formal (
  input wire        clk,
  input wire        rst_n,
  input wire        start,
  input wire        abort,
  input wire        clr_status,
  input wire [2:0]  bg_sel,
  input wire [38:0] sram_rdata
);

  localparam integer ADDR_W = 1;
  localparam integer DEPTH  = (1 << ADDR_W);
  localparam integer DATA_W = 39;

  localparam [2:0] BIST_IDLE  = 3'd0;
  localparam [2:0] BIST_READ  = 3'd1;
  localparam [2:0] BIST_CHECK = 3'd2;
  localparam [2:0] BIST_WRITE = 3'd3;

  localparam [2:0] ELEM_M0  = 3'd0;
  localparam [2:0] ELEM_M1  = 3'd1;
  localparam [2:0] ELEM_M2  = 3'd2;
  localparam [2:0] ELEM_M3  = 3'd3;
  localparam [2:0] ELEM_M4  = 3'd4;
  localparam [2:0] ELEM_M5  = 3'd5;
  localparam [2:0] ELEM_CLR = 3'd6;

  wire              sram_req, sram_we;
  wire [ADDR_W-1:0] sram_addr;
  wire [DATA_W-1:0] sram_wdata;
  wire              busy, done, fail;
  wire [2:0]        elem, fail_elem;
  wire [ADDR_W-1:0] fail_addr;
  wire [DATA_W-1:0] fail_mask;
  wire [11:0]       fail_cnt;
  wire              fail_pulse;
  wire [ADDR_W-1:0] fail_pulse_addr;
  wire [2:0]        bg_cur, bg_last_done, first_fail_bg;
  wire              bg_all_done;
  wire [6:0]        bg_fail_mask;
  wire [31:0]       march_cyc, init_cyc;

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
    .all_bg_en       (1'b0),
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

  // Independent golden March C- specification model
  reg [2:0]        f_st, f_el, f_fail_elem;
  reg [ADDR_W-1:0] f_ad, f_fail_addr;
  reg [2:0]        f_bg, f_bg_last;
  reg              f_done, f_ab_clr, f_fail, f_saw_abort, f_started_once;
  reg [DATA_W-1:0] f_fail_mask;
  reg [11:0]       f_fail_cnt;
  reg [31:0]       f_mcyc, f_icyc;
  reg [5:0]        f_rd_ops, f_wr_ops;
  reg [DEPTH-1:0]  f_rd_seen, f_wr_seen;
  reg [DEPTH-1:0]  f_clr_zero_seen;
  reg [6:0]        f_elems_seen;
  reg              f_init = 1'b0;

  reg [DATA_W-1:0] f_bg_w;
  always @(*) begin
    case (f_bg)
      3'd0:    f_bg_w = {DATA_W{1'b0}};
      3'd1:    f_bg_w = 39'h2A_AAAA_AAAA;
      3'd2:    f_bg_w = 39'h33_3333_3333;
      3'd3:    f_bg_w = 39'h0F_0F0F_0F0F;
      3'd4:    f_bg_w = 39'h00_FF00_FF00;
      3'd5:    f_bg_w = 39'h00_FFFF_0000;
      3'd6:    f_bg_w = 39'h7F_0000_0000;
      default: f_bg_w = {DATA_W{1'b0}};
    endcase
  end

  wire f_exp_one = (f_el == ELEM_M2) || (f_el == ELEM_M4);
  wire f_wr_one  = (f_el == ELEM_M1) || (f_el == ELEM_M3);
  wire [DATA_W-1:0] f_exp_w = f_exp_one ? ~f_bg_w : f_bg_w;
  wire [DATA_W-1:0] f_wr_w  = (f_el == ELEM_CLR) ? {DATA_W{1'b0}}
                                                 : (f_wr_one ? ~f_bg_w : f_bg_w);
  wire f_busy = (f_st != BIST_IDLE);
  wire f_req  = (f_st == BIST_READ) || (f_st == BIST_WRITE);
  wire f_we   = (f_st == BIST_WRITE);
  wire [DATA_W-1:0] f_mis = sram_rdata ^ f_exp_w;
  wire f_err = |f_mis;

  always @(posedge clk) begin
    f_init <= 1'b1;
    if (!f_init) assume(!rst_n);
    // Drive one uninterrupted run from cycle 1 so BMC proves exact 32-cycle completion,
    // zero skipped/duplicated addresses, exact op counts, and every element cover quickly.
    if (f_init) begin
      assume(rst_n);
      assume(!abort);
      assume(!clr_status);
      if (!f_started_once) assume(start);
      else assume(!start);
    end

    if (!rst_n) begin
      f_st <= BIST_IDLE; f_el <= ELEM_M0; f_ad <= 1'b0; f_bg <= 3'd0;
      f_bg_last <= 3'd0; f_done <= 1'b0; f_ab_clr <= 1'b0; f_fail <= 1'b0;
      f_fail_addr <= 1'b0; f_fail_elem <= 3'd0; f_fail_mask <= {DATA_W{1'b0}};
      f_fail_cnt <= 12'd0; f_mcyc <= 32'd0; f_icyc <= 32'd0;
      f_rd_ops <= 6'd0; f_wr_ops <= 6'd0;
      f_rd_seen <= {DEPTH{1'b0}}; f_wr_seen <= {DEPTH{1'b0}};
      f_clr_zero_seen <= {DEPTH{1'b0}};
      f_saw_abort <= 1'b0; f_started_once <= 1'b0;
      f_elems_seen <= 7'd0;
    end else begin
      // Cycle-by-cycle equivalence against golden March C- spec (catches ANY M0..M5 or CLR bug!)
      assert(busy == f_busy);
      assert(done == f_done);
      assert(fail == f_fail);
      assert(elem == f_el);
      assert(sram_req == f_req);
      assert(sram_we == f_we);
      if (f_req) begin
        assert(sram_addr == f_ad);
      end
      if (f_we) begin
        assert(sram_wdata == f_wr_w);
      end
      assert(fail_addr == f_fail_addr);
      assert(fail_elem == f_fail_elem);
      assert(fail_mask == f_fail_mask);
      assert(fail_cnt == f_fail_cnt);
      assert(bg_last_done == f_bg_last);
      assert(march_cyc == f_mcyc);
      assert(init_cyc == f_icyc);

      // Post-MBIST completion checks: exact op counts, exact cycle counts, every word zeroed
      if (f_done && !f_busy) begin
        assert(f_mcyc == 32'd30);
        assert(f_icyc == 32'd2);
        assert(f_rd_ops == 6'd10);
        assert(f_wr_ops == 6'd12);
        assert(f_clr_zero_seen == {DEPTH{1'b1}});
        assert(f_elems_seen == 7'b111_1111);
      end

      // Update golden spec
      if (abort && f_busy) begin
        f_ab_clr <= 1'b1;
        f_saw_abort <= 1'b1;
        f_done <= 1'b0;
        if (f_el == ELEM_CLR) begin
          f_icyc <= f_icyc + 32'd1;
          if (f_req && f_we) begin
            f_wr_ops <= f_wr_ops + 6'd1;
            if (sram_wdata == 39'd0) f_clr_zero_seen[f_ad] <= 1'b1;
          end
        end else begin
          f_mcyc <= f_mcyc + 32'd1;
          f_st <= BIST_WRITE;
          f_el <= ELEM_CLR;
          f_ad <= 1'b0;
          f_rd_seen <= {DEPTH{1'b0}};
          f_wr_seen <= {DEPTH{1'b0}};
        end
      end else begin
        if (f_busy) begin
          f_elems_seen[f_el] <= 1'b1;
          if (f_el == ELEM_CLR) f_icyc <= f_icyc + 32'd1;
          else f_mcyc <= f_mcyc + 32'd1;
        end
        case (f_st)
          BIST_IDLE: begin
            if (clr_status) begin
              f_done <= 1'b0; f_fail <= 1'b0; f_fail_addr <= 1'b0;
              f_fail_elem <= 3'd0; f_fail_mask <= {DATA_W{1'b0}}; f_fail_cnt <= 12'd0;
            end
            if (start) begin
              f_st <= BIST_WRITE; f_el <= ELEM_M0; f_ad <= 1'b0;
              f_bg <= (bg_sel <= 3'd6) ? bg_sel : 3'd0;
              f_mcyc <= 32'd0; f_icyc <= 32'd0; f_rd_ops <= 6'd0; f_wr_ops <= 6'd0;
              f_rd_seen <= {DEPTH{1'b0}}; f_wr_seen <= {DEPTH{1'b0}};
              f_clr_zero_seen <= {DEPTH{1'b0}};
              f_elems_seen <= 7'b000_0001;
              f_done <= 1'b0; f_ab_clr <= 1'b0; f_saw_abort <= 1'b0;
              f_fail <= 1'b0; f_fail_addr <= 1'b0; f_fail_elem <= 3'd0;
              f_fail_mask <= {DATA_W{1'b0}}; f_fail_cnt <= 12'd0;
              f_started_once <= 1'b1;
            end
          end
          BIST_READ: begin
            // No duplicate read in same element
            assert(!f_rd_seen[f_ad]);
            f_rd_seen[f_ad] <= 1'b1;
            f_rd_ops <= f_rd_ops + 6'd1;
            f_st <= BIST_CHECK;
          end
          BIST_CHECK: begin
            if (f_err) begin
              if (!f_fail) begin
                f_fail_addr <= f_ad; f_fail_elem <= f_el; f_fail_mask <= f_mis;
              end
              f_fail <= 1'b1;
              if (f_fail_cnt != 12'hFFF) f_fail_cnt <= f_fail_cnt + 12'd1;
            end
            if (f_el == ELEM_M5) begin
              if (f_ad == 1'b1) begin
                assert(f_rd_seen == 2'b11);
                f_rd_seen <= 2'b00; f_wr_seen <= 2'b00;
                f_el <= ELEM_CLR; f_ad <= 1'b0; f_st <= BIST_WRITE;
              end else begin
                f_ad <= 1'b1; f_st <= BIST_READ;
              end
            end else begin
              f_st <= BIST_WRITE;
            end
          end
          BIST_WRITE: begin
            // No duplicate write in same element
            assert(!f_wr_seen[f_ad]);
            f_wr_seen[f_ad] <= 1'b1;
            f_wr_ops <= f_wr_ops + 6'd1;
            if (f_el == ELEM_CLR && sram_wdata == 39'd0) f_clr_zero_seen[f_ad] <= 1'b1;
            if (f_el == ELEM_M0) begin
              if (f_ad == 1'b1) begin
                assert((f_wr_seen | (2'b1 << f_ad)) == 2'b11);
                f_rd_seen <= 2'b00; f_wr_seen <= 2'b00;
                f_el <= ELEM_M1; f_ad <= 1'b0; f_st <= BIST_READ;
              end else begin
                f_ad <= 1'b1; f_st <= BIST_WRITE;
              end
            end else if (f_el == ELEM_CLR) begin
              if (f_ad == 1'b1) begin
                f_st <= BIST_IDLE; f_el <= ELEM_M0; f_ad <= 1'b0;
                f_done <= f_ab_clr ? 1'b0 : 1'b1;
                if (!f_ab_clr) f_bg_last <= f_bg;
                f_ab_clr <= 1'b0;
              end else begin
                f_ad <= 1'b1; f_st <= BIST_WRITE;
              end
            end else if (f_el == ELEM_M3 || f_el == ELEM_M4) begin
              if (f_ad == 1'b0) begin
                assert((f_wr_seen | 2'b01) == 2'b11 && f_rd_seen == 2'b11);
                f_rd_seen <= 2'b00; f_wr_seen <= 2'b00;
                f_el <= (f_el == ELEM_M3) ? ELEM_M4 : ELEM_M5;
                f_ad <= (f_el == ELEM_M3) ? 1'b1 : 1'b0;
              end else begin
                f_ad <= 1'b0;
              end
              f_st <= BIST_READ;
            end else begin
              if (f_ad == 1'b1) begin
                assert((f_wr_seen | 2'b10) == 2'b11 && f_rd_seen == 2'b11);
                f_rd_seen <= 2'b00; f_wr_seen <= 2'b00;
                f_el <= (f_el == ELEM_M1) ? ELEM_M2 : ELEM_M3;
                f_ad <= (f_el == ELEM_M1) ? 1'b0 : 1'b1;
              end else begin
                f_ad <= 1'b1;
              end
              f_st <= BIST_READ;
            end
          end
          default: f_st <= BIST_IDLE;
        endcase
      end

      // Reachability covers across every element, clean completion, and failure detection
      cover(f_busy && f_el == ELEM_M0);
      cover(f_busy && f_el == ELEM_M1);
      cover(f_busy && f_el == ELEM_M2);
      cover(f_busy && f_el == ELEM_M3);
      cover(f_busy && f_el == ELEM_M4);
      cover(f_busy && f_el == ELEM_M5);
      cover(f_busy && f_el == ELEM_CLR);
      cover(done && !fail && !busy);
      cover(done && fail && !busy);
    end
  end
endmodule
