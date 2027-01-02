// Copyright 2026 Shiven Taparia
// Licensed under the Apache License, Version 2.0 (SPDX-License-Identifier: Apache-2.0)
//
// Unbounded 1-step k-induction properties for 7-background memshield_mbist.

reg [DATA_W-1:0] f_bg_w;
always @(*) begin
  case (bg_sel_q)
    3'd0:    f_bg_w = {DATA_W{1'b0}};
    3'd1:    f_bg_w = 39'h2A_AAAA_AAAA;
    3'd2:    f_bg_w = 39'h33_3333_3333;
    3'd3:    f_bg_w = 39'h0F_0F0F_0F0F;
    3'd4:    f_bg_w = 39'h00_FF00_FF00;
    3'd5:    f_bg_w = 39'h00_FFFF_0000;
    3'd6:    f_bg_w = 39'h7F_0000_0000;
    default: f_bg_w = {DATA_W{1'b0}};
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
  if (range_en) assume(range_base <= range_last);

  if (f_past_valid && rst_n) begin
    assert(state_q <= BIST_WRITE);
    assert(elem_q <= ELEM_CLR);
    assert(bg_sel_q <= LAST_BG);
    assert(!abort_clr_q || (elem_q == ELEM_CLR && state_q == BIST_WRITE));
    if (state_q == BIST_WRITE) assert(elem_q != ELEM_M5);
    if (state_q == BIST_READ || state_q == BIST_CHECK)
      assert(elem_q != ELEM_M0 && elem_q != ELEM_CLR);

    assert(busy == (state_q != BIST_IDLE));
    assert(sram_req == ((state_q == BIST_READ) || (state_q == BIST_WRITE)));
    assert(sram_we == (state_q == BIST_WRITE));
    assert(sram_addr == addr_q);
    assert(fail_pulse == ((state_q == BIST_CHECK) && f_err));
    assert(fail_pulse_addr == addr_q);
    assert(min_addr_q <= max_addr_q);
    if (state_q != BIST_IDLE) assert(addr_q >= min_addr_q && addr_q <= max_addr_q);
    if (state_q == BIST_WRITE) assert(sram_wdata == f_wr_w);
  end

  if (f_past_valid && $past(rst_n) && rst_n) begin
    if (!$past(abort && busy)) begin
      case ($past(state_q))
        BIST_IDLE: begin
          if ($past(start)) begin
            assert(state_q == BIST_WRITE && elem_q == ELEM_M0);
            assert(min_addr_q == ($past(range_en) ? $past(range_base) : ZERO_ADDR));
            assert(max_addr_q == ($past(range_en) ? $past(range_last) : LAST_ADDR));
            assert(addr_q == ($past(range_en) ? $past(range_base) : ZERO_ADDR));
            assert(all_bg_q == $past(all_bg_en));
            assert(bg_sel_q == ($past(all_bg_en) ? 3'd0 : (($past(bg_sel) <= LAST_BG) ? $past(bg_sel) : 3'd0)));
            assert(march_cyc == 32'd0 && init_cyc == 32'd0 && !done && !fail);
            assert(fail_cnt == 12'd0 && !abort_clr_q && bg_fail_mask == 7'd0);
          end else begin
            assert(state_q == BIST_IDLE);
            if ($past(clr_status)) begin
              assert(!done && !fail && fail_cnt == 12'd0 && bg_fail_mask == 7'd0);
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
            if ($past(addr_q) == $past(max_addr_q)) begin
              if ($past(all_bg_q) && ($past(bg_sel_q) < LAST_BG))
                assert(bg_sel_q == ($past(bg_sel_q) + 3'd1) && elem_q == ELEM_M0 && addr_q == $past(min_addr_q) && state_q == BIST_WRITE);
              else
                assert(elem_q == ELEM_CLR && addr_q == $past(min_addr_q) && state_q == BIST_WRITE);
            end else begin
              assert(elem_q == ELEM_M5 && addr_q == ($past(addr_q) + ONE_ADDR) && state_q == BIST_READ);
            end
          end else begin
            assert(elem_q == $past(elem_q) && addr_q == $past(addr_q) && state_q == BIST_WRITE);
          end
          if ($past(f_err)) begin
            assert(fail && bg_fail_mask[$past(bg_sel_q)]);
            if (!$past(fail)) begin
              assert(fail_addr == $past(addr_q));
              assert(fail_elem == $past(elem_q));
              assert(fail_mask == $past(f_mis));
              assert(first_fail_bg == $past(bg_sel_q));
            end else begin
              assert(fail_addr == $past(fail_addr));
              assert(fail_elem == $past(fail_elem));
              assert(fail_mask == $past(fail_mask));
              assert(first_fail_bg == $past(first_fail_bg));
            end
            if ($past(fail_cnt) == 12'hFFF) assert(fail_cnt == 12'hFFF);
            else assert(fail_cnt == ($past(fail_cnt) + 12'd1));
          end
        end
        BIST_WRITE: begin
          case ($past(elem_q))
            ELEM_M0: begin
              if ($past(addr_q) == $past(max_addr_q))
                assert(elem_q == ELEM_M1 && addr_q == $past(min_addr_q) && state_q == BIST_READ);
              else
                assert(elem_q == ELEM_M0 && addr_q == ($past(addr_q) + ONE_ADDR) && state_q == BIST_WRITE);
            end
            ELEM_M1: begin
              if ($past(addr_q) == $past(max_addr_q))
                assert(elem_q == ELEM_M2 && addr_q == $past(min_addr_q) && state_q == BIST_READ);
              else
                assert(elem_q == ELEM_M1 && addr_q == ($past(addr_q) + ONE_ADDR) && state_q == BIST_READ);
            end
            ELEM_M2: begin
              if ($past(addr_q) == $past(max_addr_q))
                assert(elem_q == ELEM_M3 && addr_q == $past(max_addr_q) && state_q == BIST_READ);
              else
                assert(elem_q == ELEM_M2 && addr_q == ($past(addr_q) + ONE_ADDR) && state_q == BIST_READ);
            end
            ELEM_M3: begin
              if ($past(addr_q) == $past(min_addr_q))
                assert(elem_q == ELEM_M4 && addr_q == $past(max_addr_q) && state_q == BIST_READ);
              else
                assert(elem_q == ELEM_M3 && addr_q == ($past(addr_q) - ONE_ADDR) && state_q == BIST_READ);
            end
            ELEM_M4: begin
              if ($past(addr_q) == $past(min_addr_q))
                assert(elem_q == ELEM_M5 && addr_q == $past(min_addr_q) && state_q == BIST_READ);
              else
                assert(elem_q == ELEM_M4 && addr_q == ($past(addr_q) - ONE_ADDR) && state_q == BIST_READ);
            end
            ELEM_CLR: begin
              if ($past(addr_q) == $past(max_addr_q)) begin
                assert(state_q == BIST_IDLE && !busy);
                assert(done == !$past(abort_clr_q));
                if (!$past(abort_clr_q)) begin
                  assert(bg_last_done == $past(bg_sel_q));
                  assert(bg_all_done == $past(all_bg_q));
                end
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
        assert(addr_q == $past(min_addr_q) && state_q == BIST_WRITE);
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
