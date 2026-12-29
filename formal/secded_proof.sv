// Copyright 2026 Shiven Taparia
// Licensed under the Apache License, Version 2.0 (SPDX-License-Identifier: Apache-2.0)
//
// Unbounded formal proof for OpenTitan prim_secded_39_32_{enc,dec} over ALL
// 2^32 data words simultaneously (proved via Yosys native SAT in < 2 seconds):
//   - Zero-bit error: err == 2'b00, syndrome == 0, data_o == data_i
//   - All 39 single-bit error positions: err == 2'b01, syndrome != 0, data_o == data_i
//   - All 741 double-bit error pairs:    err == 2'b10, syndrome != 0
// Uses guarded assertions (no $assume) so Yosys `sat -prove-asserts -verify`
// proves the full theorem directly.

module secded_proof (
  input wire [31:0] data_i,
  input wire [5:0]  pos_a,
  input wire [5:0]  pos_b
);

  function [38:0] onehot39(input [5:0] idx);
    integer i;
    begin
      onehot39 = 39'd0;
      for (i = 0; i < 39; i = i + 1) begin
        if (idx == i[5:0]) onehot39[i] = 1'b1;
      end
    end
  endfunction

  wire [38:0] e1 = onehot39(pos_a);
  wire [38:0] e2 = e1 ^ onehot39(pos_b);

  wire [38:0] cw;
  prim_secded_39_32_enc u_enc (
    .data_i (data_i),
    .data_o (cw)
  );

  wire [31:0] dec_clean, dec_1bit, dec_2bit;
  wire [6:0]  syn_clean, syn_1bit, syn_2bit;
  wire [1:0]  err_clean, err_1bit, err_2bit;

  prim_secded_39_32_dec u_dec_clean (
    .data_i     (cw),
    .data_o     (dec_clean),
    .syndrome_o (syn_clean),
    .err_o      (err_clean)
  );

  prim_secded_39_32_dec u_dec_1bit (
    .data_i     (cw ^ e1),
    .data_o     (dec_1bit),
    .syndrome_o (syn_1bit),
    .err_o      (err_1bit)
  );

  prim_secded_39_32_dec u_dec_2bit (
    .data_i     (cw ^ e2),
    .data_o     (dec_2bit),
    .syndrome_o (syn_2bit),
    .err_o      (err_2bit)
  );

  always @(*) begin
    // 0-bit invariant over all 2^32 words
    assert(err_clean == 2'b00 && syn_clean == 7'd0 && dec_clean == data_i);

    if (pos_a < 6'd39) begin
      // 1-bit SEC invariant over all 2^32 words x all 39 positions
      assert(err_1bit == 2'b01 && syn_1bit != 7'd0 && dec_1bit == data_i);

      if (pos_b < 6'd39 && pos_a < pos_b) begin
        // 2-bit DED invariant over all 2^32 words x all 741 pairs
        assert(err_2bit == 2'b10 && syn_2bit != 7'd0);
      end
    end
  end

endmodule
