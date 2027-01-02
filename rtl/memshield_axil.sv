// Copyright 2026 Shiven Taparia
// Licensed under the Apache License, Version 2.0 (SPDX-License-Identifier: Apache-2.0)
//
// AXI4-Lite slave wrapper around MemShield (ECC + March C- MBIST + scrubber)
// paired with Block RAM for Zynq-7000 / PYNQ-Z2 PS-PL overlays.
//
// Byte address map (relative to IP base address, default ADDR_W=10 -> 4 KiB RAM):
//   0x0000 .. (4*DEPTH - 4) : ECC-protected 32-bit memory array
//   0x1000 .. 0x103C        : 16 x 32-bit MemShield CSR bank (offset addr[5:2])
//
// Notes:
//   - Independent AW/W channel capture supports any beat ordering from Zynq PS.
//   - Mapped, aligned reads return OKAY (2'b00) so PYNQ Python MMIO.read() does not trigger
//     a Linux bus abort on uncorrectable double-bit errors; UE status is reported
//     via irq_ue, STATUS.ue_alert, ERR_CNT, and LAST_ERR.
//   - Mapped RAM writes support all WSTRB values via core ECC-safe RMW:
//     WSTRB=4'hF writes in 1 cycle; WSTRB=4'h0 is a no-op; partial RAM strobes
//     do read-modify-write and return SLVERR (no write) if the old word has UE.
//     Partial CSR writes, misalignment and unmapped offsets return SLVERR.

module memshield_axil #(
  parameter integer ADDR_W         = 10,
  parameter integer AXI_ADDR_W     = 16,
  parameter integer USE_BRAM       = 1,
  parameter integer SCRUB_MAX_WAIT = 64,
  parameter integer NUM_SPARES     = 2
) (
  input  wire                  s_axi_aclk,
  input  wire                  s_axi_aresetn,

  // AXI4-Lite Write Address channel
  input  wire [AXI_ADDR_W-1:0] s_axi_awaddr,
  input  wire                  s_axi_awvalid,
  output wire                  s_axi_awready,

  // AXI4-Lite Write Data channel
  input  wire [31:0]           s_axi_wdata,
  input  wire [3:0]            s_axi_wstrb,
  input  wire                  s_axi_wvalid,
  output wire                  s_axi_wready,

  // AXI4-Lite Write Response channel
  output reg  [1:0]            s_axi_bresp,
  output reg                   s_axi_bvalid,
  input  wire                  s_axi_bready,

  // AXI4-Lite Read Address channel
  input  wire [AXI_ADDR_W-1:0] s_axi_araddr,
  input  wire                  s_axi_arvalid,
  output wire                  s_axi_arready,

  // AXI4-Lite Read Data channel
  output reg  [31:0]           s_axi_rdata,
  output reg  [1:0]            s_axi_rresp,
  output reg                   s_axi_rvalid,
  input  wire                  s_axi_rready,

  // Sideband interrupts & MBIST status
  output wire                  irq_ce,
  output wire                  irq_ue,
  output wire                  mbist_busy,
  output wire                  mbist_done,
  output wire                  mbist_fail
);

  // CSR window starts at byte offset 0x1000 for ADDR_W <= 10 (or 4*DEPTH rounded up)
  localparam integer CSR_BIT = (ADDR_W >= 10) ? (ADDR_W + 2) : 12;

  localparam [1:0] AXI_IDLE     = 2'd0;
  localparam [1:0] AXI_WR_WAIT  = 2'd1;
  localparam [1:0] AXI_RD_WAIT  = 2'd2;
  localparam [1:0] AXI_WR_ISSUE = 2'd3;

  reg [1:0]            axi_state_q;
  reg                  aw_got_q;
  reg                  w_got_q;
  reg                  aw_mapped_q;
  reg                  aw_is_csr_q;
  reg                  aw_csr_bank_q;
  reg [ADDR_W-1:0]     aw_req_addr_q;
  reg [31:0]           wdata_q;
  reg [3:0]            wstrb_q;
  reg                  w_strb_zero_q;
  reg                  w_strb_full_q;
  reg                  ar_mapped_q;
  reg                  ar_is_csr_q;
  reg                  ar_csr_bank_q;
  reg [ADDR_W-1:0]     ar_req_addr_q;
  reg                  ar_pending_q;

  // MemShield controller signals
  reg              req_valid;
  wire             req_ready;
  reg              req_we;
  reg              req_is_csr;
  reg              req_csr_bank;
  reg [ADDR_W-1:0] req_addr;
  reg [31:0]       req_wdata;
  reg [3:0]        req_wstrb;
  wire             rsp_valid;
  wire [31:0]      rsp_rdata;
  wire [1:0]       rsp_err;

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
    .clk          (s_axi_aclk),
    .rst_n        (s_axi_aresetn),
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

  generate
    if (USE_BRAM != 0) begin : g_bram
      memshield_sram_bram #(
        .ADDR_W (PHY_ADDR_W),
        .DATA_W (39),
        .DEPTH  (PHY_DEPTH)
      ) u_sram (
        .clk   (s_axi_aclk),
        .req   (sram_req),
        .we    (sram_we),
        .addr  (sram_addr),
        .wdata (sram_wdata),
        .rdata (sram_rdata)
      );
    end else begin : g_ff
      memshield_sram_ff #(
        .ADDR_W    (PHY_ADDR_W),
        .DATA_W    (39),
        .RESET_MEM (1),
        .DEPTH     (PHY_DEPTH)
      ) u_sram (
        .clk   (s_axi_aclk),
        .rst_n (s_axi_aresetn),
        .req   (sram_req),
        .we    (sram_we),
        .addr  (sram_addr),
        .wdata (sram_wdata),
        .rdata (sram_rdata)
      );
    end
  endgenerate

  // Ready signals: accept AW and W independently whenever no write response is outstanding
  assign s_axi_awready = (axi_state_q == AXI_IDLE) && !aw_got_q && !s_axi_bvalid;
  assign s_axi_wready  = (axi_state_q == AXI_IDLE) && !w_got_q  && !s_axi_bvalid;
  assign s_axi_arready = (axi_state_q == AXI_IDLE) && !ar_pending_q && !s_axi_rvalid;

  wire aw_hs = s_axi_awvalid && s_axi_awready;
  wire w_hs  = s_axi_wvalid  && s_axi_wready;
  wire ar_hs = s_axi_arvalid && s_axi_arready;

  wire wr_ready_to_issue = (aw_got_q || aw_hs) && (w_got_q || w_hs);
  wire rd_ready_to_issue = ar_pending_q;

  // Check the entire offset before truncating it to a RAM or CSR index.
  // Bank 0: 0x1000..0x103C; Gap 0x1040..0x107C stays UNMAPPED (SLVERR);
  // Bank 1: 0x1080..0x10BC (extended MBIST/BISR/scrubber CSRs).
  function automatic mapped_word(input [AXI_ADDR_W-1:0] addr);
    mapped_word = (addr[1:0] == 2'b00) &&
                  ((addr < (1 << (ADDR_W+2))) ||
                   (addr[AXI_ADDR_W-1:6] == (1 << (CSR_BIT-6))) ||
                   (addr[AXI_ADDR_W-1:6] == ((1 << (CSR_BIT-6)) + 2)));
  endfunction

  // Both channels have handshaken by the time we enter WR_ISSUE.
  // Address decode and WSTRB classification are pre-registered at AW/W/AR handshake
  // to keep AXI decode off the ST_IDLE -> BISR -> RAMB36E1 write critical path.
  wire wr_mapped = aw_mapped_q;
  wire wr_is_csr = aw_is_csr_q;
  wire rd_mapped = ar_mapped_q;
  wire wr_issue  = wr_mapped && !w_strb_zero_q && (!wr_is_csr || w_strb_full_q);
  wire wr_noop   = wr_mapped && w_strb_zero_q;

  // Combinational drive onto MemShield req bus during issue states
  always @(*) begin
    req_valid    = 1'b0;
    req_we       = 1'b0;
    req_is_csr   = 1'b0;
    req_csr_bank = 1'b0;
    req_addr     = {ADDR_W{1'b0}};
    req_wdata    = 32'd0;
    req_wstrb    = 4'hF;

    if (axi_state_q == AXI_WR_ISSUE) begin
      req_valid    = wr_issue;
      req_we       = 1'b1;
      req_is_csr   = wr_is_csr;
      req_csr_bank = aw_csr_bank_q;
      req_addr     = aw_req_addr_q;
      req_wdata    = wdata_q;
      req_wstrb    = wstrb_q;
    end else if (axi_state_q == AXI_RD_WAIT && ar_pending_q) begin
      req_valid    = rd_mapped;
      req_we       = 1'b0;
      req_is_csr   = ar_is_csr_q;
      req_csr_bank = ar_csr_bank_q;
      req_addr     = ar_req_addr_q;
      req_wdata    = 32'd0;
    end
  end

  always @(posedge s_axi_aclk) begin
    if (!s_axi_aresetn) begin
      axi_state_q   <= AXI_IDLE;
      aw_got_q      <= 1'b0;
      w_got_q       <= 1'b0;
      aw_mapped_q   <= 1'b0;
      aw_is_csr_q   <= 1'b0;
      aw_csr_bank_q <= 1'b0;
      aw_req_addr_q <= {ADDR_W{1'b0}};
      wdata_q       <= 32'd0;
      wstrb_q       <= 4'd0;
      w_strb_zero_q <= 1'b0;
      w_strb_full_q <= 1'b0;
      ar_mapped_q   <= 1'b0;
      ar_is_csr_q   <= 1'b0;
      ar_csr_bank_q <= 1'b0;
      ar_req_addr_q <= {ADDR_W{1'b0}};
      ar_pending_q  <= 1'b0;
      s_axi_bresp   <= 2'b00;
      s_axi_bvalid  <= 1'b0;
      s_axi_rdata   <= 32'd0;
      s_axi_rresp   <= 2'b00;
      s_axi_rvalid  <= 1'b0;
    end else begin
      if (s_axi_bvalid && s_axi_bready) begin
        s_axi_bvalid <= 1'b0;
      end
      if (s_axi_rvalid && s_axi_rready) begin
        s_axi_rvalid <= 1'b0;
      end

      if (aw_hs) begin
        aw_got_q      <= 1'b1;
        aw_mapped_q   <= mapped_word(s_axi_awaddr);
        aw_is_csr_q   <= s_axi_awaddr[CSR_BIT];
        aw_csr_bank_q <= s_axi_awaddr[CSR_BIT] && s_axi_awaddr[7];
        aw_req_addr_q <= s_axi_awaddr[CSR_BIT] ? {{(ADDR_W-4){1'b0}}, s_axi_awaddr[5:2]}
                                               : s_axi_awaddr[ADDR_W+1:2];
      end
      if (w_hs) begin
        w_got_q       <= 1'b1;
        wdata_q       <= s_axi_wdata;
        wstrb_q       <= s_axi_wstrb;
        w_strb_zero_q <= (s_axi_wstrb == 4'h0);
        w_strb_full_q <= (s_axi_wstrb == 4'hF);
      end
      if (ar_hs) begin
        ar_pending_q  <= 1'b1;
        ar_mapped_q   <= mapped_word(s_axi_araddr);
        ar_is_csr_q   <= s_axi_araddr[CSR_BIT];
        ar_csr_bank_q <= s_axi_araddr[CSR_BIT] && s_axi_araddr[7];
        ar_req_addr_q <= s_axi_araddr[CSR_BIT] ? {{(ADDR_W-4){1'b0}}, s_axi_araddr[5:2]}
                                               : s_axi_araddr[ADDR_W+1:2];
      end

      case (axi_state_q)
        AXI_IDLE: begin
          if (wr_ready_to_issue && !s_axi_bvalid) begin
            axi_state_q <= AXI_WR_ISSUE;
          end else if (rd_ready_to_issue && !s_axi_rvalid) begin
            axi_state_q <= AXI_RD_WAIT;
          end
        end

        AXI_WR_ISSUE: begin
          if (!wr_issue || req_ready) begin
            aw_got_q <= 1'b0;
            w_got_q  <= 1'b0;
            if (wr_issue) begin
              axi_state_q <= AXI_WR_WAIT;
            end else begin
              s_axi_bvalid <= 1'b1;
              s_axi_bresp  <= wr_noop ? 2'b00 : 2'b10;
              axi_state_q  <= AXI_IDLE;
            end
          end
        end

        AXI_WR_WAIT: begin
          if (rsp_valid) begin
            s_axi_bvalid <= 1'b1;
            s_axi_bresp  <= (rsp_err == 2'b10) ? 2'b10 : 2'b00;
            axi_state_q  <= AXI_IDLE;
          end
        end

        AXI_RD_WAIT: begin
          if (ar_pending_q && !rd_mapped) begin
            ar_pending_q <= 1'b0;
            s_axi_rvalid <= 1'b1;
            s_axi_rdata  <= 32'd0;
            s_axi_rresp  <= 2'b10;
            axi_state_q  <= AXI_IDLE;
          end else if (ar_pending_q && req_ready) begin
            ar_pending_q <= 1'b0;
          end else if (rsp_valid) begin
            s_axi_rvalid <= 1'b1;
            s_axi_rdata  <= rsp_rdata;
            s_axi_rresp  <= 2'b00; // OKAY even on UE to avoid Zynq MMIO bus abort
            axi_state_q  <= AXI_IDLE;
          end
        end

        default: begin
          axi_state_q <= AXI_IDLE;
        end
      endcase
    end
  end

`ifdef MEMSHIELD_AXIL_FORMAL
  `include "formal/axil_properties.svh"
`endif
endmodule
