// Copyright 2026 Shiven Taparia
// Licensed under the Apache License, Version 2.0 (SPDX-License-Identifier: Apache-2.0)
//
// March C- Memory BIST engine operating directly on full 39-bit codewords
// (32 data bits + 7 ECC check bits) so both data and parity bitcells are tested.
//
// Canonical March C- sequence (6 elements, 10N SRAM accesses):
//   M0: up   (w0)
//   M1: up   (r0, w1)
//   M2: up   (r1, w0)
//   M3: down (r0, w1)
//   M4: down (r1, w0)
//   M5: up   (r0)
//
// Targets a single-port SRAM with 1-cycle synchronous read latency.
// Leaves all words cleared to 39'h0 (valid SECDED(39,32) codeword for 32'h0).

module memshield_mbist #(
  parameter integer ADDR_W = 4,
  parameter integer DATA_W = 39,
  parameter integer NUM_BG = 7
) (
  input  wire              clk,
  input  wire              rst_n,
  input  wire              start,
  input  wire              abort,
  input  wire              clr_status,
  input  wire [2:0]        bg_sel,
  input  wire              all_bg_en,
  input  wire              range_en,
  input  wire [ADDR_W-1:0] range_base,
  input  wire [ADDR_W-1:0] range_last,

  // SRAM interface (active while busy == 1'b1)
  output wire              sram_req,
  output wire              sram_we,
  output wire [ADDR_W-1:0] sram_addr,
  output wire [DATA_W-1:0] sram_wdata,
  input  wire [DATA_W-1:0] sram_rdata,

  // Status & diagnostics
  output wire              busy,
  output wire              done,
  output wire              fail,
  output wire [2:0]        elem,
  output wire [ADDR_W-1:0] fail_addr,
  output wire [2:0]        fail_elem,
  output wire [DATA_W-1:0] fail_mask,
  output wire [11:0]       fail_cnt,
  output wire              fail_pulse,
  output wire [ADDR_W-1:0] fail_pulse_addr,
  output wire [2:0]        bg_cur,
  output wire [2:0]        bg_last_done,
  output wire              bg_all_done,
  output wire [6:0]        bg_fail_mask,
  output wire [2:0]        first_fail_bg,
  output wire [31:0]       march_cyc,
  output wire [31:0]       init_cyc
);

  localparam [ADDR_W-1:0] LAST_ADDR = {ADDR_W{1'b1}};
  localparam [ADDR_W-1:0] ZERO_ADDR = {ADDR_W{1'b0}};
  localparam [ADDR_W-1:0] ONE_ADDR  = {{(ADDR_W-1){1'b0}}, 1'b1};

  localparam [2:0] BIST_IDLE  = 3'd0;
  localparam [2:0] BIST_READ  = 3'd1;
  localparam [2:0] BIST_CHECK = 3'd2;
  localparam [2:0] BIST_WRITE = 3'd3;

  localparam [2:0] ELEM_M0  = 3'd0; // up   (w0)
  localparam [2:0] ELEM_M1  = 3'd1; // up   (r0, w1)
  localparam [2:0] ELEM_M2  = 3'd2; // up   (r1, w0)
  localparam [2:0] ELEM_M3  = 3'd3; // down (r0, w1)
  localparam [2:0] ELEM_M4  = 3'd4; // down (r1, w0)
  localparam [2:0] ELEM_M5  = 3'd5; // up   (r0)
  localparam [2:0] ELEM_CLR = 3'd6; // up   (w 39'h0) valid SECDED zero init

  reg [2:0]        state_q;
  reg [2:0]        elem_q;
  reg [ADDR_W-1:0] addr_q;
  reg              done_q;
  reg              abort_clr_q;
  reg              fail_q;
  reg [ADDR_W-1:0] fail_addr_q;
  reg [2:0]        fail_elem_q;
  reg [DATA_W-1:0] fail_mask_q;
  reg [11:0]       fail_cnt_q;

  localparam [2:0] LAST_BG = (NUM_BG > 7) ? 3'd6 : (NUM_BG[2:0] - 3'd1);

  reg [ADDR_W-1:0] min_addr_q;
  reg [ADDR_W-1:0] max_addr_q;
  reg [2:0]        bg_sel_q;
  reg              all_bg_q;
  reg [2:0]        bg_last_done_q;
  reg              bg_all_done_q;
  reg [6:0]        bg_fail_mask_q;
  reg [2:0]        first_fail_bg_q;
  reg [31:0]       march_cyc_q;
  reg [31:0]       init_cyc_q;

  // Parameterized 7-background generator for word-oriented March C-.
  // Backgrounds 0..3 preserve exact legacy bit patterns; 4..6 complete the
  // 1 + ceil(log2(39)) = 7 set that separates every bit pair (i, j) in 39 bits:
  //   0: solid 0                 4: (b>>3)&1    (0x00_FF00_FF00 for 39b)
  //   1: (b>>0)&1 (0x2A_AAAA_AAAA) 5: (b>>4)&1  (0x00_FFFF_0000 for 39b)
  //   2: ~((b>>1)&1) (0x33_3333_3333) 6: (b>>5)&1 (0x7F_0000_0000 for 39b)
  //   3: ~((b>>2)&1) (0x0F_0F0F_0F0F)
  reg [DATA_W-1:0] bg_word;
  integer bi;
  always @(*) begin
    for (bi = 0; bi < DATA_W; bi = bi + 1) begin
      case (bg_sel_q)
        3'd0:    bg_word[bi] = 1'b0;
        3'd1:    bg_word[bi] = bi[0];
        3'd2:    bg_word[bi] = ~bi[1];
        3'd3:    bg_word[bi] = ~bi[2];
        3'd4:    bg_word[bi] = bi[3];
        3'd5:    bg_word[bi] = bi[4];
        3'd6:    bg_word[bi] = bi[5];
        default: bg_word[bi] = 1'b0;
      endcase
    end
  end

  wire expect_one = (elem_q == ELEM_M2) || (elem_q == ELEM_M4);
  wire write_one  = (elem_q == ELEM_M1) || (elem_q == ELEM_M3);
  wire dir_down   = (elem_q == ELEM_M3) || (elem_q == ELEM_M4);

  wire [DATA_W-1:0] expect_word = expect_one ? ~bg_word : bg_word;
  wire [DATA_W-1:0] write_word  = (elem_q == ELEM_CLR) ? {DATA_W{1'b0}}
                                                       : (write_one ? ~bg_word : bg_word);
  wire [DATA_W-1:0] mismatch    = sram_rdata ^ expect_word;
  wire              has_err     = |mismatch;

  assign busy       = (state_q != BIST_IDLE);
  assign done       = done_q;
  assign fail       = fail_q;
  assign elem       = elem_q;
  assign fail_addr  = fail_addr_q;
  assign fail_elem  = fail_elem_q;
  assign fail_mask       = fail_mask_q;
  assign fail_cnt        = fail_cnt_q;
  assign fail_pulse      = (state_q == BIST_CHECK) && has_err;
  assign fail_pulse_addr = addr_q;
  assign bg_cur          = bg_sel_q;
  assign bg_last_done    = bg_last_done_q;
  assign bg_all_done     = bg_all_done_q;
  assign bg_fail_mask    = bg_fail_mask_q;
  assign first_fail_bg   = first_fail_bg_q;
  assign march_cyc       = march_cyc_q;
  assign init_cyc        = init_cyc_q;

  assign sram_req   = (state_q == BIST_READ) || (state_q == BIST_WRITE);
  assign sram_we    = (state_q == BIST_WRITE);
  assign sram_addr  = addr_q;
  assign sram_wdata = write_word;

  always @(posedge clk) begin
    if (!rst_n) begin
      state_q     <= BIST_IDLE;
      elem_q      <= ELEM_M0;
      addr_q      <= ZERO_ADDR;
      min_addr_q  <= ZERO_ADDR;
      max_addr_q  <= LAST_ADDR;
      bg_sel_q    <= 3'd0;
      all_bg_q        <= 1'b0;
      bg_last_done_q  <= 3'd0;
      bg_all_done_q   <= 1'b0;
      bg_fail_mask_q  <= 7'd0;
      first_fail_bg_q <= 3'd0;
      march_cyc_q     <= 32'd0;
      init_cyc_q      <= 32'd0;
      done_q      <= 1'b0;
      abort_clr_q <= 1'b0;
      fail_q      <= 1'b0;
      fail_addr_q <= ZERO_ADDR;
      fail_elem_q <= 3'd0;
      fail_mask_q <= {DATA_W{1'b0}};
      fail_cnt_q  <= 12'd0;
    end else if (abort && (state_q != BIST_IDLE)) begin
      // Run zero-init sweep before releasing busy so no test patterns survive abort.
      // Do not restart addr_q if already sweeping (prevents abort livelock).
      abort_clr_q <= 1'b1;
      done_q      <= 1'b0;
      if (elem_q == ELEM_CLR) begin
        if (init_cyc_q != 32'hFFFF_FFFF) init_cyc_q <= init_cyc_q + 32'd1;
      end else begin
        if (march_cyc_q != 32'hFFFF_FFFF) march_cyc_q <= march_cyc_q + 32'd1;
        state_q <= BIST_WRITE;
        elem_q  <= ELEM_CLR;
        addr_q  <= min_addr_q;
      end
    end else begin
      if (state_q != BIST_IDLE) begin
        if (elem_q == ELEM_CLR) begin
          if (init_cyc_q != 32'hFFFF_FFFF) init_cyc_q <= init_cyc_q + 32'd1;
        end else begin
          if (march_cyc_q != 32'hFFFF_FFFF) march_cyc_q <= march_cyc_q + 32'd1;
        end
      end
      case (state_q)
        BIST_IDLE: begin
          if (clr_status) begin
            done_q          <= 1'b0;
            bg_all_done_q   <= 1'b0;
            bg_fail_mask_q  <= 7'd0;
            first_fail_bg_q <= 3'd0;
            fail_q          <= 1'b0;
            fail_addr_q     <= ZERO_ADDR;
            fail_elem_q     <= 3'd0;
            fail_mask_q     <= {DATA_W{1'b0}};
            fail_cnt_q      <= 12'd0;
          end
          if (start) begin
            state_q         <= BIST_WRITE;
            elem_q          <= ELEM_M0;
            min_addr_q      <= range_en ? range_base : ZERO_ADDR;
            max_addr_q      <= range_en ? range_last : LAST_ADDR;
            addr_q          <= range_en ? range_base : ZERO_ADDR;
            bg_sel_q        <= all_bg_en ? 3'd0 : ((bg_sel <= LAST_BG) ? bg_sel : 3'd0);
            all_bg_q        <= all_bg_en;
            bg_all_done_q   <= 1'b0;
            bg_fail_mask_q  <= 7'd0;
            first_fail_bg_q <= 3'd0;
            march_cyc_q     <= 32'd0;
            init_cyc_q      <= 32'd0;
            done_q          <= 1'b0;
            abort_clr_q <= 1'b0;
            fail_q      <= 1'b0;
            fail_addr_q <= ZERO_ADDR;
            fail_elem_q <= 3'd0;
            fail_mask_q <= {DATA_W{1'b0}};
            fail_cnt_q  <= 12'd0;
          end
        end

        BIST_READ: begin
          state_q <= BIST_CHECK;
        end

        BIST_CHECK: begin
          if (has_err) begin
            if (!fail_q) begin
              fail_addr_q     <= addr_q;
              fail_elem_q     <= elem_q;
              fail_mask_q     <= mismatch;
              first_fail_bg_q <= bg_sel_q;
            end
            fail_q <= 1'b1;
            bg_fail_mask_q[bg_sel_q] <= 1'b1;
            if (fail_cnt_q != 12'hFFF) begin
              fail_cnt_q <= fail_cnt_q + 12'd1;
            end
          end

          if (elem_q == ELEM_M5) begin
            if (addr_q == max_addr_q) begin
              if (all_bg_q && (bg_sel_q < LAST_BG)) begin
                // Advance to next background in sequential 7-BG sweep
                bg_sel_q <= bg_sel_q + 3'd1;
                elem_q   <= ELEM_M0;
                addr_q   <= min_addr_q;
                state_q  <= BIST_WRITE;
              end else begin
                // Sweep all addresses to valid SECDED(39,32) zero codeword before releasing busy
                elem_q  <= ELEM_CLR;
                addr_q  <= min_addr_q;
                state_q <= BIST_WRITE;
              end
            end else begin
              addr_q  <= addr_q + ONE_ADDR;
              state_q <= BIST_READ;
            end
          end else begin
            // Elements M1..M4 follow read with write at the same address.
            state_q <= BIST_WRITE;
          end
        end

        BIST_WRITE: begin
          if (elem_q == ELEM_M0) begin
            if (addr_q == max_addr_q) begin
              elem_q  <= ELEM_M1;
              addr_q  <= min_addr_q;
              state_q <= BIST_READ;
            end else begin
              addr_q  <= addr_q + ONE_ADDR;
              state_q <= BIST_WRITE;
            end
          end else if (elem_q == ELEM_CLR) begin
            if (addr_q == max_addr_q) begin
              state_q     <= BIST_IDLE;
              elem_q      <= ELEM_M0;
              addr_q      <= ZERO_ADDR;
              done_q      <= abort_clr_q ? 1'b0 : 1'b1;
              if (!abort_clr_q) begin
                bg_last_done_q <= bg_sel_q;
                bg_all_done_q  <= all_bg_q;
              end
              all_bg_q    <= 1'b0;
              abort_clr_q <= 1'b0;
            end else begin
              addr_q  <= addr_q + ONE_ADDR;
              state_q <= BIST_WRITE;
            end
          end else if (dir_down) begin
            if (addr_q == min_addr_q) begin
              if (elem_q == ELEM_M3) begin
                elem_q  <= ELEM_M4;
                addr_q  <= max_addr_q;
              end else begin
                elem_q  <= ELEM_M5;
                addr_q  <= min_addr_q;
              end
            end else begin
              addr_q <= addr_q - ONE_ADDR;
            end
            state_q <= BIST_READ;
          end else begin
            // Elements M1 and M2 advance upward.
            if (addr_q == max_addr_q) begin
              if (elem_q == ELEM_M1) begin
                elem_q  <= ELEM_M2;
                addr_q  <= min_addr_q;
              end else begin
                elem_q  <= ELEM_M3;
                addr_q  <= max_addr_q;
              end
            end else begin
              addr_q <= addr_q + ONE_ADDR;
            end
            state_q <= BIST_READ;
          end
        end

        default: begin
          state_q <= BIST_IDLE;
        end
      endcase
    end
  end

`ifdef MEMSHIELD_MBIST_INDUCT
  `include "formal/mbist_induct_properties.svh"
`endif

endmodule
