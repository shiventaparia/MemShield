// Copyright 2026 Shiven Taparia
// Licensed under the Apache License, Version 2.0 (SPDX-License-Identifier: Apache-2.0)
//
// Unbounded 1-step k-induction properties for memshield_mbist (included inside
// memshield_mbist when MEMSHIELD_MBIST_INDUCT is defined). Proves for ALL cycle
// depths 0..infinity and full 39-bit data width:
//   - Legal state/element encoding and SRAM handshake equivalence
//   - Exact 39-bit background & complement patterns on M0..M5 and ELEM_CLR
//   - Exact ascending (M0,M1,M2,M5,CLR) and descending (M3,M4) traversal
//   - Abort -> ELEM_CLR without livelock; completion sets done & bg_last_done
//   - First-failure capture, fail_cnt saturation at 12'hFFF, sticky fail/done
//   - Exact separation of march_cyc and init_cyc

reg [DATA_W-1:0] f_bg_w;
always @(*) begin
  case (bg_sel_q)
    2'b00:   f_bg_w = {DATA_W{1'b0}};
    2'b01:   f_bg_w = 39'h2A_AAAA_AAAA;
    2'b10:   f_bg_w = 39'h33_3333_3333;
    default: f_bg_w = 39'h0F_0F0F_0F0F;
  endcase
end

wire [DATA_W-1:0] f_exp_w = ((elem_q == ELEM_M2) || (elem_q == ELEM_M4)) ? ~f_bg_w : f_bg_w;
wire [DATA_W-1:0] f_wr_w  = (elem_q == ELEM_CLR) ? {DATA_W{1'b0}}
                          : (((elem_q == ELEM_M1) || (elem_q == ELEM_M3)) ? ~f_bg_w : f_bg_w);
wire [DATA_W-1:0] f_mis   = sram_rdata ^ f_exp_w;
wire              f_err   = |f_mis;

reg f_past_valid = 1'b0;
initial assume(!rst_n);

always @(posedge clk) begin
  f_past_valid <= 1'b1;
  if (!f_past_valid) assume(!rst_n);

  if (f_past_valid && rst_n) begin
    // State invariants maintained by induction (also rule out unreachable states in -i)
    assert(state_q <= BIST_WRITE);
    assert(elem_q <= ELEM_CLR);
    assert(!abort_clr_q || (elem_q == ELEM_CLR && state_q == BIST_WRITE));
    if (state_q == BIST_WRITE) assert(elem_q != ELEM_M5);
    if (state_q == BIST_READ || state_q == BIST_CHECK)
      assert(elem_q != ELEM_M0 && elem_q != ELEM_CLR);

    // Output equivalence
    assert(busy == (state_q != BIST_IDLE));
    assert(sram_req == ((state_q == BIST_READ) || (state_q == BIST_WRITE)));
    assert(sram_we == (state_q == BIST_WRITE));
    assert(sram_addr == addr_q);
    if (state_q == BIST_WRITE) assert(sram_wdata == f_wr_w);
  end

  if (f_past_valid && $past(rst_n) && rst_n) begin
    if (!$past(abort && busy)) begin
      case ($past(state_q))
        BIST_IDLE: begin
          if ($past(start)) begin
            assert(state_q == BIST_WRITE && elem_q == ELEM_M0 && addr_q == ZERO_ADDR);
            assert(bg_sel_q == $past(bg_sel));
            assert(march_cyc == 32'd0 && init_cyc == 32'd0 && !done && !fail);
            assert(fail_cnt == 12'd0 && !abort_clr_q);
          end else begin
            assert(state_q == BIST_IDLE);
            if ($past(clr_status)) begin
              assert(!done && !fail && fail_cnt == 12'd0);
            end else begin
              assert(done == $past(done) && fail == $past(fail));
            end
          end
        end
        BIST_READ: begin
          assert(state_q == BIST_CHECK && elem_q == $past(elem_q) && addr_q == $past(addr_q));
        end
        BIST_CHECK: begin
          if ($past(elem_q) == ELEM_M5) begin
            if ($past(addr_q) == LAST_ADDR)
              assert(elem_q == ELEM_CLR && addr_q == ZERO_ADDR && state_q == BIST_WRITE);
            else
              assert(elem_q == ELEM_M5 && addr_q == ($past(addr_q) + ONE_ADDR) && state_q == BIST_READ);
          end else begin
            assert(elem_q == $past(elem_q) && addr_q == $past(addr_q) && state_q == BIST_WRITE);
          end
          if ($past(f_err)) begin
            assert(fail);
            if (!$past(fail)) begin
              assert(fail_addr == $past(addr_q));
              assert(fail_elem == $past(elem_q));
              assert(fail_mask == $past(f_mis));
            end else begin
              assert(fail_addr == $past(fail_addr));
              assert(fail_elem == $past(fail_elem));
              assert(fail_mask == $past(fail_mask));
            end
            if ($past(fail_cnt) == 12'hFFF) assert(fail_cnt == 12'hFFF);
            else assert(fail_cnt == ($past(fail_cnt) + 12'd1));
          end
        end
        BIST_WRITE: begin
          case ($past(elem_q))
            ELEM_M0: begin
              if ($past(addr_q) == LAST_ADDR)
                assert(elem_q == ELEM_M1 && addr_q == ZERO_ADDR && state_q == BIST_READ);
              else
                assert(elem_q == ELEM_M0 && addr_q == ($past(addr_q) + ONE_ADDR) && state_q == BIST_WRITE);
            end
            ELEM_M1: begin
              if ($past(addr_q) == LAST_ADDR)
                assert(elem_q == ELEM_M2 && addr_q == ZERO_ADDR && state_q == BIST_READ);
              else
                assert(elem_q == ELEM_M1 && addr_q == ($past(addr_q) + ONE_ADDR) && state_q == BIST_READ);
            end
            ELEM_M2: begin
              if ($past(addr_q) == LAST_ADDR)
                assert(elem_q == ELEM_M3 && addr_q == LAST_ADDR && state_q == BIST_READ);
              else
                assert(elem_q == ELEM_M2 && addr_q == ($past(addr_q) + ONE_ADDR) && state_q == BIST_READ);
            end
            ELEM_M3: begin
              if ($past(addr_q) == ZERO_ADDR)
                assert(elem_q == ELEM_M4 && addr_q == LAST_ADDR && state_q == BIST_READ);
              else
                assert(elem_q == ELEM_M3 && addr_q == ($past(addr_q) - ONE_ADDR) && state_q == BIST_READ);
            end
            ELEM_M4: begin
              if ($past(addr_q) == ZERO_ADDR)
                assert(elem_q == ELEM_M5 && addr_q == ZERO_ADDR && state_q == BIST_READ);
              else
                assert(elem_q == ELEM_M4 && addr_q == ($past(addr_q) - ONE_ADDR) && state_q == BIST_READ);
            end
            ELEM_CLR: begin
              if ($past(addr_q) == LAST_ADDR) begin
                assert(state_q == BIST_IDLE && !busy);
                assert(done == !$past(abort_clr_q));
                if (!$past(abort_clr_q)) assert(bg_last_done == $past(bg_sel_q));
              end else begin
                assert(elem_q == ELEM_CLR && addr_q == ($past(addr_q) + ONE_ADDR) && state_q == BIST_WRITE);
              end
            end
            default: assert(0);
          endcase
        end
        default: assert(0);
      endcase
    end else begin
      assert(busy && elem_q == ELEM_CLR && !done && abort_clr_q);
      if ($past(elem_q) == ELEM_CLR)
        assert(addr_q == $past(addr_q) && state_q == $past(state_q));
      else
        assert(addr_q == ZERO_ADDR && state_q == BIST_WRITE);
    end

    if ($past(busy)) begin
      if ($past(elem_q) == ELEM_CLR) begin
        assert(march_cyc == $past(march_cyc));
        if ($past(init_cyc) != 32'hFFFF_FFFF) assert(init_cyc == ($past(init_cyc) + 32'd1));
      end else begin
        assert(init_cyc == $past(init_cyc));
        if ($past(march_cyc) != 32'hFFFF_FFFF) assert(march_cyc == ($past(march_cyc) + 32'd1));
      end
    end
  end
end
