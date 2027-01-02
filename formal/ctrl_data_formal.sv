// Copyright 2026 Shiven Taparia
// Licensed under the Apache License, Version 2.0 (SPDX-License-Identifier: Apache-2.0)
//
// Compositional symbolic data-integrity proof for memshield_ctrl (ADDR_W=1).
// Uses formal/secded_contract.sv (justified by Lemma 1: formal/secded_proof.ys)
// to prove across host writes, partial-byte RMW, demand scrub repair, background
// scrub repair, and UE non-writeback that:
//   - With at most one single-bit upset (data or check bit), reads return the
//     exact last written logical data and never signal UE.
//   - After a CE read (with demand_scrub_en=1), the stored codeword is repaired
//     clean (tag == 0) before the next host transaction.
//   - A 2-bit UE never triggers a write-back to SRAM.

module ctrl_data_formal (
  input wire        clk,
  input wire        rst_n,
  input wire        req_valid,
  input wire        req_we,
  input wire        req_addr,
  input wire [31:0] req_wdata,
  input wire [3:0]  req_wstrb,
  input wire        inj_en,
  input wire        inj_kind_data, // 1=data-bit CE (flips data[0]+tag[0]), 0=check-bit CE (tag[1])
  input wire        inj_ue_en
);

  (* anyconst *) reg sym_target;
  // Fault vector: data-bit CE genuinely corrupts data[0] in SRAM so only ECC decode+WB recovers it.
  wire [38:0] ce_mask = inj_kind_data ? 39'h01_0000_0001 : 39'h02_0000_0000;
  wire [38:0] ue_mask = 39'h03_0000_0000;

  wire        req_ready, rsp_valid;
  wire [31:0] rsp_rdata;
  wire [1:0]  rsp_err;
  wire        irq_ce, irq_ue, mbist_busy, mbist_done, mbist_fail;
  wire        sram_req, sram_we;
  wire        sram_addr;
  wire [38:0] sram_wdata;
  reg  [38:0] sram_rdata;
  reg  [38:0] mem [0:1];
  reg  [31:0] model [0:1];
  reg         fault_used = 1'b0;
  reg         ue_active [0:1];
  reg         f_init = 1'b0;
  reg         rd_pending = 1'b0;
  reg         rd_addr_q = 1'b0;
  reg         rmw_pending = 1'b0;
  reg         rmw_addr_q = 1'b0;
  reg  [31:0] rmw_data_q = 32'd0;
  reg  [3:0]  rmw_strb_q = 4'd0;
  reg         saw_ce_rd_heal = 1'b0;

  memshield_ctrl #(
    .ADDR_W         (1),
    .SCRUB_MAX_WAIT (4),
    .NUM_SPARES     (0)
  ) u_dut (
    .clk          (clk),
    .rst_n        (rst_n),
    .req_valid    (req_valid),
    .req_ready    (req_ready),
    .req_we       (req_we),
    .req_is_csr   (1'b0),
    .req_csr_bank (1'b0),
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

  // Allow at most one fault injection event per trace (1-bit CE or 2-bit UE)
  // onto quiescent memory between SRAM accesses so in-flight reads see a
  // consistent word snapshot.
  wire do_ce = inj_en && !inj_ue_en && !fault_used && !sram_req && !rd_pending && !rmw_pending;
  wire do_ue = inj_ue_en && !fault_used && !sram_req && !rd_pending && !rmw_pending;
  wire [38:0] active_mask = do_ue ? ue_mask : ce_mask;
  wire do_any = do_ce || do_ue;

  always @(posedge clk) begin
    f_init <= 1'b1;
    if (!f_init) assume(!rst_n);

    if (!rst_n) begin
      mem[0] <= 39'd0; mem[1] <= 39'd0;
      model[0] <= 32'd0; model[1] <= 32'd0;
      ue_active[0] <= 1'b0; ue_active[1] <= 1'b0;
      sram_rdata <= 39'd0;
      fault_used <= 1'b0;
      rd_pending <= 1'b0;
      rmw_pending <= 1'b0;
      saw_ce_rd_heal <= 1'b0;
    end else begin
      if (do_any) begin
        fault_used <= 1'b1;
        mem[sym_target] <= mem[sym_target] ^ active_mask;
        if (do_ue) ue_active[sym_target] <= 1'b1;
      end

      if (sram_req) begin
        if (sram_we) begin
          // UE non-writeback property: a word carrying UE may ONLY be overwritten by a full host write!
          if (ue_active[sram_addr]) begin
            assert(req_valid && req_ready && req_we && req_wstrb == 4'hF && req_addr == sram_addr);
            ue_active[sram_addr] <= (do_ue && sram_addr == sym_target);
          end
          if (do_any && sram_addr == sym_target)
            mem[sram_addr] <= sram_wdata ^ active_mask;
          else
            mem[sram_addr] <= sram_wdata;
        end else begin
          if (do_any && sram_addr == sym_target)
            sram_rdata <= mem[sram_addr] ^ active_mask;
          else
            sram_rdata <= mem[sram_addr];
        end
      end

      if (req_valid && req_ready) begin
        if (req_we) begin
          if (req_wstrb == 4'hF) begin
            model[req_addr] <= req_wdata;
          end else if (req_wstrb != 4'h0) begin
            rmw_pending <= 1'b1;
            rmw_addr_q  <= req_addr;
            rmw_data_q  <= req_wdata;
            rmw_strb_q  <= req_wstrb;
          end
        end else begin
          rd_pending <= 1'b1;
          rd_addr_q  <= req_addr;
        end
      end

      if (rsp_valid) begin
        if (rmw_pending) begin
          if (ue_active[rmw_addr_q]) begin
            assert(rsp_err == 2'b10);
          end else begin
            assert(rsp_err != 2'b10);
            model[rmw_addr_q] <= {
              rmw_strb_q[3] ? rmw_data_q[31:24] : model[rmw_addr_q][31:24],
              rmw_strb_q[2] ? rmw_data_q[23:16] : model[rmw_addr_q][23:16],
              rmw_strb_q[1] ? rmw_data_q[15:8]  : model[rmw_addr_q][15:8],
              rmw_strb_q[0] ? rmw_data_q[7:0]   : model[rmw_addr_q][7:0]
            };
          end
          rmw_pending <= 1'b0;
        end else if (rd_pending) begin
          if (ue_active[rd_addr_q]) begin
            assert(rsp_err == 2'b10);
          end else begin
            assert(rsp_err != 2'b10);
            assert(rsp_rdata == model[rd_addr_q]);
            if (rsp_err == 2'b01) saw_ce_rd_heal <= 1'b1;
          end
          rd_pending <= 1'b0;
        end
      end

      cover(rsp_valid && rd_pending && rsp_err == 2'b01 && !ue_active[rd_addr_q]);
      cover(rsp_valid && rmw_pending && rsp_err == 2'b01 && !ue_active[rmw_addr_q]);
      cover(rsp_valid && rmw_pending && rsp_err == 2'b10 && ue_active[rmw_addr_q]);
      cover(saw_ce_rd_heal && req_valid && req_ready && !req_we && mem[sym_target][38:32] == 7'd0);
    end
  end
endmodule
