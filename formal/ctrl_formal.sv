// Copyright 2026 Shiven Taparia
// Licensed under the Apache License, Version 2.0 (SPDX-License-Identifier: Apache-2.0)
//
// Formal wrapper for memshield_ctrl (forces clean initial reset).

module ctrl_formal (
  input wire        clk,
  input wire        rst_n,
  input wire        req_valid,
  input wire        req_we,
  input wire        req_is_csr,
  input wire        req_csr_bank,
  input wire [3:0]  req_addr,
  input wire [31:0] req_wdata,
  input wire [3:0]  req_wstrb,
  input wire [38:0] sram_rdata
);

  wire        req_ready, rsp_valid;
  wire [31:0] rsp_rdata;
  wire [1:0]  rsp_err;
  wire        irq_ce, irq_ue, mbist_busy, mbist_done, mbist_fail;
  wire        sram_req, sram_we;
  wire [4:0]  sram_addr;
  wire [38:0] sram_wdata;

  memshield_ctrl #(
    .ADDR_W     (4),
    .NUM_SPARES (2)
  ) u_dut (
    .clk        (clk),
    .rst_n      (rst_n),
    .req_valid  (req_valid),
    .req_ready  (req_ready),
    .req_we     (req_we),
    .req_is_csr (req_is_csr),
    .req_csr_bank (req_csr_bank),
    .req_addr   (req_addr),
    .req_wdata  (req_wdata),
    .req_wstrb  (req_wstrb),
    .rsp_valid  (rsp_valid),
    .rsp_rdata  (rsp_rdata),
    .rsp_err    (rsp_err),
    .irq_ce     (irq_ce),
    .irq_ue     (irq_ue),
    .mbist_busy (mbist_busy),
    .mbist_done (mbist_done),
    .mbist_fail (mbist_fail),
    .sram_req   (sram_req),
    .sram_we    (sram_we),
    .sram_addr  (sram_addr),
    .sram_wdata (sram_wdata),
    .sram_rdata (sram_rdata)
  );

  reg f_init = 1'b0;
  always @(posedge clk) begin
    f_init <= 1'b1;
    if (!f_init) assume(!rst_n);
  end

endmodule
