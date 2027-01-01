// Copyright 2026 Shiven Taparia
// Licensed under the Apache License, Version 2.0 (SPDX-License-Identifier: Apache-2.0)
//
// Background autonomous memory scrubber scheduler.
// Coordinates with memshield_ctrl (which owns the shared SECDED encoder/decoder):
//   - Periodically requests a background read of scrub_addr when scrub_en is set.
//   - Supports one-shot full-memory sweeps via scrub_once.
//   - Pauses cleanly whenever pause (MBIST active) is asserted.
//   - Advances scrub_addr and pulses pass_done on wrap from LAST_ADDR to 0.
//   - Bounds host-induced starvation: after SCRUB_MAX_WAIT consecutive cycles
//     with rd_req asserted and not granted (and not paused), asserts force_req
//     so the controller drops req_ready and grants one scrub step (2 added
//     cycles for clean/UE, 3 cycles for CE repair). Set SCRUB_MAX_WAIT >= 1
//     so the host always regains priority for at least one cycle after a step.

module memshield_scrubber #(
  parameter integer ADDR_W         = 4,
  parameter integer SCRUB_MAX_WAIT = 64
) (
  input  wire              clk,
  input  wire              rst_n,
  input  wire              scrub_en,
  input  wire              scrub_once,
  input  wire              pause,
  input  wire [15:0]       interval,
  input  wire              rd_grant,
  input  wire              step_done,

  output wire              rd_req,
  output wire              force_req,
  output wire              busy,
  output wire [ADDR_W-1:0] addr,
  output reg               pass_done
);

  localparam [ADDR_W-1:0] ZERO_ADDR   = {ADDR_W{1'b0}};
  localparam [ADDR_W-1:0] ONE_ADDR    = {{(ADDR_W-1){1'b0}}, 1'b1};
  localparam [ADDR_W-1:0] LAST_ADDR   = {ADDR_W{1'b1}};
  localparam [15:0]       MAX_WAIT_LP = SCRUB_MAX_WAIT[15:0];

  reg [ADDR_W-1:0] addr_q;
  reg [15:0]       timer_q;
  reg [15:0]       defer_cnt_q;
  reg              once_q;
  reg              waiting_q;

  wire active_mode = once_q || scrub_en;
  wire timer_ready = once_q || (timer_q == 16'd0);

  assign rd_req    = !pause && !waiting_q && active_mode && timer_ready;
  assign force_req = rd_req && (defer_cnt_q >= MAX_WAIT_LP);
  assign busy      = waiting_q || once_q;
  assign addr      = addr_q;

  always @(posedge clk) begin
    if (!rst_n) begin
      addr_q      <= ZERO_ADDR;
      timer_q     <= 16'd16;
      defer_cnt_q <= 16'd0;
      once_q      <= 1'b0;
      waiting_q   <= 1'b0;
      pass_done   <= 1'b0;
    end else begin
      pass_done <= 1'b0;

      if (scrub_once && !once_q) begin
        once_q <= 1'b1;
        if (!waiting_q) begin
          addr_q <= ZERO_ADDR;
        end
      end

      if (pause || rd_grant || !rd_req) begin
        defer_cnt_q <= 16'd0;
      end else if (defer_cnt_q < MAX_WAIT_LP) begin
        defer_cnt_q <= defer_cnt_q + 16'd1;
      end

      if (pause) begin
        waiting_q <= 1'b0;
      end else if (waiting_q) begin
        if (step_done) begin
          waiting_q <= 1'b0;
          if (addr_q == LAST_ADDR) begin
            addr_q    <= ZERO_ADDR;
            pass_done <= 1'b1;
            once_q    <= 1'b0;
            timer_q   <= interval;
          end else begin
            addr_q  <= addr_q + ONE_ADDR;
            timer_q <= once_q ? 16'd0 : interval;
          end
        end
      end else if (rd_grant) begin
        waiting_q <= 1'b1;
      end else if (scrub_en && !once_q && (timer_q != 16'd0)) begin
        if (timer_q > interval) begin
          timer_q <= interval;
        end else begin
          timer_q <= timer_q - 16'd1;
        end
      end
    end
  end

`ifdef FORMAL
  reg [15:0] f_defer_c;
  reg        f_past_valid;
  initial begin
    f_defer_c    = 16'd0;
    f_past_valid = 1'b0;
  end

  always @(posedge clk) begin
    f_past_valid <= 1'b1;
    if (!rst_n) begin
      f_defer_c <= 16'd0;
    end else begin
      if (pause || rd_grant || !rd_req) begin
        f_defer_c <= 16'd0;
      end else if (f_defer_c < MAX_WAIT_LP) begin
        f_defer_c <= f_defer_c + 16'd1;
      end

      if (f_past_valid && $past(rst_n)) begin
        assert(defer_cnt_q <= MAX_WAIT_LP);
        assert(defer_cnt_q == f_defer_c);
        assert(force_req == (rd_req && (f_defer_c >= MAX_WAIT_LP)));
        if (force_req) assert(rd_req && !pause && !waiting_q);
        if ($past(rd_grant && !pause && !waiting_q)) assert(defer_cnt_q == 16'd0);
        if ($past(pause)) assert(!force_req && defer_cnt_q == 16'd0);
      end
    end
  end
`endif

endmodule
