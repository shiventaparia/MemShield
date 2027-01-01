// Copyright 2026 Shiven Taparia
// Licensed under the Apache License, Version 2.0 (SPDX-License-Identifier: Apache-2.0)
//
// MemShield ASIC top-level macro (default: 16 x 39-bit = 64 B payload + ECC).
// Pure flat ports, single clock, synchronous active-low reset, no tri-states,
// suitable for chipflow / LibreLane RTL-to-GDS on IHP SG13G2.

module memshield_top #(
  parameter integer ADDR_W         = 4,
  parameter integer SCRUB_MAX_WAIT = 64,
  parameter integer NUM_SPARES     = 2
) (
  input  wire              clk,
  input  wire              rst_n,

  input  wire              req_valid,
  output wire              req_ready,
  input  wire              req_we,
  input  wire              req_is_csr,
  input  wire              req_csr_bank,
  input  wire [ADDR_W-1:0] req_addr,
  input  wire [31:0]       req_wdata,
  input  wire [3:0]        req_wstrb,

  output wire              rsp_valid,
  output wire [31:0]       rsp_rdata,
  output wire [1:0]        rsp_err,

  output wire              irq_ce,
  output wire              irq_ue,
  output wire              mbist_busy,
  output wire              mbist_done,
  output wire              mbist_fail
);

  localparam integer DEPTH      = (1 << ADDR_W);
  localparam integer PHY_DEPTH  = DEPTH + NUM_SPARES;
  localparam integer PHY_ADDR_W = (NUM_SPARES > 0) ? $clog2(PHY_DEPTH) : ADDR_W;

  wire                  sram_req;
  wire                  sram_we;
  wire [PHY_ADDR_W-1:0] sram_addr;
  wire [38:0]           sram_wdata;
  wire [38:0]           sram_rdata;

  memshield_ctrl #(
    .ADDR_W         (ADDR_W),
    .SCRUB_MAX_WAIT (SCRUB_MAX_WAIT),
    .NUM_SPARES     (NUM_SPARES)
  ) u_ctrl (
    .clk          (clk),
    .rst_n        (rst_n),
    .req_valid    (req_valid),
    .req_ready    (req_ready),
    .req_we       (req_we),
    .req_is_csr   (req_is_csr),
    .req_csr_bank (req_csr_bank),
    .req_addr     (req_addr),
    .req_wdata    (req_wdata),
    .req_wstrb    (req_wstrb),
    .rsp_valid    (rsp_valid),
    .rsp_rdata    (rsp_rdata),
    .rsp_err      (rsp_err),
    .irq_ce       (irq_ce),
    .irq_ue       (irq_ue),
    .mbist_busy   (mbist_busy),
    .mbist_done   (mbist_done),
    .mbist_fail   (mbist_fail),
    .sram_req     (sram_req),
    .sram_we      (sram_we),
    .sram_addr    (sram_addr),
    .sram_wdata   (sram_wdata),
    .sram_rdata   (sram_rdata)
  );

  memshield_sram_ff #(
    .ADDR_W    (PHY_ADDR_W),
    .DATA_W    (39),
    .RESET_MEM (1),
    .DEPTH     (PHY_DEPTH)
  ) u_sram (
    .clk   (clk),
    .rst_n (rst_n),
    .req   (sram_req),
    .we    (sram_we),
    .addr  (sram_addr),
    .wdata (sram_wdata),
    .rdata (sram_rdata)
  );

endmodule
