// Copyright 2026 Shiven Taparia
// Licensed under the Apache License, Version 2.0 (SPDX-License-Identifier: Apache-2.0)
//
// Block-RAM-friendly single-port 39-bit SRAM (1-cycle synchronous read latency).
// Omits array reset so Vivado / Yosys map directly onto Xilinx RAMB36E1 / RAMB18E1
// (e.g. ADDR_W=10 -> 1,024 x 39-bit = 4 KiB payload + 7-bit ECC per word).

module memshield_sram_bram #(
  parameter integer ADDR_W = 10,
  parameter integer DATA_W = 39,
  parameter integer DEPTH  = (1 << ADDR_W)
) (
  input  wire              clk,
  input  wire              req,
  input  wire              we,
  input  wire [ADDR_W-1:0] addr,
  input  wire [DATA_W-1:0] wdata,
  output reg  [DATA_W-1:0] rdata
);

  (* ram_style = "block" *) reg [DATA_W-1:0] mem [0:DEPTH-1];

  integer init_i;
  initial begin
    rdata = {DATA_W{1'b0}};
    for (init_i = 0; init_i < DEPTH; init_i = init_i + 1) begin
      mem[init_i] = {DATA_W{1'b0}};
    end
  end

  always @(posedge clk) begin
    if (req && ({1'b0, addr} < DEPTH[ADDR_W:0])) begin
      if (we) begin
        mem[addr] <= wdata;
      end else begin
        rdata <= mem[addr];
      end
    end
  end

endmodule
