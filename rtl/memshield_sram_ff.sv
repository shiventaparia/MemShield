// Copyright 2026 Shiven Taparia
// Licensed under the Apache License, Version 2.0 (SPDX-License-Identifier: Apache-2.0)
//
// Synthesizable single-port flip-flop SRAM wrapper (1-cycle synchronous read).
// Allows ASIC macro synthesis with open PDKs lacking compiled SRAM macros.
// Generates exact DEPTH words so non-power-of-two BISR depths (e.g. 16 + 2 spares = 18)
// do not get padded to 2^ADDR_W by synthesis memory_map passes.

module memshield_sram_ff #(
  parameter integer ADDR_W    = 4,
  parameter integer DATA_W    = 39,
  parameter integer RESET_MEM = 1,
  parameter integer DEPTH     = (1 << ADDR_W)
) (
  input  wire              clk,
  input  wire              rst_n,
  input  wire              req,
  input  wire              we,
  input  wire [ADDR_W-1:0] addr,
  input  wire [DATA_W-1:0] wdata,
  output reg  [DATA_W-1:0] rdata
);

  reg [DATA_W-1:0] mem_q [0:DEPTH-1];
  wire in_range = ({1'b0, addr} < DEPTH[ADDR_W:0]);

  genvar gi;
  generate
    for (gi = 0; gi < DEPTH; gi = gi + 1) begin : g_word
      always @(posedge clk) begin
        if (!rst_n) begin
          if (RESET_MEM != 0) begin
            mem_q[gi] <= {DATA_W{1'b0}};
          end
        end else if (req && we && (addr == gi[ADDR_W-1:0])) begin
          mem_q[gi] <= wdata;
        end
      end
    end
  endgenerate

  integer ri;
  reg [DATA_W-1:0] rd_mux;
  always @(*) begin
    rd_mux = rdata;
    for (ri = 0; ri < DEPTH; ri = ri + 1) begin
      if (in_range && (addr == ri[ADDR_W-1:0])) begin
        rd_mux = mem_q[ri];
      end
    end
  end

  always @(posedge clk) begin
    if (!rst_n) begin
      rdata <= {DATA_W{1'b0}};
    end else if (req && !we && in_range) begin
      rdata <= rd_mux;
    end
  end

endmodule
