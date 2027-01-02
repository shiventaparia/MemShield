// Copyright 2026 Shiven Taparia
// Licensed under the Apache License, Version 2.0 (SPDX-License-Identifier: Apache-2.0)
//
// MemShield ECC + March C- MBIST + Autonomous Scrubbing Memory Controller.
//
// Integrates:
//   - OpenTitan prim_secded_39_32_enc / prim_secded_39_32_dec (single shared pair)
//   - memshield_mbist    (canonical 6-element 10N March C- on full 39-bit words)
//   - memshield_scrubber (host-priority periodic & one-shot background scrubbing)
//   - Programmable fault injector (one-shot write/read XOR, persistent stuck-at)
//   - Saturating 16-bit error/scrub counters and last-error syndrome diagnostics
//
// Microarchitectural invariants:
//   1. Single-port SRAM ownership is strictly mutually exclusive (FSM state).
//   2. On single-bit CE (err == 2'b01): data is corrected; re-encoding happens
//      on the following cycle (dec and enc are never cascaded in one cycle).
//   3. On double-bit UE (err == 2'b10): NO write-back ever occurs; sticky
//      ue_alert / irq_ue asserts and ue_cnt saturates without wrapping.
//   4. Scrub repair write-back completes atomically before accepting new host
//      requests, eliminating stale-writeback races against concurrent host writes.

module memshield_ctrl #(
  parameter integer ADDR_W         = 4,
  parameter integer SCRUB_MAX_WAIT = 64,
  parameter integer NUM_SPARES     = 2
) (
  input  wire              clk,
  input  wire              rst_n,

  // Host command interface (valid/ready handshake)
  input  wire              req_valid,
  output wire              req_ready,
  input  wire              req_we,
  input  wire              req_is_csr,
  input  wire              req_csr_bank,
  input  wire [ADDR_W-1:0] req_addr,
  input  wire [31:0]       req_wdata,
  input  wire [3:0]        req_wstrb,

  // Host response interface (1-cycle pulse on completion)
  output reg               rsp_valid,
  output reg  [31:0]       rsp_rdata,
  output reg  [1:0]        rsp_err,

  // Status / interrupt outputs (all driven by registers)
  output wire              irq_ce,
  output wire              irq_ue,
  output wire              mbist_busy,
  output wire              mbist_done,
  output wire              mbist_fail,

  // Single-port 39-bit SRAM interface (1-cycle synchronous read latency)
  output reg                   sram_req,
  output reg                   sram_we,
  output reg  [((NUM_SPARES > 0) ? $clog2((1 << ADDR_W) + NUM_SPARES) : ADDR_W)-1:0] sram_addr,
  output reg  [38:0]           sram_wdata,
  input  wire [38:0]           sram_rdata
);

  localparam integer DEPTH      = (1 << ADDR_W);
  localparam integer PHY_DEPTH  = DEPTH + NUM_SPARES;
  localparam integer PHY_ADDR_W = (NUM_SPARES > 0) ? $clog2(PHY_DEPTH) : ADDR_W;
  localparam [PHY_ADDR_W-1:0] MAIN_LAST_PHY  = DEPTH[PHY_ADDR_W-1:0] - {{(PHY_ADDR_W-1){1'b0}}, 1'b1};
  localparam [PHY_ADDR_W-1:0] SPARE_BASE_PHY = DEPTH[PHY_ADDR_W-1:0];
  localparam [PHY_ADDR_W-1:0] SPARE_LAST_PHY = PHY_DEPTH[PHY_ADDR_W-1:0] - {{(PHY_ADDR_W-1){1'b0}}, 1'b1};

  // Controller FSM states
  localparam [2:0] ST_IDLE         = 3'd0;
  localparam [2:0] ST_HOST_RD_WAIT = 3'd1;
  localparam [2:0] ST_DEMAND_WB    = 3'd2;
  localparam [2:0] ST_SCRUB_WAIT    = 3'd3;
  localparam [2:0] ST_SCRUB_WB      = 3'd4;
  localparam [2:0] ST_MBIST         = 3'd5;
  localparam [2:0] ST_HOST_RMW_WAIT = 3'd6;

  // CSR offsets (req_addr[3:0] when req_is_csr == 1'b1)
  localparam [3:0] CSR_CTRL            = 4'h0;
  localparam [3:0] CSR_STATUS          = 4'h1;
  localparam [3:0] CSR_SCRUB_INTERVAL  = 4'h2;
  localparam [3:0] CSR_ERR_CNT         = 4'h3;
  localparam [3:0] CSR_SCRUB_CNT       = 4'h4;
  localparam [3:0] CSR_LAST_ERR        = 4'h5;
  localparam [3:0] CSR_MBIST_FAIL_INFO = 4'h6;
  localparam [3:0] CSR_MBIST_MASK_LO   = 4'h7;
  localparam [3:0] CSR_MBIST_MASK_HI   = 4'h8;
  localparam [3:0] CSR_INJ_MASK_LO     = 4'h9;
  localparam [3:0] CSR_INJ_MASK_HI     = 4'hA;
  localparam [3:0] CSR_INJ_CTRL        = 4'hB;
  localparam [3:0] CSR_INJ_COUNT       = 4'hC;
  localparam [3:0] CSR_VERSION         = 4'hD;
  localparam [3:0] CSR_CONFIG          = 4'hE;
  localparam [3:0] CSR_RAW_ECC_LAST    = 4'hF;

  // Extended CSR bank 1 ({req_csr_bank, req_addr[3:0]} -> 5'h10..5'h1F; AXI 0x1080..0x10BC)
  localparam [4:0] CSR_BISR_CTRL       = 5'h10;
  localparam [4:0] CSR_BISR_STATUS     = 5'h11;
  localparam [4:0] CSR_BISR_ENTRY      = 5'h12;
  localparam [4:0] CSR_BISR_CAPS       = 5'h13;
  localparam [4:0] CSR_MBIST_CTRL_EXT  = 5'h14;
  localparam [4:0] CSR_MBIST_STAT_EXT  = 5'h15;
  localparam [4:0] CSR_MBIST_MARCH_CYC = 5'h16;
  localparam [4:0] CSR_MBIST_INIT_CYC  = 5'h17;
  localparam [4:0] CSR_SCRUB_CTRL_EXT  = 5'h18;
  localparam [4:0] CSR_SCRUB_STAT_EXT  = 5'h19;
  localparam [4:0] CSR_SCRUB_ERR_TRACK = 5'h1A;
  localparam [4:0] CSR_IRQ_MASK        = 5'h1B;
  localparam [4:0] CSR_SCRUB_DEFER_MAX = 5'h1D;
  localparam [4:0] CSR_VERSION_EXT     = 5'h1F;

  // Fault injection modes
  localparam [1:0] INJ_OFF      = 2'b00;
  localparam [1:0] INJ_WR_ONCE  = 2'b01;
  localparam [1:0] INJ_RD_ONCE  = 2'b10;
  localparam [1:0] INJ_STUCK_AT = 2'b11;

  // Version tags: legacy v1.0 retained on 0x0D, v2.0 capability tag on 0x1F
  localparam [31:0] VERSION_WORD     = 32'h4D53_0100;
  localparam [31:0] VERSION_EXT_WORD = 32'h4D53_0200;

  // State and configuration registers
  reg [2:0]        state_q;
  reg              scrub_en_q;
  reg              demand_scrub_en_q;
  reg [2:0]        mbist_bg_sel_q;
  reg              mbist_all_bg_q;
  reg [15:0]       scrub_interval_q;

  // Saturating telemetry counters
  reg [15:0]       ce_cnt_q;
  reg [15:0]       ue_cnt_q;
  reg [15:0]       scrub_fix_cnt_q;
  reg [15:0]       scrub_pass_cnt_q;
  reg [15:0]       inj_cnt_q;

  // Alerts and last-error diagnostic capture
  reg              ce_alert_q;
  reg              ue_alert_q;
  reg [1:0]        last_err_type_q;
  reg [6:0]        last_syndrome_q;
  reg [ADDR_W-1:0] last_err_addr_q;
  reg              last_err_from_scrub_q;
  reg [6:0]        raw_ecc_last_q;

  // Fault injection configuration
  reg [38:0]       inj_mask_q;
  reg [1:0]        inj_mode_q;
  reg              inj_addr_match_q;
  reg              inj_arm_q;
  reg [15:0]       inj_addr_q;
  reg              inj_addr_hi_ok_q;
  reg [5:0]        inj_bit_q;
  reg              inj_sa_val_q;
  reg              inj_bit_valid_q;
  reg [38:0]       sa_bit_mask_q;

  // Pipeline / write-back holding registers (pre-decoded read-path fault match
  // keeps 16-bit address compare and 39-bit shift off the SRAM->SECDED critical path)
  reg [PHY_ADDR_W-1:0] sram_addr_q;
  reg [ADDR_W-1:0]     log_addr_q;
  reg                  sa_addr_hit_q;
  reg                  inj_rd_match_q;
  reg [PHY_ADDR_W-1:0] wb_addr_q;
  reg [31:0]           wb_data_q;
  reg                  wb_is_fix_q;
  reg [31:0]           rmw_wdata_q;
  reg [3:0]            rmw_wstrb_q;

  // BISR configuration and active MBIST test mode registers
  reg                  bisr_en_q;
  reg                  bisr_auto_alloc_q;
  reg [3:0]            bisr_tbl_idx_q;
  reg                  in_spare_test_q;
  reg                  verify_logical_q;

  // Scrubber & interrupt policy extensions
  reg [15:0]           ce_thresh_q;
  reg                  scrub_high_prio_q;
  reg                  adaptive_en_q;
  reg [7:0]            adaptive_min_q;
  reg                  ce_thresh_hit_q;
  reg [ADDR_W-1:0]     repeat_err_addr_q;
  reg [7:0]            repeat_err_cnt_q;
  reg                  repeat_err_flag_q;
  reg [3:0]            irq_mask_q; // [0]=ce, [1]=ue, [2]=ce_thresh, [3]=bisr_unrep (reset 4'b1000)

  // MBIST command-tracking state (prevents overlapping start false-pass)
  reg              mbist_start_rej_q;
  reg              mbist_aborted_q;
  reg [3:0]        mbist_seq_q;

  // Zero-extended helper buses for fixed-width CSR fields
  wire [15:0] last_err_addr_ext = {{(16-ADDR_W){1'b0}}, last_err_addr_q};
  wire [3:0]  csr_low;
  generate
    if (ADDR_W >= 4) begin : g_csr_lo_ge4
      assign csr_low = req_addr[3:0];
    end else begin : g_csr_lo_lt4
      assign csr_low = {{(4-ADDR_W){1'b0}}, req_addr};
    end
  endgenerate
  wire [4:0]  csr_addr_ext      = {req_csr_bank, csr_low};

  // Handshake classification (scrubber force_req or high-priority mode preempts ST_IDLE)
  wire scrub_rd_req;
  wire scrub_force_req;
  wire scrub_busy_i;
  wire [ADDR_W-1:0] scrub_addr;
  wire [15:0]       scrub_eff_interval;
  wire [15:0]       scrub_defer_max;
  wire              scrub_pass_pulse;
  wire              scrub_preempt  = scrub_force_req || (scrub_high_prio_q && scrub_rd_req);
  wire              scrub_rd_grant = (state_q == ST_IDLE) && (!req_valid || scrub_preempt) && scrub_rd_req;

  assign req_ready = ((state_q == ST_IDLE) && !scrub_preempt) || ((state_q == ST_MBIST) && req_is_csr);

  wire host_fire        = req_valid && req_ready;
  wire csr_fire         = host_fire && req_is_csr;
  wire csr_wr           = csr_fire && req_we;
  wire host_mem_rd      = (state_q == ST_IDLE) && !scrub_preempt && req_valid && !req_is_csr && !req_we;
  wire host_mem_wr      = (state_q == ST_IDLE) && !scrub_preempt && req_valid && !req_is_csr && req_we;
  wire host_mem_wr_full = host_mem_wr && (req_wstrb == 4'hF);
  wire host_mem_wr_noop = host_mem_wr && (req_wstrb == 4'h0);
  wire host_mem_wr_rmw  = host_mem_wr && (req_wstrb != 4'h0) && (req_wstrb != 4'hF);

  // Single-cycle CSR command pulses
  // Allow back-to-back mbist_start on the 1-cycle ST_MBIST exit edge (!mbist_busy)
  // so a fast host polling mbist_done && !mbist_busy can never drop a restart.
  // Reject overlapping mbist_start / verify_start / test_spares while mbist_busy==1 with rsp_err=2'b10.
  wire is_csr_ctrl      = (csr_addr_ext == {1'b0, CSR_CTRL});
  wire is_csr_bisr_ctrl = (csr_addr_ext == CSR_BISR_CTRL);
  wire cmd_bisr_clr     = csr_wr && is_csr_bisr_ctrl && req_wdata[2];
  wire req_mbist_raw    = csr_wr && is_csr_ctrl && req_wdata[2];
  wire req_mbist_verify = csr_wr && is_csr_bisr_ctrl && req_wdata[5] && (NUM_SPARES > 0);
  wire req_mbist_spare  = csr_wr && is_csr_bisr_ctrl && req_wdata[6] && (NUM_SPARES > 0);
  wire mbist_start_req  = req_mbist_raw || req_mbist_verify || req_mbist_spare;
  wire mbist_start_can  = (state_q == ST_IDLE) || ((state_q == ST_MBIST) && !mbist_busy);
  wire cmd_mbist_start  = mbist_start_req && mbist_start_can;
  wire cmd_mbist_rej    = mbist_start_req && !mbist_start_can;
  wire cmd_spare_start  = req_mbist_spare && mbist_start_can;
  wire cmd_scrub_once   = csr_wr && is_csr_ctrl && req_wdata[3] && !cmd_mbist_rej;
  wire cmd_clr_counters = csr_wr && is_csr_ctrl && req_wdata[4] && !cmd_mbist_rej;
  wire cmd_clr_alerts   = csr_wr && is_csr_ctrl && req_wdata[5] && !cmd_mbist_rej;
  wire cmd_mbist_abort  = csr_wr && is_csr_ctrl && req_wdata[6] && (state_q == ST_MBIST) && !cmd_mbist_rej;

  // Shared encoder / decoder wires
  wire [31:0] enc_data_i;
  wire [38:0] enc_data_o;
  wire [31:0] dec_data_o;
  wire [6:0]  dec_syndrome_o;
  wire [1:0]  dec_err_o;

  // MBIST wires (physical address width covers main array + spares)
  wire                  mbist_sram_req;
  wire                  mbist_sram_we;
  wire [PHY_ADDR_W-1:0] mbist_sram_addr;
  wire [38:0]           mbist_sram_wdata;
  wire [2:0]            mbist_elem;
  wire [PHY_ADDR_W-1:0] mbist_fail_addr;
  wire [2:0]            mbist_fail_elem;
  wire [38:0]           mbist_fail_mask;
  wire [11:0]           mbist_fail_cnt;
  wire                  mbist_fail_pulse;
  wire [PHY_ADDR_W-1:0] mbist_fail_pulse_addr;
  wire [2:0]            mbist_bg_cur;
  wire [2:0]            mbist_bg_last_done;
  wire                  mbist_bg_all_done;
  wire [6:0]            mbist_bg_fail_mask;
  wire [2:0]            mbist_first_fail_bg;
  wire [31:0]           mbist_march_cyc;
  wire [31:0]           mbist_init_cyc;

  // BISR wires (logical -> physical translation, BIRA allocation & metadata parity)
  // Dedicated host_phy_addr runs directly off req_addr in parallel with FSM/scrub arbitration.
  wire [ADDR_W-1:0]     bisr_log_addr = (state_q == ST_MBIST) ? mbist_sram_addr[ADDR_W-1:0] : scrub_addr;
  wire                  bisr_bypass   = (state_q == ST_MBIST) && !verify_logical_q;
  wire [PHY_ADDR_W-1:0] bisr_phy_addr;
  wire [PHY_ADDR_W-1:0] bisr_host_phy_addr;
  wire                  bisr_remapped_w;
  wire                  bisr_spares_tested, bisr_spares_pass, bisr_repairable;
  wire                  bisr_unrepairable, bisr_spare_exhausted, bisr_tbl_parity_err;
  wire                  bisr_post_repair_verified;
  wire [3:0]            bisr_spares_healthy, bisr_spares_used;
  wire [3:0]            bisr_defects_det, bisr_defects_unrep, bisr_spare_bad_mask;
  wire [31:0]           bisr_entry_rdata;

  wire [PHY_ADDR_W-1:0] mbist_eff_addr = (verify_logical_q && !in_spare_test_q)
                                         ? bisr_phy_addr : mbist_sram_addr;
  wire [15:0] mbist_fail_addr_ext = {{(16-PHY_ADDR_W){1'b0}}, mbist_fail_addr};
  wire [15:0] mbist_sram_addr_ext = {{(16-PHY_ADDR_W){1'b0}}, mbist_eff_addr};
  wire [15:0] scrub_addr_ext      = {{(16-ADDR_W){1'b0}}, scrub_addr};
  wire [15:0] repeat_err_addr_ext = {{(16-ADDR_W){1'b0}}, repeat_err_addr_q};
  wire        ce_event_pulse      = ((state_q == ST_HOST_RD_WAIT) || (state_q == ST_HOST_RMW_WAIT) ||
                                     (state_q == ST_SCRUB_WAIT)) && (dec_err_o == 2'b01);
  wire        err_event_pulse     = ((state_q == ST_HOST_RD_WAIT) || (state_q == ST_HOST_RMW_WAIT) ||
                                     (state_q == ST_SCRUB_WAIT)) && (dec_err_o != 2'b00);

  // Fault injection matching (matches PHYSICAL addresses on writes, reads, RMW, scrub, MBIST)
  wire inj_wr_match = !inj_addr_match_q || (inj_addr_hi_ok_q && (bisr_host_phy_addr == inj_addr_q[PHY_ADDR_W-1:0]));
  wire inj_wr_fire  = host_mem_wr_full && inj_arm_q && (inj_mode_q == INJ_WR_ONCE) && inj_wr_match;

  // Single shared OpenTitan SECDED(39,32) encoder and decoder
  wire sa_active    = inj_arm_q && (inj_mode_q == INJ_STUCK_AT) && inj_bit_valid_q && sa_addr_hit_q;
  wire [38:0] sram_rdata_sa = sa_active ? (inj_sa_val_q ? (sram_rdata | sa_bit_mask_q)
                                                        : (sram_rdata & ~sa_bit_mask_q))
                                        : sram_rdata;

  wire rd_wait_any  = (state_q == ST_HOST_RD_WAIT) || (state_q == ST_SCRUB_WAIT) ||
                      (state_q == ST_HOST_RMW_WAIT);
  wire inj_rd_fire  = rd_wait_any && inj_arm_q && (inj_mode_q == INJ_RD_ONCE) && inj_rd_match_q;
  wire [38:0] dec_data_i = inj_rd_fire ? (sram_rdata_sa ^ inj_mask_q) : sram_rdata_sa;

  wire [31:0] rmw_merged = {
    rmw_wstrb_q[3] ? rmw_wdata_q[31:24] : dec_data_o[31:24],
    rmw_wstrb_q[2] ? rmw_wdata_q[23:16] : dec_data_o[23:16],
    rmw_wstrb_q[1] ? rmw_wdata_q[15:8]  : dec_data_o[15:8],
    rmw_wstrb_q[0] ? rmw_wdata_q[7:0]   : dec_data_o[7:0]
  };

  wire scrub_step_done = ((state_q == ST_SCRUB_WAIT) && (dec_err_o != 2'b01)) ||
                         (state_q == ST_SCRUB_WB);

  assign enc_data_i = ((state_q == ST_DEMAND_WB) || (state_q == ST_SCRUB_WB))
                      ? wb_data_q
                      : req_wdata;

  prim_secded_39_32_enc u_secded_enc (
    .data_i (enc_data_i),
    .data_o (enc_data_o)
  );

  prim_secded_39_32_dec u_secded_dec (
    .data_i     (dec_data_i),
    .data_o     (dec_data_o),
    .syndrome_o (dec_syndrome_o),
    .err_o      (dec_err_o)
  );

  // March C- MBIST engine (operates on raw 39-bit codewords, 7 backgrounds)
  wire [PHY_ADDR_W-1:0] mbist_range_base = req_mbist_spare ? SPARE_BASE_PHY : {PHY_ADDR_W{1'b0}};
  wire [PHY_ADDR_W-1:0] mbist_range_last = req_mbist_spare ? SPARE_LAST_PHY : MAIN_LAST_PHY;
  wire                  mbist_all_bg_arg = req_mbist_spare ? 1'b0 : mbist_all_bg_q;

  wire bisr_spare_done_pulse  = (state_q == ST_MBIST) && !mbist_busy &&
                                in_spare_test_q && mbist_done && !mbist_aborted_q;
  wire bisr_verify_pass_pulse = (state_q == ST_MBIST) && !mbist_busy &&
                                verify_logical_q && !in_spare_test_q && mbist_done &&
                                !mbist_fail && !mbist_aborted_q;

  memshield_mbist #(
    .ADDR_W (PHY_ADDR_W),
    .DATA_W (39),
    .NUM_BG (7)
  ) u_mbist (
    .clk             (clk),
    .rst_n           (rst_n),
    .start           (cmd_mbist_start),
    .abort           (cmd_mbist_abort),
    .clr_status      (cmd_clr_alerts),
    .bg_sel          ((req_mbist_raw && !req_wdata[31]) ? {1'b0, req_wdata[8:7]} : mbist_bg_sel_q),
    .all_bg_en       (mbist_all_bg_arg),
    .range_en        (1'b1),
    .range_base      (mbist_range_base),
    .range_last      (mbist_range_last),
    .sram_req        (mbist_sram_req),
    .sram_we         (mbist_sram_we),
    .sram_addr       (mbist_sram_addr),
    .sram_wdata      (mbist_sram_wdata),
    .sram_rdata      (sram_rdata_sa),
    .busy            (mbist_busy),
    .done            (mbist_done),
    .fail            (mbist_fail),
    .elem            (mbist_elem),
    .fail_addr       (mbist_fail_addr),
    .fail_elem       (mbist_fail_elem),
    .fail_mask       (mbist_fail_mask),
    .fail_cnt        (mbist_fail_cnt),
    .fail_pulse      (mbist_fail_pulse),
    .fail_pulse_addr (mbist_fail_pulse_addr),
    .bg_cur          (mbist_bg_cur),
    .bg_last_done    (mbist_bg_last_done),
    .bg_all_done     (mbist_bg_all_done),
    .bg_fail_mask    (mbist_bg_fail_mask),
    .first_fail_bg   (mbist_first_fail_bg),
    .march_cyc       (mbist_march_cyc),
    .init_cyc        (mbist_init_cyc)
  );

  // Word-level BISR / BIRA engine (volatile parity-protected spare-word mapping)
  memshield_bisr #(
    .ADDR_W     (ADDR_W),
    .NUM_SPARES (NUM_SPARES),
    .PHY_ADDR_W (PHY_ADDR_W)
  ) u_bisr (
    .clk                    (clk),
    .rst_n                  (rst_n),
    .bisr_en                (bisr_en_q),
    .bisr_clr               (cmd_bisr_clr),
    .auto_alloc             (bisr_auto_alloc_q),
    .bypass                 (bisr_bypass),
    .tbl_idx                (bisr_tbl_idx_q),
    .spare_test_start       (cmd_spare_start),
    .spare_test_done        (bisr_spare_done_pulse),
    .verify_done_pass       (bisr_verify_pass_pulse),
    .mbist_fail_pulse       (mbist_fail_pulse),
    .mbist_fail_addr        (mbist_fail_pulse_addr),
    .in_spare_test          (in_spare_test_q),
    .log_addr               (bisr_log_addr),
    .phy_addr               (bisr_phy_addr),
    .remapped               (bisr_remapped_w),
    .host_log_addr          (req_addr),
    .host_phy_addr          (bisr_host_phy_addr),
    .spares_tested          (bisr_spares_tested),
    .spares_pass            (bisr_spares_pass),
    .repairable             (bisr_repairable),
    .unrepairable           (bisr_unrepairable),
    .spare_exhausted        (bisr_spare_exhausted),
    .tbl_parity_err         (bisr_tbl_parity_err),
    .post_repair_verified   (bisr_post_repair_verified),
    .spares_healthy_cnt     (bisr_spares_healthy),
    .spares_used_cnt        (bisr_spares_used),
    .defects_detected_cnt   (bisr_defects_det),
    .defects_unrepaired_cnt (bisr_defects_unrep),
    .spare_bad_mask         (bisr_spare_bad_mask),
    .entry_rdata            (bisr_entry_rdata)
  );

  // Background scrubber scheduler
  memshield_scrubber #(
    .ADDR_W         (ADDR_W),
    .SCRUB_MAX_WAIT (SCRUB_MAX_WAIT)
  ) u_scrubber (
    .clk                   (clk),
    .rst_n                 (rst_n),
    .scrub_en              (scrub_en_q),
    .scrub_once            (cmd_scrub_once),
    .pause                 (state_q == ST_MBIST),
    .interval              (scrub_interval_q),
    .adaptive_en           (adaptive_en_q),
    .adaptive_min_interval (adaptive_min_q),
    .ce_event              (ce_event_pulse),
    .rd_grant              (scrub_rd_grant),
    .step_done             (scrub_step_done),
    .rd_req                (scrub_rd_req),
    .force_req             (scrub_force_req),
    .busy                  (scrub_busy_i),
    .addr                  (scrub_addr),
    .eff_interval          (scrub_eff_interval),
    .defer_max             (scrub_defer_max),
    .pass_done             (scrub_pass_pulse)
  );

  // Registered alert outputs (masked via CSR_IRQ_MASK; bisr_unrep masked by default for compat)
  assign irq_ce = (ce_alert_q && !irq_mask_q[0]) || (ce_thresh_hit_q && !irq_mask_q[2]);
  assign irq_ue = (ue_alert_q && !irq_mask_q[1]) || (bisr_unrepairable && !irq_mask_q[3]);

  // SRAM port multiplexer (mutually exclusive by FSM state; host/scrub/verify go via BISR)
  always @(*) begin
    sram_req   = 1'b0;
    sram_we    = 1'b0;
    sram_addr  = {PHY_ADDR_W{1'b0}};
    sram_wdata = 39'd0;

    case (state_q)
      ST_IDLE: begin
        if (host_mem_wr_full) begin
          sram_req   = 1'b1;
          sram_we    = 1'b1;
          sram_addr  = bisr_host_phy_addr;
          sram_wdata = inj_wr_fire ? (enc_data_o ^ inj_mask_q) : enc_data_o;
        end else if (host_mem_rd || host_mem_wr_rmw) begin
          sram_req   = 1'b1;
          sram_we    = 1'b0;
          sram_addr  = bisr_host_phy_addr;
        end else if (scrub_rd_grant) begin
          sram_req   = 1'b1;
          sram_we    = 1'b0;
          sram_addr  = bisr_phy_addr;
        end
      end

      ST_DEMAND_WB, ST_SCRUB_WB: begin
        sram_req   = 1'b1;
        sram_we    = 1'b1;
        sram_addr  = wb_addr_q;
        sram_wdata = enc_data_o;
      end

      ST_MBIST: begin
        sram_req   = mbist_sram_req;
        sram_we    = mbist_sram_we;
        sram_addr  = mbist_eff_addr;
        sram_wdata = mbist_sram_wdata;
      end

      default: begin
        sram_req   = 1'b0;
        sram_we    = 1'b0;
        sram_addr  = {PHY_ADDR_W{1'b0}};
        sram_wdata = 39'd0;
      end
    endcase
  end

  // Combinational CSR read mux (bank 0: 0x00..0x0F, bank 1: 0x10..0x1F)
  reg [31:0] csr_rdata;
  always @(*) begin
    case (csr_addr_ext)
      {1'b0, CSR_CTRL}:            csr_rdata = {23'd0, mbist_bg_sel_q[1:0], 5'd0,
                                                demand_scrub_en_q, scrub_en_q};
      {1'b0, CSR_STATUS}:          csr_rdata = {3'd0, bisr_remapped_w, bisr_en_q,
                                                bisr_unrepairable, bisr_repairable,
                                                mbist_aborted_q, mbist_seq_q,
                                                mbist_bg_last_done, mbist_start_rej_q,
                                                inj_arm_q, mbist_elem,
                                                scrub_addr_ext[3:0], last_err_type_q,
                                                ue_alert_q, ce_alert_q, scrub_busy_i,
                                                mbist_fail, mbist_done, mbist_busy};
      {1'b0, CSR_SCRUB_INTERVAL}:  csr_rdata = {16'd0, scrub_interval_q};
      {1'b0, CSR_ERR_CNT}:         csr_rdata = {ue_cnt_q, ce_cnt_q};
      {1'b0, CSR_SCRUB_CNT}:       csr_rdata = {scrub_pass_cnt_q, scrub_fix_cnt_q};
      {1'b0, CSR_LAST_ERR}:        csr_rdata = {8'd0, last_err_addr_ext, last_err_from_scrub_q,
                                                last_syndrome_q};
      {1'b0, CSR_MBIST_FAIL_INFO}: csr_rdata = {mbist_fail_cnt, 1'b0, mbist_fail_elem,
                                                mbist_fail_addr_ext};
      {1'b0, CSR_MBIST_MASK_LO}:   csr_rdata = mbist_fail_mask[31:0];
      {1'b0, CSR_MBIST_MASK_HI}:   csr_rdata = {25'd0, mbist_fail_mask[38:32]};
      {1'b0, CSR_INJ_MASK_LO}:     csr_rdata = inj_mask_q[31:0];
      {1'b0, CSR_INJ_MASK_HI}:     csr_rdata = {25'd0, inj_mask_q[38:32]};
      {1'b0, CSR_INJ_CTRL}:        csr_rdata = {1'b0, inj_sa_val_q, inj_bit_q, inj_addr_q,
                                                4'd0, inj_arm_q, inj_addr_match_q, inj_mode_q};
      {1'b0, CSR_INJ_COUNT}:       csr_rdata = {16'd0, inj_cnt_q};
      {1'b0, CSR_VERSION}:         csr_rdata = VERSION_WORD;
      {1'b0, CSR_CONFIG}:          csr_rdata = {8'd7, 8'd32, DEPTH[15:0]};
      {1'b0, CSR_RAW_ECC_LAST}:    csr_rdata = {25'd0, raw_ecc_last_q};
      CSR_BISR_CTRL:               csr_rdata = {20'd0, bisr_tbl_idx_q, 6'd0,
                                                bisr_auto_alloc_q, bisr_en_q};
      CSR_BISR_STATUS:             csr_rdata = {bisr_spare_bad_mask, bisr_defects_unrep,
                                                bisr_defects_det, bisr_spares_used,
                                                bisr_spares_healthy, NUM_SPARES[3:0],
                                                bisr_post_repair_verified, bisr_tbl_parity_err,
                                                bisr_spare_exhausted, bisr_unrepairable,
                                                bisr_repairable, bisr_spares_pass,
                                                bisr_spares_tested, bisr_en_q};
      CSR_BISR_ENTRY:              csr_rdata = bisr_entry_rdata;
      CSR_BISR_CAPS:               csr_rdata = {6'd0, 1'b1, 1'b0, PHY_ADDR_W[7:0], 8'd0, NUM_SPARES[7:0]};
      CSR_MBIST_CTRL_EXT:          csr_rdata = {28'd0, mbist_all_bg_q, mbist_bg_sel_q};
      CSR_MBIST_STAT_EXT:          csr_rdata = {7'd0, verify_logical_q, mbist_aborted_q, (mbist_elem == 3'd6),
                                                mbist_first_fail_bg, mbist_bg_fail_mask,
                                                mbist_seq_q, mbist_start_rej_q, mbist_bg_all_done,
                                                mbist_bg_last_done, mbist_bg_cur};
      CSR_MBIST_MARCH_CYC:         csr_rdata = mbist_march_cyc;
      CSR_MBIST_INIT_CYC:          csr_rdata = mbist_init_cyc;
      CSR_SCRUB_CTRL_EXT:          csr_rdata = {adaptive_min_q, 6'd0, adaptive_en_q,
                                                scrub_high_prio_q, ce_thresh_q};
      CSR_SCRUB_STAT_EXT:          csr_rdata = {scrub_eff_interval, scrub_addr_ext};
      CSR_SCRUB_ERR_TRACK:         csr_rdata = {6'd0, repeat_err_flag_q, ce_thresh_hit_q,
                                                repeat_err_cnt_q, repeat_err_addr_ext};
      CSR_IRQ_MASK:                csr_rdata = {28'd0, irq_mask_q};
      CSR_SCRUB_DEFER_MAX:         csr_rdata = {16'd0, scrub_defer_max};
      CSR_VERSION_EXT:             csr_rdata = VERSION_EXT_WORD;
      default:                     csr_rdata = 32'd0;
    endcase
  end

  // Main sequential controller
  always @(posedge clk) begin
    if (!rst_n) begin
      state_q               <= ST_IDLE;
      scrub_en_q            <= 1'b0;
      demand_scrub_en_q     <= 1'b1;
      mbist_bg_sel_q        <= 3'd0;
      mbist_all_bg_q        <= 1'b0;
      scrub_interval_q      <= 16'd16;
      ce_cnt_q              <= 16'd0;
      ue_cnt_q              <= 16'd0;
      scrub_fix_cnt_q       <= 16'd0;
      scrub_pass_cnt_q      <= 16'd0;
      inj_cnt_q             <= 16'd0;
      ce_alert_q            <= 1'b0;
      ue_alert_q            <= 1'b0;
      last_err_type_q       <= 2'b00;
      last_syndrome_q       <= 7'd0;
      last_err_addr_q       <= {ADDR_W{1'b0}};
      last_err_from_scrub_q <= 1'b0;
      raw_ecc_last_q        <= 7'd0;
      inj_mask_q            <= 39'd0;
      inj_mode_q            <= INJ_OFF;
      inj_addr_match_q      <= 1'b0;
      inj_arm_q             <= 1'b0;
      inj_addr_q            <= 16'd0;
      inj_addr_hi_ok_q      <= 1'b1;
      inj_bit_q             <= 6'd0;
      inj_sa_val_q          <= 1'b0;
      inj_bit_valid_q       <= 1'b1;
      sa_bit_mask_q         <= 39'd1;
      sram_addr_q           <= {PHY_ADDR_W{1'b0}};
      log_addr_q            <= {ADDR_W{1'b0}};
      sa_addr_hit_q         <= 1'b0;
      inj_rd_match_q        <= 1'b0;
      wb_addr_q             <= {PHY_ADDR_W{1'b0}};
      wb_data_q             <= 32'd0;
      wb_is_fix_q           <= 1'b0;
      rmw_wdata_q           <= 32'd0;
      rmw_wstrb_q           <= 4'd0;
      bisr_en_q             <= 1'b0;
      bisr_auto_alloc_q     <= 1'b0;
      bisr_tbl_idx_q        <= 4'd0;
      in_spare_test_q       <= 1'b0;
      verify_logical_q      <= 1'b0;
      ce_thresh_q           <= 16'd0;
      scrub_high_prio_q     <= 1'b0;
      adaptive_en_q         <= 1'b0;
      adaptive_min_q        <= 8'd1;
      ce_thresh_hit_q       <= 1'b0;
      repeat_err_addr_q     <= {ADDR_W{1'b0}};
      repeat_err_cnt_q      <= 8'd0;
      repeat_err_flag_q     <= 1'b0;
      irq_mask_q            <= 4'b1000;
      mbist_start_rej_q     <= 1'b0;
      mbist_aborted_q       <= 1'b0;
      mbist_seq_q           <= 4'd0;
      rsp_valid             <= 1'b0;
      rsp_rdata             <= 32'd0;
      rsp_err               <= 2'b00;
    end else begin
      // Default single-cycle response pulse
      rsp_valid <= 1'b0;
      rsp_rdata <= 32'd0;
      rsp_err   <= 2'b00;

      // Scrub pass counter (saturating)
      if (scrub_pass_pulse && !cmd_clr_counters) begin
        if (scrub_pass_cnt_q != 16'hFFFF) begin
          scrub_pass_cnt_q <= scrub_pass_cnt_q + 16'd1;
        end
      end

      // CSR write handling (permitted in ST_IDLE and ST_MBIST)
      if (csr_fire) begin
        rsp_valid <= 1'b1;
        rsp_rdata <= csr_rdata;
        rsp_err   <= cmd_mbist_rej ? 2'b10 : 2'b00;
      end

      if (csr_wr) begin
        case (csr_addr_ext)
          {1'b0, CSR_CTRL}: begin
            if (!req_wdata[31] && !cmd_mbist_rej) begin
              scrub_en_q        <= req_wdata[0];
              demand_scrub_en_q <= req_wdata[1];
              mbist_bg_sel_q    <= {1'b0, req_wdata[8:7]};
            end
          end
          CSR_BISR_CTRL: begin
            if (!req_wdata[31] && !cmd_mbist_rej) begin
              bisr_en_q         <= req_wdata[0] && (NUM_SPARES > 0);
              bisr_auto_alloc_q <= req_wdata[1] && (NUM_SPARES > 0);
              bisr_tbl_idx_q    <= req_wdata[11:8];
            end else if (!cmd_mbist_rej) begin
              bisr_tbl_idx_q    <= req_wdata[11:8];
            end
          end
          CSR_MBIST_CTRL_EXT: begin
            if (!mbist_busy) begin
              mbist_bg_sel_q <= (req_wdata[2:0] <= 3'd6) ? req_wdata[2:0] : 3'd0;
              mbist_all_bg_q <= req_wdata[3];
            end
          end
          {1'b0, CSR_SCRUB_INTERVAL}: scrub_interval_q <= req_wdata[15:0];
          CSR_SCRUB_CTRL_EXT: begin
            ce_thresh_q       <= req_wdata[15:0];
            scrub_high_prio_q <= req_wdata[16];
            adaptive_en_q     <= req_wdata[17];
            adaptive_min_q    <= req_wdata[31:24];
          end
          CSR_IRQ_MASK: irq_mask_q <= req_wdata[3:0];
          {1'b0, CSR_INJ_MASK_LO}:    inj_mask_q[31:0] <= req_wdata;
          {1'b0, CSR_INJ_MASK_HI}:    inj_mask_q[38:32] <= req_wdata[6:0];
          {1'b0, CSR_INJ_CTRL}: begin
            inj_mode_q       <= req_wdata[1:0];
            inj_addr_match_q <= req_wdata[2];
            inj_arm_q        <= req_wdata[3];
            inj_addr_q       <= req_wdata[23:8];
            inj_addr_hi_ok_q <= ((req_wdata[23:8] >> PHY_ADDR_W) == 16'd0);
            inj_bit_q        <= req_wdata[29:24];
            inj_sa_val_q     <= req_wdata[30];
            inj_bit_valid_q  <= (req_wdata[29:24] < 6'd39);
            sa_bit_mask_q    <= (req_wdata[29:24] < 6'd39) ? (39'd1 << req_wdata[29:24]) : 39'd0;
          end
          default: ;
        endcase
      end

      if (cmd_clr_counters) begin
        ce_cnt_q         <= 16'd0;
        ue_cnt_q         <= 16'd0;
        scrub_fix_cnt_q  <= 16'd0;
        scrub_pass_cnt_q <= 16'd0;
        inj_cnt_q        <= 16'd0;
      end

      if (cmd_clr_alerts) begin
        ce_alert_q            <= 1'b0;
        ue_alert_q            <= 1'b0;
        ce_thresh_hit_q       <= 1'b0;
        repeat_err_cnt_q      <= 8'd0;
        repeat_err_flag_q     <= 1'b0;
        mbist_start_rej_q     <= 1'b0;
        mbist_aborted_q       <= 1'b0;
        last_err_type_q       <= 2'b00;
        last_syndrome_q       <= 7'd0;
        last_err_addr_q       <= {ADDR_W{1'b0}};
        last_err_from_scrub_q <= 1'b0;
      end

      if (cmd_mbist_rej) begin
        mbist_start_rej_q <= 1'b1;
      end else if (cmd_mbist_start) begin
        mbist_start_rej_q <= 1'b0;
        mbist_aborted_q   <= 1'b0;
        mbist_seq_q       <= mbist_seq_q + 4'd1;
      end else if (cmd_mbist_abort) begin
        mbist_aborted_q   <= 1'b1;
      end

      // Repeated-address error tracking and CE threshold alert
      if (err_event_pulse && !cmd_clr_alerts) begin
        if (repeat_err_cnt_q != 8'd0 && (repeat_err_addr_q == log_addr_q)) begin
          if (repeat_err_cnt_q != 8'hFF) repeat_err_cnt_q <= repeat_err_cnt_q + 8'd1;
          repeat_err_flag_q <= 1'b1;
        end else begin
          repeat_err_addr_q <= log_addr_q;
          repeat_err_cnt_q  <= 8'd1;
          repeat_err_flag_q <= 1'b0;
        end
      end
      if (ce_event_pulse && (ce_thresh_q != 16'd0) && !cmd_clr_alerts) begin
        if ((ce_cnt_q + 16'd1) >= ce_thresh_q) begin
          ce_thresh_hit_q <= 1'b1;
        end
      end

      // Controller FSM
      case (state_q)
        ST_IDLE: begin
          if (cmd_mbist_start) begin
            in_spare_test_q  <= req_mbist_spare;
            verify_logical_q <= req_mbist_verify;
            state_q          <= ST_MBIST;
          end else if (host_mem_wr_noop) begin
            rsp_valid <= 1'b1;
            rsp_rdata <= 32'd0;
            rsp_err   <= 2'b00;
          end else if (host_mem_wr_full) begin
            raw_ecc_last_q <= enc_data_o[38:32];
            rsp_valid      <= 1'b1;
            rsp_rdata      <= 32'd0;
            rsp_err        <= 2'b00;
            if (inj_wr_fire) begin
              inj_arm_q <= 1'b0;
              if (inj_cnt_q != 16'hFFFF) begin
                inj_cnt_q <= inj_cnt_q + 16'd1;
              end
            end
          end else if (host_mem_wr_rmw) begin
            sram_addr_q    <= bisr_host_phy_addr;
            log_addr_q     <= req_addr;
            sa_addr_hit_q  <= (inj_addr_hi_ok_q && (bisr_host_phy_addr == inj_addr_q[PHY_ADDR_W-1:0]));
            inj_rd_match_q <= !inj_addr_match_q || (inj_addr_hi_ok_q && (bisr_host_phy_addr == inj_addr_q[PHY_ADDR_W-1:0]));
            rmw_wdata_q    <= req_wdata;
            rmw_wstrb_q    <= req_wstrb;
            state_q        <= ST_HOST_RMW_WAIT;
          end else if (host_mem_rd) begin
            sram_addr_q    <= bisr_host_phy_addr;
            log_addr_q     <= req_addr;
            sa_addr_hit_q  <= (inj_addr_hi_ok_q && (bisr_host_phy_addr == inj_addr_q[PHY_ADDR_W-1:0]));
            inj_rd_match_q <= !inj_addr_match_q || (inj_addr_hi_ok_q && (bisr_host_phy_addr == inj_addr_q[PHY_ADDR_W-1:0]));
            state_q        <= ST_HOST_RD_WAIT;
          end else if (scrub_rd_grant) begin
            sram_addr_q    <= bisr_phy_addr;
            log_addr_q     <= scrub_addr;
            sa_addr_hit_q  <= (inj_addr_hi_ok_q && (bisr_phy_addr == inj_addr_q[PHY_ADDR_W-1:0]));
            inj_rd_match_q <= !inj_addr_match_q || (inj_addr_hi_ok_q && (bisr_phy_addr == inj_addr_q[PHY_ADDR_W-1:0]));
            state_q        <= ST_SCRUB_WAIT;
          end
        end

        ST_HOST_RMW_WAIT: begin
          if (inj_rd_fire) begin
            inj_arm_q <= 1'b0;
            if (inj_cnt_q != 16'hFFFF) begin
              inj_cnt_q <= inj_cnt_q + 16'd1;
            end
          end else if (sa_active) begin
            if (inj_cnt_q != 16'hFFFF) begin
              inj_cnt_q <= inj_cnt_q + 16'd1;
            end
          end

          rsp_valid <= 1'b1;
          rsp_rdata <= 32'd0;
          rsp_err   <= dec_err_o;

          if (dec_err_o == 2'b10) begin
            ue_alert_q            <= 1'b1;
            last_err_type_q       <= 2'b10;
            last_syndrome_q       <= dec_syndrome_o;
            last_err_addr_q       <= log_addr_q;
            last_err_from_scrub_q <= 1'b0;
            if (ue_cnt_q != 16'hFFFF) begin
              ue_cnt_q <= ue_cnt_q + 16'd1;
            end
            // Never write back on uncorrectable double-bit error
            state_q <= ST_IDLE;
          end else begin
            if (dec_err_o == 2'b01) begin
              ce_alert_q            <= 1'b1;
              last_err_type_q       <= 2'b01;
              last_syndrome_q       <= dec_syndrome_o;
              last_err_addr_q       <= log_addr_q;
              last_err_from_scrub_q <= 1'b0;
              if (ce_cnt_q != 16'hFFFF) begin
                ce_cnt_q <= ce_cnt_q + 16'd1;
              end
              wb_is_fix_q <= 1'b1;
            end else begin
              wb_is_fix_q <= 1'b0;
            end
            wb_data_q <= rmw_merged;
            wb_addr_q <= sram_addr_q;
            state_q   <= ST_DEMAND_WB;
          end
        end

        ST_HOST_RD_WAIT: begin
          rsp_valid <= 1'b1;
          rsp_rdata <= dec_data_o;
          rsp_err   <= dec_err_o;

          if (inj_rd_fire) begin
            inj_arm_q <= 1'b0;
            if (inj_cnt_q != 16'hFFFF) begin
              inj_cnt_q <= inj_cnt_q + 16'd1;
            end
          end else if (sa_active) begin
            if (inj_cnt_q != 16'hFFFF) begin
              inj_cnt_q <= inj_cnt_q + 16'd1;
            end
          end

          if (dec_err_o == 2'b01) begin
            ce_alert_q            <= 1'b1;
            last_err_type_q       <= 2'b01;
            last_syndrome_q       <= dec_syndrome_o;
            last_err_addr_q       <= log_addr_q;
            last_err_from_scrub_q <= 1'b0;
            if (ce_cnt_q != 16'hFFFF) begin
              ce_cnt_q <= ce_cnt_q + 16'd1;
            end
            if (demand_scrub_en_q) begin
              wb_data_q   <= dec_data_o;
              wb_addr_q   <= sram_addr_q;
              wb_is_fix_q <= 1'b1;
              state_q     <= ST_DEMAND_WB;
            end else begin
              state_q <= ST_IDLE;
            end
          end else if (dec_err_o == 2'b10) begin
            ue_alert_q            <= 1'b1;
            last_err_type_q       <= 2'b10;
            last_syndrome_q       <= dec_syndrome_o;
            last_err_addr_q       <= log_addr_q;
            last_err_from_scrub_q <= 1'b0;
            if (ue_cnt_q != 16'hFFFF) begin
              ue_cnt_q <= ue_cnt_q + 16'd1;
            end
            // Never write back on uncorrectable double-bit error
            state_q <= ST_IDLE;
          end else begin
            state_q <= ST_IDLE;
          end
        end

        ST_DEMAND_WB: begin
          if (wb_is_fix_q && scrub_fix_cnt_q != 16'hFFFF) begin
            scrub_fix_cnt_q <= scrub_fix_cnt_q + 16'd1;
          end
          wb_is_fix_q <= 1'b0;
          state_q     <= ST_IDLE;
        end

        ST_SCRUB_WAIT: begin
          if (inj_rd_fire) begin
            inj_arm_q <= 1'b0;
            if (inj_cnt_q != 16'hFFFF) begin
              inj_cnt_q <= inj_cnt_q + 16'd1;
            end
          end else if (sa_active) begin
            if (inj_cnt_q != 16'hFFFF) begin
              inj_cnt_q <= inj_cnt_q + 16'd1;
            end
          end

          if (dec_err_o == 2'b01) begin
            ce_alert_q            <= 1'b1;
            last_err_type_q       <= 2'b01;
            last_syndrome_q       <= dec_syndrome_o;
            last_err_addr_q       <= log_addr_q;
            last_err_from_scrub_q <= 1'b1;
            if (ce_cnt_q != 16'hFFFF) begin
              ce_cnt_q <= ce_cnt_q + 16'd1;
            end
            wb_data_q <= dec_data_o;
            wb_addr_q <= sram_addr_q;
            state_q   <= ST_SCRUB_WB;
          end else if (dec_err_o == 2'b10) begin
            ue_alert_q            <= 1'b1;
            last_err_type_q       <= 2'b10;
            last_syndrome_q       <= dec_syndrome_o;
            last_err_addr_q       <= log_addr_q;
            last_err_from_scrub_q <= 1'b1;
            if (ue_cnt_q != 16'hFFFF) begin
              ue_cnt_q <= ue_cnt_q + 16'd1;
            end
            // Never write back on uncorrectable double-bit error
            state_q <= ST_IDLE;
          end else begin
            state_q <= ST_IDLE;
          end
        end

        ST_SCRUB_WB: begin
          if (scrub_fix_cnt_q != 16'hFFFF) begin
            scrub_fix_cnt_q <= scrub_fix_cnt_q + 16'd1;
          end
          state_q <= ST_IDLE;
        end

        ST_MBIST: begin
          if (mbist_sram_req && !mbist_sram_we) begin
            sram_addr_q   <= mbist_eff_addr;
            sa_addr_hit_q <= (mbist_sram_addr_ext == inj_addr_q);
          end
          if (cmd_mbist_start) begin
            in_spare_test_q  <= req_mbist_spare;
            verify_logical_q <= req_mbist_verify;
            state_q          <= ST_MBIST;
          end else if (!mbist_busy) begin
            in_spare_test_q  <= 1'b0;
            verify_logical_q <= 1'b0;
            state_q          <= ST_IDLE;
          end
        end

        default: begin
          state_q <= ST_IDLE;
        end
      endcase
    end
  end

`ifdef FORMAL
  reg f_past_valid;
  initial f_past_valid = 1'b0;

  always @(posedge clk) begin
    f_past_valid <= 1'b1;
    if (!rst_n) begin
      // Keep reset-time checks clean
    end else if (f_past_valid && $past(rst_n)) begin
      // 1. State encoding is always legal (never unreachable 7)
      assert(state_q <= ST_HOST_RMW_WAIT);

      // 2. Single-port ownership: scrub never grants while host or MBIST is active
      assert(!(scrub_rd_grant && host_mem_rd));
      assert(!(scrub_rd_grant && host_mem_wr));
      assert(!(scrub_rd_grant && mbist_busy));

      // 3. Double-bit uncorrectable error (UE) NEVER transitions into a write-back state
      if (($past(state_q) == ST_HOST_RD_WAIT) && ($past(dec_err_o) == 2'b10)) begin
        assert(state_q == ST_IDLE);
      end
      if (($past(state_q) == ST_SCRUB_WAIT) && ($past(dec_err_o) == 2'b10)) begin
        assert(state_q == ST_IDLE);
      end
      if (($past(state_q) == ST_HOST_RMW_WAIT) && ($past(dec_err_o) == 2'b10)) begin
        assert(state_q == ST_IDLE);
      end

      // 4. Write-back states always write and return directly to ST_IDLE
      if ($past(state_q) == ST_DEMAND_WB || $past(state_q) == ST_SCRUB_WB) begin
        assert(state_q == ST_IDLE);
      end

      // 5. Monotonic saturating counters (never wrap from FFFF to 0000 unless cleared)
      if (!$past(cmd_clr_counters)) begin
        if ($past(ce_cnt_q) == 16'hFFFF)         assert(ce_cnt_q == 16'hFFFF);
        if ($past(ue_cnt_q) == 16'hFFFF)         assert(ue_cnt_q == 16'hFFFF);
        if ($past(scrub_fix_cnt_q) == 16'hFFFF)  assert(scrub_fix_cnt_q == 16'hFFFF);
        if ($past(scrub_pass_cnt_q) == 16'hFFFF) assert(scrub_pass_cnt_q == 16'hFFFF);
        if ($past(inj_cnt_q) == 16'hFFFF)        assert(inj_cnt_q == 16'hFFFF);
      end

      // 6. Write-back path NEVER re-applies one-shot write injector
      if (state_q == ST_DEMAND_WB || state_q == ST_SCRUB_WB) begin
        assert(!inj_wr_fire);
      end

      // 7. Alerts only clear on explicit clr_alerts (or reset)
      if (!$past(cmd_clr_alerts)) begin
        if ($past(ce_alert_q)) assert(ce_alert_q);
        if ($past(ue_alert_q)) assert(ue_alert_q);
      end

      // 8. Pre-registered read-path fault-match signals stay equivalent to live compare
      if (state_q == ST_HOST_RD_WAIT || state_q == ST_SCRUB_WAIT || state_q == ST_HOST_RMW_WAIT) begin
        assert(sa_addr_hit_q == ({{(16-PHY_ADDR_W){1'b0}}, sram_addr_q} == inj_addr_q));
        assert(inj_rd_match_q == (!inj_addr_match_q || ({{(16-PHY_ADDR_W){1'b0}}, sram_addr_q} == inj_addr_q)));
        assert(inj_bit_valid_q == (inj_bit_q < 6'd39));
      end

      // 9. Bounded scrubber anti-starvation: forced scrub immediately wins ST_IDLE
      if (state_q == ST_IDLE && scrub_force_req) begin
        assert(scrub_rd_grant && !req_ready && !host_mem_rd && !host_mem_wr);
      end
      if ($past(state_q == ST_IDLE && scrub_force_req)) begin
        assert(state_q == ST_SCRUB_WAIT);
      end

      // 10. Overlapping MBIST start while busy is rejected without corrupting state/bg
      if ($past(cmd_mbist_rej)) begin
        assert(mbist_start_rej_q);
        assert(rsp_valid && rsp_err == 2'b10);
        assert(mbist_seq_q == $past(mbist_seq_q));
        assert(mbist_bg_sel_q == $past(mbist_bg_sel_q));
      end
      if ($past(cmd_mbist_start)) begin
        assert(mbist_seq_q == ($past(mbist_seq_q) + 4'd1));
        assert(state_q == ST_MBIST);
      end
    end
  end
`endif

endmodule
