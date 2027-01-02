// Copyright 2026 Shiven Taparia
// SPDX-License-Identifier: Apache-2.0
//
// Independent transaction scoreboard for the PYNQ geometry. Only the first
// edge is constrained. Payloads can change immediately after each handshake,
// and reset, backpressure and concurrent reads/writes remain arbitrary.
reg f_init = 0;
reg f_aw, f_w, f_ar, f_wr_sent, f_rd_sent, f_wr_err;
reg [15:0] f_awaddr, f_araddr;
reg [31:0] f_wdata;
reg [3:0] f_mask;

wire f_wr_ok = ((f_awaddr <= 16'h103c) || (f_awaddr >= 16'h1080 && f_awaddr <= 16'h10bc)) && f_awaddr[1:0] == 0;
wire f_rd_ok = ((f_araddr <= 16'h103c) || (f_araddr >= 16'h1080 && f_araddr <= 16'h10bc)) && f_araddr[1:0] == 0;
wire f_write = f_wr_ok && f_mask != 0 && (!f_awaddr[12] || f_mask == 4'hf);
wire f_noop = f_wr_ok && f_mask == 0;

always @(posedge s_axi_aclk) begin
  f_init <= 1;
  if (!f_init) assume(!s_axi_aresetn);
  if (f_init && !$past(s_axi_aresetn))
    assert(!s_axi_bvalid && !s_axi_rvalid && !req_valid);

  if (!s_axi_aresetn) begin
    f_aw <= 0;
    f_w <= 0;
    f_ar <= 0;
    f_wr_sent <= 0;
    f_rd_sent <= 0;
    f_wr_err <= 0;
  end else begin
    if (s_axi_awvalid && s_axi_awready) begin
      assert(!f_aw);
      f_aw <= 1;
      f_awaddr <= s_axi_awaddr;
    end
    if (s_axi_wvalid && s_axi_wready) begin
      assert(!f_w);
      f_w <= 1;
      f_wdata <= s_axi_wdata;
      f_mask <= s_axi_wstrb;
    end
    if (s_axi_arvalid && s_axi_arready) begin
      assert(!f_ar);
      f_ar <= 1;
      f_araddr <= s_axi_araddr;
    end

    // A presented request must be authorized, correctly indexed, and unique.
    if (req_valid && req_we) begin
      assert(f_aw && f_w && f_write && !f_wr_sent);
      assert(req_is_csr == f_awaddr[12]);
      assert(req_csr_bank == (f_awaddr[12] && f_awaddr[7]));
      assert(req_addr == (f_awaddr[12] ? {6'd0, f_awaddr[5:2]} : f_awaddr[11:2]));
      assert(req_wdata == f_wdata);
      assert(req_wstrb == f_mask);
      if (req_ready) f_wr_sent <= 1;
    end
    if (axi_state_q == AXI_WR_WAIT && rsp_valid && rsp_err == 2'b10)
      f_wr_err <= 1;
    if (req_valid && !req_we) begin
      assert(f_ar && f_rd_ok && !f_rd_sent);
      assert(req_is_csr == f_araddr[12]);
      assert(req_csr_bank == (f_araddr[12] && f_araddr[7]));
      assert(req_addr == (f_araddr[12] ? {6'd0, f_araddr[5:2]} : f_araddr[11:2]));
      if (req_ready) f_rd_sent <= 1;
    end

    if (s_axi_bvalid) begin
      assert(f_aw && f_w && f_wr_sent == f_write);
      if (f_write)
        assert(s_axi_bresp == (f_wr_err ? 2'b10 : 2'b00));
      else
        assert(s_axi_bresp == (f_noop ? 2'b00 : 2'b10));
      if (s_axi_bready) begin
        f_aw <= 0;
        f_w <= 0;
        f_wr_sent <= 0;
        f_wr_err <= 0;
      end
    end
    if (s_axi_rvalid) begin
      assert(f_ar && f_rd_sent == f_rd_ok);
      assert(s_axi_rresp == (f_rd_ok ? 2'b00 : 2'b10));
      if (!f_rd_ok) assert(s_axi_rdata == 0);
      if (s_axi_rready) begin
        f_ar <= 0;
        f_rd_sent <= 0;
      end
    end

    if ($past(s_axi_aresetn && s_axi_bvalid && !s_axi_bready))
      assert(s_axi_bvalid && $stable(s_axi_bresp));
    if ($past(s_axi_aresetn && s_axi_rvalid && !s_axi_rready))
      assert(s_axi_rvalid && $stable(s_axi_rresp) && $stable(s_axi_rdata));
    if ($past(s_axi_aresetn && f_aw && f_w && !f_write && !s_axi_bvalid))
      assert(s_axi_bvalid);

    cover(s_axi_bvalid && f_write && s_axi_rvalid && f_rd_ok &&
          !s_axi_bready && !s_axi_rready);
    cover(s_axi_bvalid && s_axi_bresp == 2'b10 && f_awaddr == 16'h1040);
    cover(s_axi_rvalid && s_axi_rresp == 2'b10 && f_araddr == 16'h2000);
    cover(s_axi_bvalid && f_noop);
  end
end
