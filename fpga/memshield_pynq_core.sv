// Copyright 2026 Shiven Taparia
// Licensed under the Apache License, Version 2.0 (SPDX-License-Identifier: Apache-2.0)
//
// Standalone PL-only PYNQ-Z2 demo platform for MemShield (4 KiB ECC BRAM:
// 1,024 x 39-bit = 32-bit data + 7-bit OpenTitan SECDED ECC in Block RAM).
//
// Controls (zero external wiring required):
//   btn[0]  : Reset (active high, synchronized)
//   sw[1:0] : Fault injection mode:
//               00 = Clean (no fault)
//               01 = 1-bit SEU (data bit 11, word 9) -> ECC corrects + scrub heals
//               10 = 2-bit MBU (bits 0 & 1, word 9)  -> UE detected, no write-back
//               11 = Persistent stuck-at-1 (ECC check bit 35, word 9) -> MBIST fails
//   btn[1]  : Run Write -> Fault -> Read #1 -> Read #2 demo sequence on word 9
//   btn[2]  : Run full 1,024-word March C- MBIST (honors sw==11 stuck-at inject)
//   btn[3]  : Clear alerts/counters and trigger full 1,024-word background scrub sweep
//
// Indicators:
//   led[0]  : Heartbeat (~1.5 Hz at 100 MHz -> PLL locked & clock alive)
//   led[1]  : Last btn[1] demo check PASSED (matches expected CE/UE/heal behavior)
//   led[2]  : MBIST DONE
//   led[3]  : MBIST PASS (lit when mbist_done && !mbist_fail)
//   LD4 RGB : ECC health (Green = clean, Yellow = CE corrected, Red = UE detected)
//   LD5 RGB : MBIST/Scrub (Blue = busy flash, Green = pass, Red = fail)

module memshield_pynq_core #(
  parameter integer ADDR_W   = 10,
  parameter integer SIM_FAST = 0
) (
  input  wire       clk,
  input  wire       reset,
  input  wire [3:1] btn,
  input  wire [1:0] sw,
  output wire [3:0] led,
  output wire       led4_r,
  output wire       led4_g,
  output wire       led4_b,
  output wire       led5_r,
  output wire       led5_g,
  output wire       led5_b
);

  localparam [ADDR_W-1:0] DEMO_ADDR  = {{(ADDR_W-4){1'b0}}, 4'd9};
  localparam [31:0]       DEMO_DATA  = 32'hCAFE_BABE;
  localparam [3:0]        CSR_CTRL   = 4'h0;
  localparam [3:0]        CSR_INJ_LO = 4'h9;
  localparam [3:0]        CSR_INJ_HI = 4'hA;
  localparam [3:0]        CSR_INJ_C  = 4'hB;

  localparam integer DB_BITS = (SIM_FAST != 0) ? 2 : 19;
  localparam integer VIS_LEN = (SIM_FAST != 0) ? 8 : 25_000_000;

  wire rst_n = ~reset;

  // Synchronize asynchronous board inputs
  (* ASYNC_REG = "TRUE" *) reg [3:1] btn_s1, btn_s2;
  (* ASYNC_REG = "TRUE" *) reg [1:0] sw_s1,  sw_s2;
  always @(posedge clk) begin
    if (!rst_n) begin
      btn_s1 <= 3'b000; btn_s2 <= 3'b000;
      sw_s1  <= 2'b00;  sw_s2  <= 2'b00;
    end else begin
      btn_s1 <= btn;    btn_s2 <= btn_s1;
      sw_s1  <= sw;     sw_s2  <= sw_s1;
    end
  end

  // Button debounce + rising-edge detector
  reg [DB_BITS-1:0] db_cnt [1:3];
  reg [3:1]         btn_clean, btn_prev;
  integer bi;
  always @(posedge clk) begin
    if (!rst_n) begin
      btn_clean <= 3'b000;
      btn_prev  <= 3'b000;
      for (bi = 1; bi <= 3; bi = bi + 1) db_cnt[bi] <= {DB_BITS{1'b0}};
    end else begin
      btn_prev <= btn_clean;
      for (bi = 1; bi <= 3; bi = bi + 1) begin
        if (btn_s2[bi] == btn_clean[bi]) begin
          db_cnt[bi] <= {DB_BITS{1'b0}};
        end else if (&db_cnt[bi]) begin
          btn_clean[bi] <= btn_s2[bi];
          db_cnt[bi]    <= {DB_BITS{1'b0}};
        end else begin
          db_cnt[bi] <= db_cnt[bi] + {{(DB_BITS-1){1'b0}}, 1'b1};
        end
      end
    end
  end

  wire pulse_demo  = btn_clean[1] & ~btn_prev[1];
  wire pulse_mbist = btn_clean[2] & ~btn_prev[2];
  wire pulse_scrub = btn_clean[3] & ~btn_prev[3];

  // MemShield controller + Block RAM
  reg              req_valid;
  wire             req_ready;
  reg              req_we;
  reg              req_is_csr;
  reg [ADDR_W-1:0] req_addr;
  reg [31:0]       req_wdata;
  wire             rsp_valid;
  wire [31:0]      rsp_rdata;
  wire [1:0]       rsp_err;
  wire             irq_ce, irq_ue, mbist_busy, mbist_done, mbist_fail;

  wire              sram_req, sram_we;
  wire [ADDR_W-1:0] sram_addr;
  wire [38:0]       sram_wdata, sram_rdata;

  memshield_ctrl #(
    .ADDR_W     (ADDR_W),
    .NUM_SPARES (0)
  ) u_ctrl (
    .clk        (clk),
    .rst_n      (rst_n),
    .req_valid  (req_valid),
    .req_ready  (req_ready),
    .req_we     (req_we),
    .req_is_csr (req_is_csr),
    .req_csr_bank (1'b0),
    .req_addr   (req_addr),
    .req_wdata  (req_wdata),
    .req_wstrb  (4'hF),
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

  memshield_sram_bram #(
    .ADDR_W (ADDR_W),
    .DATA_W (39)
  ) u_sram (
    .clk   (clk),
    .req   (sram_req),
    .we    (sram_we),
    .addr  (sram_addr),
    .wdata (sram_wdata),
    .rdata (sram_rdata)
  );

  // Sequencer FSM (auto-runs clean 1,024-word March C- at boot)
  localparam [3:0] S_IDLE       = 4'd0;
  localparam [3:0] S_TXN_WAIT   = 4'd1;
  localparam [3:0] S_BOOT_CLR   = 4'd2;
  localparam [3:0] S_BOOT_MBIST = 4'd3;
  localparam [3:0] S_MBIST_WAIT = 4'd4;
  localparam [3:0] S_DEMO_MLO   = 4'd5;
  localparam [3:0] S_DEMO_MHI   = 4'd6;
  localparam [3:0] S_DEMO_INJ   = 4'd7;
  localparam [3:0] S_DEMO_WR    = 4'd8;
  localparam [3:0] S_DEMO_RD1   = 4'd9;
  localparam [3:0] S_DEMO_GAP   = 4'd10;
  localparam [3:0] S_DEMO_RD2   = 4'd11;
  localparam [3:0] S_DEMO_EVAL  = 4'd12;
  localparam [3:0] S_MBIST_INJ  = 4'd13;
  localparam [3:0] S_MBIST_GO   = 4'd14;
  localparam [3:0] S_SCRUB_GO   = 4'd15;

  reg [3:0]  st_q, ret_st_q;
  reg [1:0]  mode_q;
  reg [31:0] r1_data_q, r2_data_q;
  reg [1:0]  r1_err_q, r2_err_q;
  reg        demo_pass_q;
  reg        mbist_seen_busy_q;
  reg [2:0]  gap_q;
  reg        pend_demo_q, pend_mbist_q, pend_scrub_q;

  // Visible heartbeat & activity stretcher
  reg [25:0] hb_cnt_q;
  reg [24:0] vis_cnt_q;
  always @(posedge clk) begin
    if (!rst_n) begin
      hb_cnt_q  <= 26'd0;
      vis_cnt_q <= 25'd0;
    end else begin
      hb_cnt_q <= hb_cnt_q + 26'd1;
      if (mbist_busy || st_q == S_SCRUB_GO || pulse_scrub) begin
        vis_cnt_q <= VIS_LEN[24:0];
      end else if (vis_cnt_q != 25'd0) begin
        vis_cnt_q <= vis_cnt_q - 25'd1;
      end
    end
  end

  wire busy_vis = mbist_busy || (vis_cnt_q != 25'd0);

  // Stuck-at-1 on ECC check bit 35 at word 9 (0x6300_090B)
  localparam [31:0] INJ_SA_ECC35 = 32'h6300_090B;
  // Write-path one-shot XOR at word 9 (addr_match=1, arm=1, mode=01 -> 0x090D)
  localparam [31:0] INJ_WR_WORD9 = 32'h0000_090D;

  task issue_txn(
    input        t_csr,
    input        t_we,
    input [ADDR_W-1:0] t_addr,
    input [31:0] t_wdata,
    input [3:0]  t_next
  );
    begin
      req_valid  <= 1'b1;
      req_is_csr <= t_csr;
      req_we     <= t_we;
      req_addr   <= t_addr;
      req_wdata  <= t_wdata;
      ret_st_q   <= t_next;
      st_q       <= S_TXN_WAIT;
    end
  endtask

  always @(posedge clk) begin
    if (!rst_n) begin
      st_q              <= S_BOOT_CLR;
      ret_st_q          <= S_IDLE;
      mode_q            <= 2'b00;
      req_valid         <= 1'b0;
      req_is_csr        <= 1'b0;
      req_we            <= 1'b0;
      req_addr          <= {ADDR_W{1'b0}};
      req_wdata         <= 32'd0;
      r1_data_q         <= 32'd0;
      r2_data_q         <= 32'd0;
      r1_err_q          <= 2'b00;
      r2_err_q          <= 2'b00;
      demo_pass_q       <= 1'b0;
      mbist_seen_busy_q <= 1'b0;
      gap_q             <= 3'd0;
      pend_demo_q       <= 1'b0;
      pend_mbist_q      <= 1'b0;
      pend_scrub_q      <= 1'b0;
    end else begin
      if (pulse_demo)  pend_demo_q  <= 1'b1;
      if (pulse_mbist) pend_mbist_q <= 1'b1;
      if (pulse_scrub) pend_scrub_q <= 1'b1;

      case (st_q)
        S_TXN_WAIT: begin
          if (req_valid && req_ready) begin
            req_valid <= 1'b0;
          end
          if (rsp_valid) begin
            if (ret_st_q == S_DEMO_GAP) begin
              r1_data_q <= rsp_rdata;
              r1_err_q  <= rsp_err;
              gap_q     <= 3'd4;
            end else if (ret_st_q == S_DEMO_EVAL) begin
              r2_data_q <= rsp_rdata;
              r2_err_q  <= rsp_err;
            end
            st_q <= ret_st_q;
          end
        end

        S_BOOT_CLR: begin
          // Disarm injector and clear status, then auto-run March C- on all 1,024 words
          issue_txn(1'b1, 1'b1, {{(ADDR_W-4){1'b0}}, CSR_INJ_C}, 32'd0, S_BOOT_MBIST);
        end

        S_BOOT_MBIST: begin
          mbist_seen_busy_q <= 1'b0;
          issue_txn(1'b1, 1'b1, {{(ADDR_W-4){1'b0}}, CSR_CTRL}, 32'h0000_0036, S_MBIST_WAIT);
        end

        S_MBIST_WAIT: begin
          if (mbist_busy) mbist_seen_busy_q <= 1'b1;
          if (mbist_seen_busy_q && mbist_done && !mbist_busy) begin
            st_q <= S_IDLE;
          end
        end

        S_IDLE: begin
          if (pend_scrub_q) begin
            pend_scrub_q <= 1'b0;
            issue_txn(1'b1, 1'b1, {{(ADDR_W-4){1'b0}}, CSR_INJ_C},
                      (sw_s2 == 2'b11) ? INJ_SA_ECC35 : 32'd0, S_SCRUB_GO);
          end else if (pend_mbist_q) begin
            pend_mbist_q <= 1'b0;
            mode_q       <= sw_s2;
            st_q         <= S_MBIST_INJ;
          end else if (pend_demo_q) begin
            pend_demo_q <= 1'b0;
            mode_q      <= sw_s2;
            issue_txn(1'b1, 1'b1, {{(ADDR_W-4){1'b0}}, CSR_CTRL}, 32'h0000_0032, S_DEMO_MLO);
          end
        end

        S_SCRUB_GO: begin
          // clr_alerts | clr_counters | scrub_once | demand_scrub_en=1
          issue_txn(1'b1, 1'b1, {{(ADDR_W-4){1'b0}}, CSR_CTRL}, 32'h0000_003A, S_IDLE);
        end

        S_MBIST_INJ: begin
          issue_txn(1'b1, 1'b1, {{(ADDR_W-4){1'b0}}, CSR_INJ_C},
                    (mode_q == 2'b11) ? INJ_SA_ECC35 : 32'd0, S_MBIST_GO);
        end

        S_MBIST_GO: begin
          mbist_seen_busy_q <= 1'b0;
          issue_txn(1'b1, 1'b1, {{(ADDR_W-4){1'b0}}, CSR_CTRL}, 32'h0000_0036, S_MBIST_WAIT);
        end

        S_DEMO_MLO: begin
          issue_txn(1'b1, 1'b1, {{(ADDR_W-4){1'b0}}, CSR_INJ_LO},
                    (mode_q == 2'b01) ? (32'd1 << 11) :
                    (mode_q == 2'b10) ? 32'h0000_0003 : 32'd0, S_DEMO_MHI);
        end

        S_DEMO_MHI: begin
          issue_txn(1'b1, 1'b1, {{(ADDR_W-4){1'b0}}, CSR_INJ_HI}, 32'd0, S_DEMO_INJ);
        end

        S_DEMO_INJ: begin
          issue_txn(1'b1, 1'b1, {{(ADDR_W-4){1'b0}}, CSR_INJ_C},
                    (mode_q == 2'b01 || mode_q == 2'b10) ? INJ_WR_WORD9 :
                    (mode_q == 2'b11) ? INJ_SA_ECC35 : 32'd0, S_DEMO_WR);
        end

        S_DEMO_WR: begin
          issue_txn(1'b0, 1'b1, DEMO_ADDR,
                    (mode_q == 2'b11) ? 32'd0 : DEMO_DATA, S_DEMO_RD1);
        end

        S_DEMO_RD1: begin
          issue_txn(1'b0, 1'b0, DEMO_ADDR, 32'd0, S_DEMO_GAP);
        end

        S_DEMO_GAP: begin
          if (gap_q == 3'd0) st_q <= S_DEMO_RD2;
          else gap_q <= gap_q - 3'd1;
        end

        S_DEMO_RD2: begin
          issue_txn(1'b0, 1'b0, DEMO_ADDR, 32'd0, S_DEMO_EVAL);
        end

        S_DEMO_EVAL: begin
          case (mode_q)
            2'b00: demo_pass_q <= (r1_data_q == DEMO_DATA) && (r1_err_q == 2'b00) &&
                                  (r2_data_q == DEMO_DATA) && (r2_err_q == 2'b00);
            2'b01: demo_pass_q <= (r1_data_q == DEMO_DATA) && (r1_err_q == 2'b01) &&
                                  (r2_data_q == DEMO_DATA) && (r2_err_q == 2'b00);
            2'b10: demo_pass_q <= (r1_err_q == 2'b10) && (r2_err_q == 2'b10);
            2'b11: demo_pass_q <= (r1_data_q == 32'd0) && (r1_err_q == 2'b01) &&
                                  (r2_data_q == 32'd0) && (r2_err_q == 2'b01);
          endcase
          st_q <= S_IDLE;
        end

        default: st_q <= S_IDLE;
      endcase
    end
  end

  // Gentle 25% PWM dimming on hardware RGB LEDs (PYNQ-Z2 RGBs are very bright)
  wire rgb_en = (SIM_FAST != 0) ? 1'b1 : (hb_cnt_q[9:8] == 2'b00);

  assign led[0] = (SIM_FAST != 0) ? hb_cnt_q[2] : hb_cnt_q[25];
  assign led[1] = demo_pass_q;
  assign led[2] = mbist_done;
  assign led[3] = mbist_done & ~mbist_fail;

  // LD4: ECC Health (Green = clean, Yellow = CE corrected, Red = UE detected)
  assign led4_r = rgb_en & (irq_ue | irq_ce);
  assign led4_g = rgb_en & ~irq_ue;
  assign led4_b = 1'b0;

  // LD5: MBIST / Scrubber status (Blue = busy, Green = pass, Red = fail)
  assign led5_b = rgb_en & busy_vis;
  assign led5_r = rgb_en & ~busy_vis & mbist_done & mbist_fail;
  assign led5_g = rgb_en & ~busy_vis & mbist_done & ~mbist_fail;

endmodule

