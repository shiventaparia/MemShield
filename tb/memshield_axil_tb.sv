// Copyright 2026 Shiven Taparia
// Licensed under the Apache License, Version 2.0 (SPDX-License-Identifier: Apache-2.0)
//
// Self-checking testbench for memshield_axil (ADDR_W=10, 4 KiB BRAM).
// Exercises AW-before-W, W-before-AW, simultaneous AW+W, CSR access,
// CE correction + heal, UE detection with OKAY rresp (no Linux bus abort),
// background scrubbing, and full 1,024-word March C- MBIST.

`timescale 1ns/1ps

module memshield_axil_tb;
  localparam [15:0] CSR_BASE = 16'h1000;

  reg         clk = 1'b0;
  reg         rst_n = 1'b0;
  reg  [15:0] awaddr = 16'd0;
  reg         awvalid = 1'b0;
  wire        awready;
  reg  [31:0] wdata = 32'd0;
  reg  [3:0]  wstrb = 4'hF;
  reg         wvalid = 1'b0;
  wire        wready;
  wire [1:0]  bresp;
  wire        bvalid;
  reg         bready = 1'b1;
  reg  [15:0] araddr = 16'd0;
  reg         arvalid = 1'b0;
  wire        arready;
  wire [31:0] rdata;
  wire [1:0]  rresp;
  wire        rvalid;
  reg         rready = 1'b1;
  wire        irq_ce, irq_ue, mbist_busy, mbist_done, mbist_fail;

  always #5 clk = ~clk;

  memshield_axil #(
    .ADDR_W     (10),
    .AXI_ADDR_W (16),
    .USE_BRAM   (1)
  ) u_dut (
    .s_axi_aclk    (clk),
    .s_axi_aresetn (rst_n),
    .s_axi_awaddr  (awaddr),
    .s_axi_awvalid (awvalid),
    .s_axi_awready (awready),
    .s_axi_wdata   (wdata),
    .s_axi_wstrb   (wstrb),
    .s_axi_wvalid  (wvalid),
    .s_axi_wready  (wready),
    .s_axi_bresp   (bresp),
    .s_axi_bvalid  (bvalid),
    .s_axi_bready  (bready),
    .s_axi_araddr  (araddr),
    .s_axi_arvalid (arvalid),
    .s_axi_arready (arready),
    .s_axi_rdata   (rdata),
    .s_axi_rresp   (rresp),
    .s_axi_rvalid  (rvalid),
    .s_axi_rready  (rready),
    .irq_ce        (irq_ce),
    .irq_ue        (irq_ue),
    .mbist_busy    (mbist_busy),
    .mbist_done    (mbist_done),
    .mbist_fail    (mbist_fail)
  );

  integer pass_cnt = 0;
  integer fail_cnt = 0;
  reg [31:0] rv, tmp;
  reg [1:0]  rr;

  task check(input ok, input [8*32-1:0] name);
    begin
      if (ok) begin
        pass_cnt = pass_cnt + 1;
        $display("PASS: %0s", name);
      end else begin
        fail_cnt = fail_cnt + 1;
        $display("FAIL: %0s", name);
      end
    end
  endtask

  task axi_wr_strb(input [15:0] addr, input [31:0] data, input [3:0] strb, input [1:0] mode, output [1:0] resp);
    integer wc;
    reg aw_done, w_done;
    begin
      aw_done = 1'b0; w_done = 1'b0;
      @(negedge clk);
      wstrb = strb;
      if (mode == 2'd0 || mode == 2'd1) begin awaddr = addr; awvalid = 1'b1; end
      if (mode == 2'd0 || mode == 2'd2) begin wdata  = data; wvalid  = 1'b1; end
      if (mode == 2'd1) begin
        @(posedge clk);
        while (!awready) @(posedge clk);
        @(negedge clk); awvalid = 1'b0; aw_done = 1'b1;
        wdata = data; wvalid = 1'b1;
      end else if (mode == 2'd2) begin
        @(posedge clk);
        while (!wready) @(posedge clk);
        @(negedge clk); wvalid = 1'b0; w_done = 1'b1;
        awaddr = addr; awvalid = 1'b1;
      end
      while (!aw_done || !w_done) begin
        @(posedge clk);
        if (awvalid && awready) aw_done = 1'b1;
        if (wvalid  && wready)  w_done  = 1'b1;
        @(negedge clk);
        if (aw_done) awvalid = 1'b0;
        if (w_done)  wvalid  = 1'b0;
      end
      wc = 0;
      while (!bvalid && wc < 50) begin @(posedge clk); wc = wc + 1; end
      if (!bvalid) $fatal(1, "AXI write response timeout addr=%04h", addr);
      resp = bresp;
      wstrb = 4'hF;
    end
  endtask

  // mode: 0=simultaneous, 1=AW-then-W, 2=W-then-AW
  task axi_wr(input [15:0] addr, input [31:0] data, input [1:0] mode);
    reg [1:0] wr_resp;
    begin
      axi_wr_strb(addr, data, 4'hF, mode, wr_resp);
      if (wr_resp !== 2'b00) $fatal(1, "AXI write response error addr=%04h bresp=%b", addr, wr_resp);
    end
  endtask

  task axi_rd(input [15:0] addr, output [31:0] data, output [1:0] resp);
    integer wc;
    begin
      @(negedge clk);
      araddr = addr; arvalid = 1'b1;
      @(posedge clk);
      while (!arready) @(posedge clk);
      @(negedge clk); arvalid = 1'b0;
      wc = 0;
      while (!rvalid && wc < 50) begin @(posedge clk); wc = wc + 1; end
      if (!rvalid) $fatal(1, "AXI read timeout addr=%04h", addr);
      data = rdata; resp = rresp;
    end
  endtask

  initial begin
    repeat (4) @(posedge clk);
    @(negedge clk); rst_n = 1'b1;
    @(posedge clk);

    // 1. Identity & 4 KiB geometry
    axi_rd(CSR_BASE + 16'h34, rv, rr);
    check(rv === 32'h4D53_0100 && rr === 2'b00, "axi_csr_version");
    axi_rd(CSR_BASE + 16'h38, rv, rr);
    check(rv === 32'h0720_0400, "axi_csr_config_1024w");

    // 2. All three AW/W orderings across low, mid, and top BRAM addresses
    axi_wr(16'h0000, 32'h1111_2222, 2'd0); // simultaneous
    axi_wr(16'h0800, 32'h3333_4444, 2'd1); // AW-then-W (word 512)
    axi_wr(16'h0FFC, 32'h5555_6666, 2'd2); // W-then-AW (word 1023)
    axi_rd(16'h0000, rv, rr);
    check(rv === 32'h1111_2222 && rr === 2'b00, "axi_rw_sim_addr0");
    axi_rd(16'h0800, rv, rr);
    check(rv === 32'h3333_4444 && rr === 2'b00, "axi_rw_aw_then_w_512");
    axi_rd(16'h0FFC, rv, rr);
    check(rv === 32'h5555_6666 && rr === 2'b00, "axi_rw_w_then_aw_1023");

    // 3. Single-bit SEU corrected & healed over AXI4-Lite
    axi_wr(CSR_BASE + 16'h00, 32'h0000_0032, 2'd0);
    axi_wr(CSR_BASE + 16'h24, 32'h0000_0080, 2'd0); // bit 7
    axi_wr(CSR_BASE + 16'h28, 32'h0000_0000, 2'd0);
    axi_wr(CSR_BASE + 16'h2C, 32'h0001_000D, 2'd0); // mode=01, match=1, arm=1, word=256 (0x100)
    axi_wr(16'h0400, 32'hDEAD_C0DE, 2'd0);
    axi_rd(16'h0400, rv, rr);
    check(rv === 32'hDEAD_C0DE && rr === 2'b00 && irq_ce && !irq_ue, "axi_seu_corrected");
    repeat (4) @(posedge clk);
    axi_rd(CSR_BASE + 16'h0C, tmp, rr);
    check(tmp === 32'h0000_0001, "axi_err_cnt_ce1");
    axi_rd(CSR_BASE + 16'h10, tmp, rr);
    check(tmp[15:0] === 16'd1, "axi_scrub_fix_1");

    // 4. Double-bit MBU returns OKAY (no Linux bus abort) and sets sticky irq_ue
    axi_wr(CSR_BASE + 16'h00, 32'h0000_0032, 2'd0);
    axi_wr(CSR_BASE + 16'h24, 32'h0000_0003, 2'd0);
    axi_wr(CSR_BASE + 16'h2C, 32'h0001_000D, 2'd0);
    axi_wr(16'h0400, 32'h89AB_CDEF, 2'd1);
    axi_rd(16'h0400, rv, rr);
    check(rr === 2'b00 && irq_ue, "axi_ue_okay_resp_irq");
    axi_rd(16'h0400, rv, rr);
    axi_rd(CSR_BASE + 16'h0C, tmp, rr);
    check(tmp[31:16] === 16'd2 && tmp[15:0] === 16'd0, "axi_ue_no_wb_cnt2");

    // 5. Full 1,024-word March C- clean pass
    axi_wr(CSR_BASE + 16'h2C, 32'd0, 2'd0);
    axi_wr(CSR_BASE + 16'h00, 32'h0000_0036, 2'd0);
    while (!mbist_done) @(posedge clk);
    repeat (2) @(posedge clk);
    check(mbist_done && !mbist_fail, "axi_mbist_1024w_clean_pass");

    // 6. Full 1,024-word March C- catches stuck-at-1 on ECC bit 35 at word 512 (0x200)
    axi_wr(CSR_BASE + 16'h2C, 32'h6302_000B, 2'd0);
    axi_wr(CSR_BASE + 16'h00, 32'h0000_0036, 2'd0);
    while (!mbist_done) @(posedge clk);
    repeat (2) @(posedge clk);
    axi_rd(CSR_BASE + 16'h18, tmp, rr);
    check(mbist_fail && tmp[15:0] === 16'd512, "axi_mbist_1024w_catches_ecc_saf");

    // 7. Phase 1.3: All 16 WSTRB values (clean + single-bit fault in old word)
    begin : b_wstrb_matrix
      integer st_i, ok_clean, ok_ce;
      reg [31:0] base_w, new_w, exp_w;
      reg [1:0]  b_resp;
      ok_clean = 0; ok_ce = 0;
      base_w = 32'h1122_3344;
      new_w  = 32'hAABB_CCDD;
      axi_wr(CSR_BASE + 16'h2C, 32'd0, 2'd0); // disarm
      for (st_i = 0; st_i < 16; st_i = st_i + 1) begin
        exp_w = {st_i[3] ? new_w[31:24] : base_w[31:24],
                 st_i[2] ? new_w[23:16] : base_w[23:16],
                 st_i[1] ? new_w[15:8]  : base_w[15:8],
                 st_i[0] ? new_w[7:0]   : base_w[7:0]};
        // Clean word
        axi_wr(CSR_BASE + 16'h00, 32'h0000_0032, 2'd0);
        axi_wr(16'h0040, base_w, 2'd0);
        axi_wr_strb(16'h0040, new_w, st_i[3:0], st_i[1:0] % 3, b_resp);
        axi_rd(16'h0040, rv, rr);
        if (b_resp === 2'b00 && rv === exp_w && rr === 2'b00 && !irq_ce && !irq_ue)
          ok_clean = ok_clean + 1;
        else
          $display("FAIL: wstrb_clean strb=%b bresp=%b got=%08h exp=%08h", st_i[3:0], b_resp, rv, exp_w);

        // Single-bit fault in old word (word 16 = 0x0040, bit 12)
        axi_wr(CSR_BASE + 16'h00, 32'h0000_0032, 2'd0);
        axi_wr(CSR_BASE + 16'h24, 32'h0000_1000, 2'd0);
        axi_wr(CSR_BASE + 16'h28, 32'h0000_0000, 2'd0);
        axi_wr(CSR_BASE + 16'h2C, 32'h0000_100D, 2'd0); // word 16, wr_once
        axi_wr(16'h0040, base_w, 2'd0);
        axi_wr_strb(16'h0040, new_w, st_i[3:0], 2'd0, b_resp);
        axi_rd(16'h0040, rv, rr);
        if (b_resp === 2'b00 && rv === exp_w && rr === 2'b00 && !irq_ue &&
            ((st_i == 0 || st_i == 15) ? 1'b1 : irq_ce))
          ok_ce = ok_ce + 1;
        else
          $display("FAIL: wstrb_ce strb=%b bresp=%b got=%08h exp=%08h ce=%b ue=%b",
                   st_i[3:0], b_resp, rv, exp_w, irq_ce, irq_ue);
      end
      check(ok_clean == 16, "axi_wstrb_all_16_clean");
      check(ok_ce == 16, "axi_wstrb_all_16_with_old_ce");

      // Partial write to UE word must NOT overwrite and must raise UE status + SLVERR
      axi_wr(CSR_BASE + 16'h00, 32'h0000_0032, 2'd0);
      axi_wr(CSR_BASE + 16'h24, 32'h0000_0003, 2'd0);
      axi_wr(CSR_BASE + 16'h2C, 32'h0000_110D, 2'd0); // word 17 (0x0044)
      axi_wr(16'h0044, 32'hDEAD_BEEF, 2'd0);
      axi_wr_strb(16'h0044, 32'h0000_00FF, 4'b0001, 2'd0, b_resp);
      check(b_resp === 2'b10 && irq_ue, "axi_wstrb_ue_aborts_slverr");
      axi_rd(16'h0044, rv, rr);
      axi_rd(CSR_BASE + 16'h0C, tmp, rr);
      check(tmp[31:16] === 16'd2 && tmp[15:0] === 16'd0, "axi_wstrb_ue_preserved");

      // Partial write to CSR must still return SLVERR
      axi_wr_strb(CSR_BASE + 16'h08, 32'h0000_0055, 4'b0001, 2'd0, b_resp);
      check(b_resp === 2'b10, "axi_wstrb_partial_csr_slverr");
    end

    // 8. Phase 6: Randomized AXI4-Lite ordering, backpressure (bready/rready), and WSTRB
    begin : b_axi_rand
      integer rseed, it, ord, bwait, rwait, bad_r, widx;
      reg [31:0] amodel [0:15];
      reg [31:0] wd, rd_v, exp_v;
      reg [3:0]  ws;
      reg [1:0]  br, rr2;
      rseed = 424242;
      bad_r = 0;
      axi_wr(CSR_BASE + 16'h00, 32'h0000_0032, 2'd0);
      axi_wr(CSR_BASE + 16'h2C, 32'd0, 2'd0);
      for (it = 0; it < 16; it = it + 1) begin
        amodel[it] = 32'h0102_0304 ^ (it * 32'h1111_0001);
        axi_wr(it[15:0] << 2, amodel[it], 2'd0);
      end
      for (it = 0; it < 120; it = it + 1) begin
        widx  = ($random(rseed) & 32'h7FFFFFFF) % 16;
        ord   = ($random(rseed) & 32'h7FFFFFFF) % 3;
        ws    = $random(rseed) & 4'hF;
        wd    = $random(rseed);
        bwait = ($random(rseed) & 32'h7FFFFFFF) % 4;
        rwait = ($random(rseed) & 32'h7FFFFFFF) % 4;
        if (it & 1) begin
          bready = 1'b0;
          axi_wr_strb(widx[15:0] << 2, wd, ws, ord[1:0], br);
          // Hold bvalid under bready=0 backpressure and assert bresp stability
          repeat (bwait) begin
            @(posedge clk);
            if (!bvalid || bresp !== br) bad_r = bad_r + 1;
          end
          @(negedge clk); bready = 1'b1;
          @(posedge clk);
          amodel[widx] = {ws[3] ? wd[31:24] : amodel[widx][31:24],
                          ws[2] ? wd[23:16] : amodel[widx][23:16],
                          ws[1] ? wd[15:8]  : amodel[widx][15:8],
                          ws[0] ? wd[7:0]   : amodel[widx][7:0]};
          if (br !== 2'b00) bad_r = bad_r + 1;
        end else begin
          rready = 1'b0;
          axi_rd(widx[15:0] << 2, rd_v, rr2);
          exp_v = amodel[widx];
          // Hold rvalid under rready=0 backpressure and assert rdata/rresp stability
          repeat (rwait) begin
            @(posedge clk);
            if (!rvalid || rresp !== rr2 || rdata !== rd_v) bad_r = bad_r + 1;
          end
          @(negedge clk); rready = 1'b1;
          @(posedge clk);
          if (rr2 !== 2'b00 || rd_v !== exp_v) bad_r = bad_r + 1;
        end
      end
      bready = 1'b1; rready = 1'b1;
      check(bad_r == 0, "axi_rand_order_backpressure_120");
    end

    $display("SUMMARY: memshield_axil passed=%0d failed=%0d", pass_cnt, fail_cnt);
    if (fail_cnt != 0) $fatal(1, "AXI4-Lite testbench failed");
    $finish;
  end
endmodule
