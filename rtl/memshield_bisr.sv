// Copyright 2026 Shiven Taparia
// Licensed under the Apache License, Version 2.0 (SPDX-License-Identifier: Apache-2.0)
//
// Parameterized Word-Level Built-In Self-Repair (BISR) & Redundancy Analysis (BIRA).
//
// Architecture notes:
//   - Granularity: SPARE-WORD redundancy (real extra 39-bit words appended at
//     physical indices [DEPTH .. DEPTH + NUM_SPARES - 1]). Word-addressed
//     BRAM / FF arrays do not expose row/column decoders, so this is NOT true
//     physical row redundancy.
//   - Volatility: repair table is VOLATILE flip-flop storage protected by
//     per-entry even parity (NOT eFuse / OTP nonvolatile repair).
//   - Safety:
//       * Spares are tested BEFORE allocation (spare_ok_q[s] set only after
//         spare_test_done without failure on spare s).
//       * Duplicate failure addresses are suppressed (multiple defects in the
//         same physical word consume only one spare and set multi_hit_q).
//       * Each healthy spare can be allocated at most once.
//       * Diagnostic physical MBIST asserts bypass=1 so faults never hide
//         behind active remapping.
//       * Logical post-repair verification deasserts bypass so MBIST verifies
//         the remapped logical array end-to-end.
//       * Corrupted metadata (parity mismatch) disables that entry and asserts
//         tbl_parity_err rather than silently misrouting an address.

module memshield_bisr #(
  parameter integer ADDR_W     = 4,
  parameter integer NUM_SPARES = 2,
  parameter integer PHY_ADDR_W = (NUM_SPARES > 0) ? $clog2((1 << ADDR_W) + NUM_SPARES) : ADDR_W
) (
  input  wire                  clk,
  input  wire                  rst_n,

  // Control
  input  wire                  bisr_en,
  input  wire                  bisr_clr,
  input  wire                  auto_alloc,
  input  wire                  bypass,
  input  wire [3:0]            tbl_idx,

  // Spare testing & post-repair verification lifecycle pulses
  input  wire                  spare_test_start,
  input  wire                  spare_test_done,
  input  wire                  verify_done_pass,

  // Live MBIST failure event feed (physical addresses)
  input  wire                  mbist_fail_pulse,
  input  wire [PHY_ADDR_W-1:0] mbist_fail_addr,
  input  wire                  in_spare_test,

  // Logical -> Physical address translation (dedicated parallel host port keeps
  // controller FSM/scrubber preemption off host SRAM & fault-match paths)
  input  wire [ADDR_W-1:0]     log_addr,
  output wire [PHY_ADDR_W-1:0] phy_addr,
  output wire                  remapped,
  input  wire [ADDR_W-1:0]     host_log_addr,
  output wire [PHY_ADDR_W-1:0] host_phy_addr,

  // Status & CSR inspection
  output wire                  spares_tested,
  output wire                  spares_pass,
  output wire                  repairable,
  output wire                  unrepairable,
  output wire                  spare_exhausted,
  output wire                  tbl_parity_err,
  output wire                  post_repair_verified,
  output wire [3:0]            spares_healthy_cnt,
  output wire [3:0]            spares_used_cnt,
  output wire [3:0]            defects_detected_cnt,
  output wire [3:0]            defects_unrepaired_cnt,
  output wire [3:0]            spare_bad_mask,
  output wire [31:0]           entry_rdata
);

  localparam integer DEPTH     = (1 << ADDR_W);
  localparam integer PHY_DEPTH = DEPTH + NUM_SPARES;

  generate
    if (NUM_SPARES == 0) begin : g_no_spares
      wire _unused_bisr = &{1'b0, clk, rst_n, bisr_en, bisr_clr, auto_alloc, bypass,
                            tbl_idx, spare_test_start, spare_test_done, verify_done_pass,
                            mbist_fail_pulse, mbist_fail_addr, in_spare_test};
      assign phy_addr               = log_addr;
      assign host_phy_addr          = host_log_addr;
      assign remapped               = 1'b0;
      assign spares_tested          = 1'b0;
      assign spares_pass            = 1'b0;
      assign repairable             = 1'b0;
      assign unrepairable           = 1'b0;
      assign spare_exhausted        = 1'b0;
      assign tbl_parity_err         = 1'b0;
      assign post_repair_verified   = 1'b0;
      assign spares_healthy_cnt     = 4'd0;
      assign spares_used_cnt        = 4'd0;
      assign defects_detected_cnt   = 4'd0;
      assign defects_unrepaired_cnt = 4'd0;
      assign spare_bad_mask         = 4'd0;
      assign entry_rdata            = 32'd0;
    end else begin : g_bisr
      localparam integer IDX_W = (NUM_SPARES > 1) ? $clog2(NUM_SPARES) : 1;

      reg [NUM_SPARES-1:0] tbl_valid_q;
      reg [ADDR_W-1:0]     tbl_addr_q      [0:NUM_SPARES-1];
      reg [IDX_W-1:0]      tbl_spare_q     [0:NUM_SPARES-1];
      reg [NUM_SPARES-1:0] tbl_parity_q;
      reg [NUM_SPARES-1:0] tbl_multi_hit_q;

      reg [NUM_SPARES-1:0] spare_ok_q;
      reg [NUM_SPARES-1:0] spare_bad_q;
      reg [NUM_SPARES-1:0] spare_used_q;
      reg                  spares_tested_q;
      reg                  spare_exhausted_q;
      reg                  unrepairable_q;
      reg                  post_repair_ver_q;
      reg [3:0]            defects_det_q;
      reg [3:0]            defects_unrep_q;
      reg                  unrep_seen_q;
      reg [ADDR_W-1:0]     last_unrep_addr_q;

      // Per-entry parity check (even parity over {1'b1, spare_idx, bad_log_addr})
      reg [NUM_SPARES-1:0] entry_par_err;
      integer pi;
      always @(*) begin
        for (pi = 0; pi < NUM_SPARES; pi = pi + 1) begin
          entry_par_err[pi] = tbl_valid_q[pi] &&
                              (^{1'b1, tbl_spare_q[pi], tbl_addr_q[pi]} != tbl_parity_q[pi]);
        end
      end

      // Logical-to-physical lookup (disabled when !bisr_en or bypass==1 or parity error)
      reg                  lut_hit;
      reg [IDX_W-1:0]      lut_spare;
      integer li;
      always @(*) begin
        lut_hit   = 1'b0;
        lut_spare = {IDX_W{1'b0}};
        if (bisr_en && !bypass) begin
          for (li = 0; li < NUM_SPARES; li = li + 1) begin
            if (!lut_hit && tbl_valid_q[li] && !entry_par_err[li] &&
                (tbl_addr_q[li] == log_addr)) begin
              lut_hit   = 1'b1;
              lut_spare = tbl_spare_q[li];
            end
          end
        end
      end

      wire [PHY_ADDR_W-1:0] spare_phy_addr = DEPTH[PHY_ADDR_W-1:0] +
                                             {{(PHY_ADDR_W-IDX_W){1'b0}}, lut_spare};
      wire [PHY_ADDR_W-1:0] log_phy_addr   = {{(PHY_ADDR_W-ADDR_W){1'b0}}, log_addr};

      assign remapped = lut_hit;
      assign phy_addr = lut_hit ? spare_phy_addr : log_phy_addr;

      reg                  host_hit;
      reg [IDX_W-1:0]      host_spare;
      integer hli;
      always @(*) begin
        host_hit   = 1'b0;
        host_spare = {IDX_W{1'b0}};
        if (bisr_en) begin
          for (hli = 0; hli < NUM_SPARES; hli = hli + 1) begin
            if (!host_hit && tbl_valid_q[hli] && !entry_par_err[hli] &&
                (tbl_addr_q[hli] == host_log_addr)) begin
              host_hit   = 1'b1;
              host_spare = tbl_spare_q[hli];
            end
          end
        end
      end
      wire [PHY_ADDR_W-1:0] host_spare_phy = DEPTH[PHY_ADDR_W-1:0] +
                                             {{(PHY_ADDR_W-IDX_W){1'b0}}, host_spare};
      wire [PHY_ADDR_W-1:0] host_log_phy   = {{(PHY_ADDR_W-ADDR_W){1'b0}}, host_log_addr};
      assign host_phy_addr = host_hit ? host_spare_phy : host_log_phy;

      // BIRA combinational match & free healthy spare search for mbist_fail_addr
      wire fail_in_spare = (mbist_fail_addr >= DEPTH[PHY_ADDR_W-1:0]) &&
                           (mbist_fail_addr <  PHY_DEPTH[PHY_ADDR_W-1:0]);
      wire fail_in_main  = (mbist_fail_addr <  DEPTH[PHY_ADDR_W-1:0]);
      wire [ADDR_W-1:0] fail_log_a = mbist_fail_addr[ADDR_W-1:0];
      wire [IDX_W-1:0]      fail_spare_off = mbist_fail_addr[IDX_W-1:0];

      reg                  dup_found;
      reg [IDX_W-1:0]      dup_idx;
      reg                  free_found;
      reg [IDX_W-1:0]      free_idx;
      integer bi;
      always @(*) begin
        dup_found  = 1'b0;
        dup_idx    = {IDX_W{1'b0}};
        free_found = 1'b0;
        free_idx   = {IDX_W{1'b0}};
        for (bi = 0; bi < NUM_SPARES; bi = bi + 1) begin
          if (!dup_found && tbl_valid_q[bi] && (tbl_addr_q[bi] == fail_log_a)) begin
            dup_found = 1'b1;
            dup_idx   = bi[IDX_W-1:0];
          end
          if (!free_found && spares_tested_q && spare_ok_q[bi] &&
              !spare_used_q[bi] && !tbl_valid_q[bi]) begin
            free_found = 1'b1;
            free_idx   = bi[IDX_W-1:0];
          end
        end
      end

      // Counters (synthesized cleanly as small popcounts over NUM_SPARES <= 4)
      reg [3:0] healthy_c, used_c;
      integer ci;
      always @(*) begin
        healthy_c = 4'd0;
        used_c    = 4'd0;
        for (ci = 0; ci < NUM_SPARES; ci = ci + 1) begin
          if (spare_ok_q[ci])   healthy_c = healthy_c + 4'd1;
          if (spare_used_q[ci]) used_c    = used_c + 4'd1;
        end
      end

      // CSR entry mux
      reg [31:0] entry_mux;
      reg [15:0] e_addr_ext;
      reg [4:0]  e_spare_ext;
      always @(*) begin
        entry_mux   = 32'd0;
        e_addr_ext  = 16'd0;
        e_spare_ext = 5'd0;
        if (tbl_idx < NUM_SPARES[3:0]) begin
          e_addr_ext  = {{(16-ADDR_W){1'b0}}, tbl_addr_q[tbl_idx[IDX_W-1:0]]};
          e_spare_ext = {{(5-IDX_W){1'b0}},   tbl_spare_q[tbl_idx[IDX_W-1:0]]};
          entry_mux   = {
            7'd0,
            tbl_multi_hit_q[tbl_idx[IDX_W-1:0]],
            tbl_parity_q[tbl_idx[IDX_W-1:0]],
            spare_ok_q[tbl_idx[IDX_W-1:0]],
            tbl_valid_q[tbl_idx[IDX_W-1:0]],
            e_spare_ext,
            e_addr_ext
          };
        end
      end

      assign spares_tested          = spares_tested_q;
      assign spares_pass            = spares_tested_q && (spare_bad_q == {NUM_SPARES{1'b0}});
      assign repairable             = (used_c != 4'd0) && !unrepairable_q && !(|entry_par_err);
      assign unrepairable           = unrepairable_q;
      assign spare_exhausted        = spare_exhausted_q;
      assign tbl_parity_err         = |entry_par_err;
      assign post_repair_verified   = post_repair_ver_q;
      assign spares_healthy_cnt     = healthy_c;
      assign spares_used_cnt        = used_c;
      assign defects_detected_cnt   = defects_det_q;
      assign defects_unrepaired_cnt = defects_unrep_q;
      assign spare_bad_mask         = {{(4-NUM_SPARES){1'b0}}, spare_bad_q};
      assign entry_rdata            = entry_mux;

      integer si;
      always @(posedge clk) begin
        if (!rst_n || bisr_clr) begin
          tbl_valid_q       <= {NUM_SPARES{1'b0}};
          tbl_parity_q      <= {NUM_SPARES{1'b0}};
          tbl_multi_hit_q   <= {NUM_SPARES{1'b0}};
          spare_ok_q        <= {NUM_SPARES{1'b0}};
          spare_bad_q       <= {NUM_SPARES{1'b0}};
          spare_used_q      <= {NUM_SPARES{1'b0}};
          spares_tested_q   <= 1'b0;
          spare_exhausted_q <= 1'b0;
          unrepairable_q    <= 1'b0;
          post_repair_ver_q <= 1'b0;
          defects_det_q     <= 4'd0;
          defects_unrep_q   <= 4'd0;
          unrep_seen_q      <= 1'b0;
          last_unrep_addr_q <= {ADDR_W{1'b0}};
          for (si = 0; si < NUM_SPARES; si = si + 1) begin
            tbl_addr_q[si]  <= {ADDR_W{1'b0}};
            tbl_spare_q[si] <= {IDX_W{1'b0}};
          end
        end else begin
          if (spare_test_start) begin
            tbl_valid_q       <= {NUM_SPARES{1'b0}};
            tbl_parity_q      <= {NUM_SPARES{1'b0}};
            tbl_multi_hit_q   <= {NUM_SPARES{1'b0}};
            spare_ok_q        <= {NUM_SPARES{1'b0}};
            spare_bad_q       <= {NUM_SPARES{1'b0}};
            spare_used_q      <= {NUM_SPARES{1'b0}};
            spares_tested_q   <= 1'b0;
            spare_exhausted_q <= 1'b0;
            unrepairable_q    <= 1'b0;
            post_repair_ver_q <= 1'b0;
            defects_det_q     <= 4'd0;
            defects_unrep_q   <= 4'd0;
            unrep_seen_q      <= 1'b0;
          end else begin
            if (in_spare_test && !spares_tested_q && mbist_fail_pulse && fail_in_spare) begin
              spare_bad_q[fail_spare_off] <= 1'b1;
              spare_ok_q[fail_spare_off]  <= 1'b0;
            end

            if (spare_test_done && !spares_tested_q) begin
              spares_tested_q <= 1'b1;
              for (si = 0; si < NUM_SPARES; si = si + 1) begin
                spare_ok_q[si] <= !spare_bad_q[si];
              end
            end else if (auto_alloc && !in_spare_test && bypass && mbist_fail_pulse && fail_in_main) begin
              if (dup_found) begin
                tbl_multi_hit_q[dup_idx] <= 1'b1;
              end else if (free_found) begin
                tbl_valid_q[free_idx]     <= 1'b1;
                tbl_addr_q[free_idx]      <= fail_log_a;
                tbl_spare_q[free_idx]     <= free_idx;
                tbl_parity_q[free_idx]    <= ^{1'b1, free_idx, fail_log_a};
                tbl_multi_hit_q[free_idx] <= 1'b0;
                spare_used_q[free_idx]    <= 1'b1;
                post_repair_ver_q         <= 1'b0;
                if (defects_det_q != 4'hF) defects_det_q <= defects_det_q + 4'd1;
              end else begin
                spare_exhausted_q <= 1'b1;
                unrepairable_q    <= 1'b1;
                post_repair_ver_q <= 1'b0;
                if (!unrep_seen_q || (last_unrep_addr_q != fail_log_a)) begin
                  unrep_seen_q      <= 1'b1;
                  last_unrep_addr_q <= fail_log_a;
                  if (defects_det_q != 4'hF)   defects_det_q   <= defects_det_q + 4'd1;
                  if (defects_unrep_q != 4'hF) defects_unrep_q <= defects_unrep_q + 4'd1;
                end
              end
            end

            if (verify_done_pass) begin
              post_repair_ver_q <= 1'b1;
            end
          end
        end
      end

`ifdef MEMSHIELD_BISR_FORMAL
      reg f_init = 1'b0;
      integer fi, fj;
      initial assume(!rst_n);

      always @(posedge clk) begin
        f_init <= 1'b1;
        if (!f_init) assume(!rst_n);
        if (f_init && rst_n) begin
          // 1. Physical address safety: ALWAYS strictly inside [0 .. DEPTH + NUM_SPARES - 1]
          assert(phy_addr < PHY_DEPTH[PHY_ADDR_W-1:0]);
          if (!bisr_en || bypass) begin
            assert(!remapped);
            assert(phy_addr == log_phy_addr);
          end else if (remapped) begin
            assert(phy_addr >= DEPTH[PHY_ADDR_W-1:0]);
            assert(phy_addr < PHY_DEPTH[PHY_ADDR_W-1:0]);
            assert(spare_ok_q[lut_spare] && spare_used_q[lut_spare]);
          end

          // 2. Repair table uniqueness & healthy-spare-only allocation
          for (fi = 0; fi < NUM_SPARES; fi = fi + 1) begin
            if (tbl_valid_q[fi]) begin
              assert(spare_used_q[fi]);
              assert(spare_ok_q[fi]);
              assert(!entry_par_err[fi]);
              assert(tbl_spare_q[fi] == fi[IDX_W-1:0]);
            end
            for (fj = fi + 1; fj < NUM_SPARES; fj = fj + 1) begin
              if (tbl_valid_q[fi] && tbl_valid_q[fj]) begin
                assert(tbl_addr_q[fi] != tbl_addr_q[fj]);
                assert(tbl_spare_q[fi] != tbl_spare_q[fj]);
              end
            end
          end

          // 3. Cannot allocate a spare while untested or marked bad
          if (!spares_tested_q) assert(tbl_valid_q == {NUM_SPARES{1'b0}});

          // 4. Covers: spare0 alloc, spare1 alloc, duplicate suppressed, bad spare skipped, exhausted, remapped
          cover(tbl_valid_q[0]);
          if (NUM_SPARES > 1) cover(tbl_valid_q[0] && tbl_valid_q[1]);
          cover(|tbl_multi_hit_q);
          cover(|spare_bad_q && (|tbl_valid_q));
          cover(spare_exhausted_q && unrepairable_q);
          cover(bisr_en && !bypass && remapped);
        end
      end
`endif
    end
  endgenerate

endmodule
