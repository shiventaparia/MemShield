// Copyright 2026 Shiven Taparia
// Licensed under the Apache License, Version 2.0 (SPDX-License-Identifier: Apache-2.0)
//
// Synthesizable single-port flip-flop SRAM wrapper (1-cycle synchronous read).
// Allows ASIC macro synthesis with open PDKs lacking compiled SRAM macros.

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

  reg [DATA_W-1:0] mem [0:DEPTH-1];
  integer i;

  always @(posedge clk) begin
    if (!rst_n) begin
      rdata <= {DATA_W{1'b0}};
      if (RESET_MEM != 0) begin
        for (i = 0; i < DEPTH; i = i + 1) begin
          mem[i] <= {DATA_W{1'b0}};
        end
      end
    end else if (req && ({1'b0, addr} < DEPTH[ADDR_W:0])) begin
      if (we) begin
        mem[addr] <= wdata;
      end else begin
        rdata <= mem[addr];
      end
    end
  end

endmodule
