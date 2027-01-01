// Copyright 2026 Shiven Taparia
// Licensed under the Apache License, Version 2.0 (SPDX-License-Identifier: Apache-2.0)
//
// Formal wrapper for memshield_scrubber verifying the bounded starvation wait
// (SCRUB_MAX_WAIT=4 for compact BMC depth) and cover reachability.

module scrubber_formal (
  input wire        clk,
  input wire        rst_n,
  input wire        scrub_en,
  input wire        scrub_once,
  input wire        pause,
  input wire [15:0] interval,
  input wire        rd_grant,
  input wire        step_done
);

  localparam integer MAX_WAIT = 4;

  wire       rd_req;
  wire       force_req;
  wire       busy;
  wire [1:0] addr;
  wire       pass_done;

  wire [15:0] eff_interval;
  wire [15:0] defer_max;

  memshield_scrubber #(
    .ADDR_W         (2),
    .SCRUB_MAX_WAIT (MAX_WAIT)
  ) u_dut (
    .clk                   (clk),
    .rst_n                 (rst_n),
    .scrub_en              (scrub_en),
    .scrub_once            (scrub_once),
    .pause                 (pause),
    .interval              (interval),
    .adaptive_en           (1'b0),
    .adaptive_min_interval (8'd1),
    .ce_event              (1'b0),
    .rd_grant              (rd_grant),
    .step_done             (step_done),
    .rd_req                (rd_req),
    .force_req             (force_req),
    .busy                  (busy),
    .addr                  (addr),
    .eff_interval          (eff_interval),
    .defer_max             (defer_max),
    .pass_done             (pass_done)
  );

  // Track consecutive cycles rd_req was deferred without pause or grant.
  reg       f_init = 1'b0;
  reg [3:0] f_ungranted_run = 4'd0;

  always @(posedge clk) begin
    f_init <= 1'b1;
    if (!f_init) assume(!rst_n);

    if (!rst_n) begin
      f_ungranted_run <= 4'd0;
    end else begin
      if (pause || !rd_req || rd_grant) begin
        f_ungranted_run <= 4'd0;
      end else if (f_ungranted_run < 4'd15) begin
        f_ungranted_run <= f_ungranted_run + 4'd1;
      end

      // End-to-end bound: after MAX_WAIT consecutive deferred cycles,
      // force_req must be asserted as long as rd_req remains active.
      if (rd_req && f_ungranted_run >= MAX_WAIT[3:0]) begin
        assert(force_req);
      end
      if (f_ungranted_run < MAX_WAIT[3:0]) begin
        assert(!force_req);
      end

      // Cover reachability of forced preemption and a completed pass.
      cover(force_req);
      cover(force_req && rd_grant);
      cover(pass_done);
    end
  end

endmodule
