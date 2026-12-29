// Copyright 2026 Shiven Taparia
// Licensed under the Apache License, Version 2.0 (SPDX-License-Identifier: Apache-2.0)
//
// Exhaustive RTL testbench for OpenTitan prim_secded_39_32_enc / dec.
// Verifies across 70 data patterns (6 corner + 64 LFSR):
//   - 0-bit errors: err == 2'b00, syndrome == 0, data_o == data
//   - All 39 single-bit fault positions: err == 2'b01, data_o == data, syndrome != 0
//   - All 741 double-bit fault pairs: err == 2'b10, syndrome != 0
// Also characterizes all 9,139 triple-bit error patterns on codeword(0).

`timescale 1ns/1ps

module secded_exhaustive_tb;
  reg  [31:0] enc_in;
  wire [38:0] enc_out;
  reg  [38:0] dec_in;
  wire [31:0] dec_out;
  wire [6:0]  syndrome;
  wire [1:0]  err;

  prim_secded_39_32_enc u_enc (
    .data_i (enc_in),
    .data_o (enc_out)
  );

  prim_secded_39_32_dec u_dec (
    .data_i     (dec_in),
    .data_o     (dec_out),
    .syndrome_o (syndrome),
    .err_o      (err)
  );

  integer p, i, j, k;
  integer clean_pass, single_pass, double_pass, fail_cnt;
  integer t_total, t_ce, t_ue, t_silent, t_mis;
  reg [31:0] lfsr;
  reg [31:0] pattern;
  reg [38:0] cw;

  function [31:0] next_lfsr(input [31:0] s);
    next_lfsr = {s[30:0], s[31] ^ s[21] ^ s[1] ^ s[0]};
  endfunction

  initial begin
    clean_pass  = 0;
    single_pass = 0;
    double_pass = 0;
    fail_cnt    = 0;
    lfsr        = 32'hACE1_B5D7;

    for (p = 0; p < 70; p = p + 1) begin
      case (p)
        0: pattern = 32'h0000_0000;
        1: pattern = 32'hFFFF_FFFF;
        2: pattern = 32'hAAAA_AAAA;
        3: pattern = 32'h5555_5555;
        4: pattern = 32'hDEAD_BEEF;
        5: pattern = 32'h1234_5678;
        default: begin
          lfsr = next_lfsr(lfsr);
          pattern = lfsr;
        end
      endcase

      enc_in = pattern;
      #1;
      cw = enc_out;

      // 0-bit check
      dec_in = cw;
      #1;
      if (dec_out === pattern && err === 2'b00 && syndrome === 7'd0) begin
        clean_pass = clean_pass + 1;
      end else begin
        $display("FAIL: clean p=%0d data=%08h got=%08h err=%b syn=%02h",
                 p, pattern, dec_out, err, syndrome);
        fail_cnt = fail_cnt + 1;
      end

      // All 39 single-bit positions (32 data + 7 ECC check bits)
      for (i = 0; i < 39; i = i + 1) begin
        dec_in = cw ^ (39'd1 << i);
        #1;
        if (dec_out === pattern && err === 2'b01 && syndrome !== 7'd0) begin
          single_pass = single_pass + 1;
        end else begin
          $display("FAIL: single p=%0d bit=%0d data=%08h got=%08h err=%b syn=%02h",
                   p, i, pattern, dec_out, err, syndrome);
          fail_cnt = fail_cnt + 1;
        end
      end

      // All 741 double-bit pairs C(39, 2)
      for (i = 0; i < 39; i = i + 1) begin
        for (j = i + 1; j < 39; j = j + 1) begin
          dec_in = cw ^ (39'd1 << i) ^ (39'd1 << j);
          #1;
          if (err === 2'b10 && syndrome !== 7'd0) begin
            double_pass = double_pass + 1;
          end else begin
            $display("FAIL: double p=%0d pair=(%0d,%0d) err=%b syn=%02h",
                     p, i, j, err, syndrome);
            fail_cnt = fail_cnt + 1;
          end
        end
      end
    end

    // Triple-bit characterization (exact linear property across C(39,3) = 9139 triples)
    enc_in = 32'h0000_0000;
    #1;
    cw = enc_out;
    t_total = 0; t_ce = 0; t_ue = 0; t_silent = 0; t_mis = 0;
    for (i = 0; i < 39; i = i + 1) begin
      for (j = i + 1; j < 39; j = j + 1) begin
        for (k = j + 1; k < 39; k = k + 1) begin
          dec_in = cw ^ (39'd1 << i) ^ (39'd1 << j) ^ (39'd1 << k);
          #1;
          t_total = t_total + 1;
          if (err === 2'b00) t_silent = t_silent + 1;
          else if (err === 2'b01) begin
            t_ce = t_ce + 1;
            if (dec_out !== 32'h0) t_mis = t_mis + 1;
          end else if (err === 2'b10) t_ue = t_ue + 1;
        end
      end
    end

    $display("PASS: clean=%0d/70 single=%0d/2730 double=%0d/51870 failures=%0d",
             clean_pass, single_pass, double_pass, fail_cnt);
    $display("INFO: triple_total=%0d triple_ce=%0d triple_miscorrect=%0d triple_ue=%0d triple_silent=%0d",
             t_total, t_ce, t_mis, t_ue, t_silent);

    if (fail_cnt != 0 || clean_pass != 70 || single_pass != 2730 || double_pass != 51870) begin
      $fatal(1, "SECDED exhaustive verification failed");
    end
    $finish;
  end
endmodule
