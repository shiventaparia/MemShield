// Copyright 2026 Shiven Taparia
// SPDX-License-Identifier: Apache-2.0
//
// Icarus MMIO bridge for tb/overlay.py. Only the AXI master is simulated.
// One stdin record per transaction: write, offset, data, strobe, AW/W order.
// Replies contain RESP, RDATA, number of controller transfers and MBIST busy.
`timescale 1ns/1ps
module overlay_tb;
  reg s_axi_aclk = 0, s_axi_aresetn = 0;
  reg [15:0] s_axi_awaddr, s_axi_araddr;
  reg [31:0] s_axi_wdata;
  reg [3:0] s_axi_wstrb;
  reg s_axi_awvalid = 0, s_axi_wvalid = 0, s_axi_arvalid = 0;
  reg s_axi_bready = 0, s_axi_rready = 0;
  wire s_axi_awready, s_axi_wready, s_axi_arready;
  wire [1:0] s_axi_bresp, s_axi_rresp;
  wire [31:0] s_axi_rdata;
  wire s_axi_bvalid, s_axi_rvalid;
  wire irq_ce, irq_ue, mbist_busy, mbist_done, mbist_fail;

  memshield_axil_bd dut (.*);
  always #5 s_axi_aclk = ~s_axi_aclk;

  integer requests, cycles;
  always @(posedge s_axi_aclk) begin
    if (dut.u_memshield.req_valid && dut.u_memshield.req_ready)
      requests = requests + 1;
    cycles = cycles + 1;
    if (cycles > 20000) $fatal(1, "AXI timeout");
  end

  reg [511:0] line;
  reg wr;
  reg [15:0] addr;
  reg [31:0] data, result;
  reg [3:0] mask;
  reg [1:0] order, resp;

  // Drive on falling edges. Poison each payload immediately after acceptance.
  task send_aw;
    begin
      if (order == 2) repeat (3) @(negedge s_axi_aclk);
      s_axi_awaddr = addr;
      s_axi_awvalid = 1;
      do @(posedge s_axi_aclk); while (!s_axi_awready);
      @(negedge s_axi_aclk);
      s_axi_awvalid = 0;
      s_axi_awaddr = 'x;
    end
  endtask

  task send_w;
    begin
      if (order == 1) repeat (3) @(negedge s_axi_aclk);
      s_axi_wdata = data;
      s_axi_wstrb = mask;
      s_axi_wvalid = 1;
      do @(posedge s_axi_aclk); while (!s_axi_wready);
      @(negedge s_axi_aclk);
      s_axi_wvalid = 0;
      s_axi_wdata = 'x;
      s_axi_wstrb = 'x;
    end
  endtask

  initial begin
    repeat (4) @(negedge s_axi_aclk);
    s_axi_aresetn = 1;
    while ($fgets(line, 32'h8000_0000)) begin
      if ($sscanf(line, "%h %h %h %h %h", wr, addr, data, mask, order) != 5)
        $fatal(1, "Malformed MMIO command");
      cycles = 0;
      requests = 0;
      if (wr) begin
        fork send_aw(); send_w(); join
        while (!s_axi_bvalid) @(negedge s_axi_aclk);
        resp = s_axi_bresp;
        result = 0;
        repeat (3) begin
          @(negedge s_axi_aclk);
          if (s_axi_bvalid !== 1 || s_axi_bresp !== resp) $fatal(1, "B changed under stall");
        end
        s_axi_bready = 1;
        @(negedge s_axi_aclk);
        s_axi_bready = 0;
      end else begin
        s_axi_araddr = addr;
        s_axi_arvalid = 1;
        do @(posedge s_axi_aclk); while (!s_axi_arready);
        @(negedge s_axi_aclk);
        s_axi_arvalid = 0;
        s_axi_araddr = 'x;
        while (!s_axi_rvalid) @(negedge s_axi_aclk);
        resp = s_axi_rresp;
        result = s_axi_rdata;
        repeat (3) begin
          @(negedge s_axi_aclk);
          if (s_axi_rvalid !== 1 || s_axi_rresp !== resp || s_axi_rdata !== result)
            $fatal(1, "R changed under stall");
        end
        s_axi_rready = 1;
        @(negedge s_axi_aclk);
        s_axi_rready = 0;
      end
      $display("%h %h %0d %b", resp, result, requests, mbist_busy);
      $fflush();
    end
    $finish;
  end
endmodule
