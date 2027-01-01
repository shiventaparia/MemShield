// Copyright 2026 Shiven Taparia
// Licensed under the Apache License, Version 2.0 (SPDX-License-Identifier: Apache-2.0)
//
// Simulation-only SRAM model supporting classic March C- memory fault injection:
//   MODE_NONE     (0): fault-free SRAM
//   MODE_SAF0     (1): stuck-at-0 at (fault_addr, fault_bit)
//   MODE_SAF1     (2): stuck-at-1 at (fault_addr, fault_bit)
//   MODE_TF_RISE  (3): 0->1 transition fault at (fault_addr, fault_bit)
//   MODE_TF_FALL  (4): 1->0 transition fault at (fault_addr, fault_bit)
//   MODE_CF_INV   (5): inversion coupling (agg transition flips victim)
//   MODE_CF_ID0   (6): idempotent coupling (agg rise/fall forces victim to 0)
//   MODE_CF_ID1   (7): idempotent coupling (agg rise/fall forces victim to 1)
//   MODE_AF_ALIAS (8): address decoder fault (fault_addr aliases to agg_addr)

module sram_fault_model #(
  parameter integer ADDR_W = 4,
  parameter integer DATA_W = 39
) (
  input  wire              clk,
  input  wire              rst_n,
  input  wire              req,
  input  wire              we,
  input  wire [ADDR_W-1:0] addr,
  input  wire [DATA_W-1:0] wdata,
  output reg  [DATA_W-1:0] rdata,

  // Fault injection controls (changed between test runs)
  input  wire [3:0]        fault_mode,
  input  wire [ADDR_W-1:0] fault_addr,
  input  wire [5:0]        fault_bit,
  input  wire [ADDR_W-1:0] agg_addr,
  input  wire [5:0]        agg_bit,
  input  wire              agg_on_fall
);

  localparam integer DEPTH = (1 << ADDR_W);

  localparam [3:0] MODE_NONE     = 4'd0;
  localparam [3:0] MODE_SAF0     = 4'd1;
  localparam [3:0] MODE_SAF1     = 4'd2;
  localparam [3:0] MODE_TF_RISE  = 4'd3;
  localparam [3:0] MODE_TF_FALL  = 4'd4;
  localparam [3:0] MODE_CF_INV   = 4'd5;
  localparam [3:0] MODE_CF_ID0   = 4'd6;
  localparam [3:0] MODE_CF_ID1     = 4'd7;
  localparam [3:0] MODE_AF_ALIAS   = 4'd8;
  localparam [3:0] MODE_CF_ST0     = 4'd9;  // state coupling: agg==agg_on_fall forces victim=0
  localparam [3:0] MODE_CF_ST1     = 4'd10; // state coupling: agg==agg_on_fall forces victim=1
  localparam [3:0] MODE_RD_DISTURB = 4'd11; // reading agg_addr flips victim bit
  localparam [3:0] MODE_MULTI      = 4'd12; // simultaneous SAF0@(fault_addr,fault_bit) + SAF1@(agg_addr,agg_bit)

  reg [DATA_W-1:0] mem [0:DEPTH-1];
  integer i;

  reg [DATA_W-1:0] eff_wdata;
  reg [DATA_W-1:0] prev_word;
  reg [DATA_W-1:0] rtmp;
  reg [ADDR_W-1:0] eff_addr;
  reg              old_agg, new_agg, agg_event;

  always @(posedge clk) begin
    if (!rst_n) begin
      rdata <= {DATA_W{1'b0}};
      for (i = 0; i < DEPTH; i = i + 1) begin
        mem[i] <= {DATA_W{1'b0}};
      end
    end else if (req) begin
      eff_addr = addr;
      if (fault_mode == MODE_AF_ALIAS && addr == fault_addr) begin
        eff_addr = agg_addr;
      end

      if (we) begin
        prev_word = mem[eff_addr];
        eff_wdata = wdata;

        if (fault_mode == MODE_SAF0 && eff_addr == fault_addr) begin
          eff_wdata[fault_bit] = 1'b0;
        end else if (fault_mode == MODE_SAF1 && eff_addr == fault_addr) begin
          eff_wdata[fault_bit] = 1'b1;
        end else if (fault_mode == MODE_MULTI) begin
          if (eff_addr == fault_addr) eff_wdata[fault_bit] = 1'b0;
          if (eff_addr == agg_addr)   eff_wdata[agg_bit]   = 1'b1;
        end else if (fault_mode == MODE_TF_RISE && eff_addr == fault_addr) begin
          if (prev_word[fault_bit] == 1'b0 && wdata[fault_bit] == 1'b1) begin
            eff_wdata[fault_bit] = 1'b0;
          end
        end else if (fault_mode == MODE_TF_FALL && eff_addr == fault_addr) begin
          if (prev_word[fault_bit] == 1'b1 && wdata[fault_bit] == 1'b0) begin
            eff_wdata[fault_bit] = 1'b1;
          end
        end

        mem[eff_addr] <= eff_wdata;

        // State coupling (checked against post-write value of aggregator cell)
        if (fault_mode == MODE_CF_ST0 || fault_mode == MODE_CF_ST1) begin
          if (((eff_addr == agg_addr) ? eff_wdata[agg_bit] : mem[agg_addr][agg_bit]) == agg_on_fall) begin
            if (eff_addr == fault_addr) begin
              mem[fault_addr][fault_bit] <= (fault_mode == MODE_CF_ST1);
            end else begin
              mem[fault_addr][fault_bit] <= (fault_mode == MODE_CF_ST1);
            end
          end
        end

        // Coupling faults triggered by transition on (agg_addr, agg_bit)
        if (eff_addr == agg_addr) begin
          old_agg = prev_word[agg_bit];
          new_agg = eff_wdata[agg_bit];
          agg_event = agg_on_fall ? (old_agg == 1'b1 && new_agg == 1'b0)
                                  : (old_agg == 1'b0 && new_agg == 1'b1);
          if (agg_event) begin
            if (fault_mode == MODE_CF_INV) begin
              mem[fault_addr][fault_bit] <= ~mem[fault_addr][fault_bit];
            end else if (fault_mode == MODE_CF_ID0) begin
              mem[fault_addr][fault_bit] <= 1'b0;
            end else if (fault_mode == MODE_CF_ID1) begin
              mem[fault_addr][fault_bit] <= 1'b1;
            end
          end
        end
      end else begin
        rtmp = mem[eff_addr];
        if (fault_mode == MODE_SAF0 && eff_addr == fault_addr) begin
          rtmp[fault_bit] = 1'b0;
        end else if (fault_mode == MODE_SAF1 && eff_addr == fault_addr) begin
          rtmp[fault_bit] = 1'b1;
        end else if (fault_mode == MODE_MULTI) begin
          if (eff_addr == fault_addr) rtmp[fault_bit] = 1'b0;
          if (eff_addr == agg_addr)   rtmp[agg_bit]   = 1'b1;
        end else if ((fault_mode == MODE_CF_ST0 || fault_mode == MODE_CF_ST1) &&
                     eff_addr == fault_addr &&
                     mem[agg_addr][agg_bit] == agg_on_fall) begin
          rtmp[fault_bit] = (fault_mode == MODE_CF_ST1);
        end
        if (fault_mode == MODE_RD_DISTURB && eff_addr == agg_addr) begin
          mem[fault_addr][fault_bit] <= ~mem[fault_addr][fault_bit];
        end
        rdata <= rtmp;
      end
    end
  end

endmodule
