// Copyright 2026 Shiven Taparia
// Licensed under the Apache License, Version 2.0 (SPDX-License-Identifier: Apache-2.0)
//
// Board-level PYNQ-Z2 wrapper: 125 MHz -> 100 MHz PLLE2_BASE + synchronized reset.

module memshield_pynq_z2 (
  input  wire       clk125,
  input  wire [3:0] btn,
  input  wire [1:0] sw,
  output wire [3:0] led,
  output wire       led4_r,
  output wire       led4_g,
  output wire       led4_b,
  output wire       led5_r,
  output wire       led5_g,
  output wire       led5_b
);

  // 125 MHz Ethernet PHY clock -> 100 MHz core clock via PLLE2_BASE
  wire feedback, fb, raw_clk, locked, clk;
  PLLE2_BASE #(
    .CLKIN1_PERIOD (8.0),
    .DIVCLK_DIVIDE (1),
    .CLKFBOUT_MULT (8),
    .CLKOUT0_DIVIDE(10)
  ) u_pll (
    .CLKIN1   (clk125),
    .CLKFBIN  (fb),
    .CLKFBOUT (feedback),
    .CLKOUT0  (raw_clk),
    .LOCKED   (locked),
    .PWRDWN   (1'b0),
    .RST      (1'b0)
  );
  BUFG u_fb_buf  (.I(feedback), .O(fb));
  BUFG u_clk_buf (.I(raw_clk),  .O(clk));

  (* ASYNC_REG = "TRUE" *) reg [3:0] startup_q = 4'hF;
  always @(posedge clk) begin
    startup_q <= {startup_q[2:0], btn[0] | ~locked};
  end
  wire reset = startup_q[3];

  memshield_pynq_core #(
    .ADDR_W   (10),
    .SIM_FAST (0)
  ) u_core (
    .clk    (clk),
    .reset  (reset),
    .btn    (btn[3:1]),
    .sw     (sw),
    .led    (led),
    .led4_r (led4_r),
    .led4_g (led4_g),
    .led4_b (led4_b),
    .led5_r (led5_r),
    .led5_g (led5_g),
    .led5_b (led5_b)
  );

endmodule
