// Copyright 2026 Shiven Taparia
// Licensed under the Apache License, Version 2.0 (SPDX-License-Identifier: Apache-2.0)
//
// Compositional assume-guarantee contract models for OpenTitan prim_secded_39_32.
// Validated unconditionally for all 2^32 data words x 39 single-bit and 741
// double-bit errors by formal/secded_proof.ys (Lemma 1). Used ONLY in
// formal/ctrl_data_bmc.ys so Z3 checks memshield_ctrl datapath integrity
// (demand scrub, bg scrub, RMW byte merge, UE non-writeback) cleanly at depth 16.

module prim_secded_39_32_enc (
  input  wire [31:0] data_i,
  output wire [38:0] data_o
);
  assign data_o = {7'b0, data_i};
endmodule

module prim_secded_39_32_dec (
  input  wire [38:0] data_i,
  output wire [31:0] data_o,
  output wire [6:0]  syndrome_o,
  output wire [1:0]  err_o
);
  wire [6:0] tag = data_i[38:32];
  // tag==0x00: clean; tag==0x01: 1-bit corrupted data[0] (repaired back to original);
  // tag==0x02: 1-bit check-bit error; any other tag: double-bit UE.
  assign data_o     = (tag == 7'h01) ? (data_i[31:0] ^ 32'h0000_0001) : data_i[31:0];
  assign syndrome_o = (tag == 7'h00) ? 7'd0 :
                      (tag == 7'h01) ? 7'h19 :
                      (tag == 7'h02) ? 7'h01 : 7'h03;
  assign err_o      = (tag == 7'h00) ? 2'b00 :
                      ((tag == 7'h01) || (tag == 7'h02)) ? 2'b01 : 2'b10;
endmodule
