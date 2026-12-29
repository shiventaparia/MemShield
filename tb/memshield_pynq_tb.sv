// Copyright 2026 Shiven Taparia
// Licensed under the Apache License, Version 2.0 (SPDX-License-Identifier: Apache-2.0)
//
// Self-checking simulation of the standalone PYNQ-Z2 core (4 KiB ECC BRAM):
//   1. Auto-boot 1,024-word March C- passes (LD2=1, LD3=1, LD4=Green, LD5=Green)
//   2. sw=00 + btn[1]: clean R/W demo passes (LD1=1, LD4=Green)
//   3. sw=01 + btn[1]: 1-bit SEU corrected & healed (LD1=1, LD4=Yellow)
//   4. sw=10 + btn[1]: 2-bit MBU detected, no write-back (LD1=1, LD4=Red)
//   5. sw=11 + btn[2]: March C- catches stuck-at-1 on ECC bit 35 (LD3=0, LD5=Red)
//   6. btn[3]: scrub sweep clears alerts back to LD4=Green

`timescale 1ns/1ps

module memshield_pynq_tb;
  reg        clk = 1'b0;
  reg        reset = 1'b1;
  reg  [3:1] btn = 3'b000;
  reg  [1:0] sw = 2'b00;
  wire [3:0] led;
  wire       led4_r, led4_g, led4_b, led5_r, led5_g, led5_b;

  always #5 clk = ~clk;

  memshield_pynq_core #(
    .ADDR_W   (10),
    .SIM_FAST (1)
  ) u_dut (
    .clk    (clk),
    .reset  (reset),
    .btn    (btn),
    .sw     (sw),
    .led    (led),
    .led4_r (led4_r),
    .led4_g (led4_g),
    .led4_b (led4_b),
    .led5_r (led5_r),
    .led5_g (led5_g),
    .led5_b (led5_b)
  );

  integer pass_cnt = 0, fail_cnt = 0, wc;

  task check(input ok, input [8*32-1:0] name);
    begin
      if (ok) begin
        pass_cnt = pass_cnt + 1;
        $display("PASS: %0s", name);
      end else begin
        fail_cnt = fail_cnt + 1;
        $display("FAIL: %0s (led=%b ld4=%b%b%b ld5=%b%b%b)",
                 name, led, led4_r, led4_g, led4_b, led5_r, led5_g, led5_b);
      end
    end
  endtask

  task press_btn(input integer idx);
    begin
      btn[idx] = 1'b1;
      repeat (12) @(posedge clk);
      btn[idx] = 1'b0;
      repeat (12) @(posedge clk);
    end
  endtask

  initial begin
    repeat (5) @(posedge clk);
    reset = 1'b0;

    // 1. Wait for auto-boot 1,024-word March C-
    wc = 0;
    while (!led[2] && wc < 20000) begin @(posedge clk); wc = wc + 1; end
    repeat (20) @(posedge clk);
    check(led[2] && led[3] && !led4_r && led4_g && !led5_r && led5_g, "pynq_autoboot_mbist_pass");

    // 2. Clean demo
    sw = 2'b00;
    press_btn(1);
    repeat (60) @(posedge clk);
    check(led[1] && !led4_r && led4_g, "pynq_sw00_clean_demo");

    // 3. Single-bit SEU corrected & healed -> Yellow LD4
    sw = 2'b01;
    press_btn(1);
    repeat (60) @(posedge clk);
    check(led[1] && led4_r && led4_g && !led4_b, "pynq_sw01_seu_yellow");

    // 4. Double-bit MBU detected without write-back -> Red LD4
    sw = 2'b10;
    press_btn(1);
    repeat (60) @(posedge clk);
    check(led[1] && led4_r && !led4_g && !led4_b, "pynq_sw10_mbu_red");

    // 5. Stuck-at-1 on ECC bit 35 caught by March C- -> Red LD5, LD3=0
    sw = 2'b11;
    press_btn(2);
    wc = 0;
    while (wc < 20000 && !led5_r) begin @(posedge clk); wc = wc + 1; end
    repeat (20) @(posedge clk);
    check(led[2] && !led[3] && led5_r && !led5_g, "pynq_sw11_mbist_red_fail");

    // 6. Scrub sweep + clear alerts restores LD4 green
    sw = 2'b00;
    press_btn(3);
    repeat (3500) @(posedge clk);
    check(!led4_r && led4_g, "pynq_btn3_scrub_clears_alerts");

    $display("SUMMARY: memshield_pynq passed=%0d failed=%0d", pass_cnt, fail_cnt);
    if (fail_cnt != 0) $fatal(1, "PYNQ-Z2 core testbench failed");
    $finish;
  end
endmodule
