# Copyright 2026 Shiven Taparia
# Licensed under the Apache License, Version 2.0 (SPDX-License-Identifier: Apache-2.0)

RTL_CORE := \
	rtl/prim_secded_39_32_enc.sv \
	rtl/prim_secded_39_32_dec.sv \
	rtl/memshield_mbist.sv \
	rtl/memshield_scrubber.sv \
	rtl/memshield_ctrl.sv

RTL_TOP := $(RTL_CORE) rtl/memshield_sram_ff.sv rtl/memshield_top.sv

SMT_SOLVER ?= z3

.PHONY: all test ref secded mbist sys chipflow-rtl formal lint synth cocotb vcd clean

all: ref secded mbist sys chipflow-rtl formal lint synth

build:
	mkdir -p build

ref: build
	python3 scripts/secded_ref.py --json-out build/secded_ref.json

secded: build
	iverilog -g2012 -o build/secded_exhaustive.vvp \
		rtl/prim_secded_39_32_enc.sv rtl/prim_secded_39_32_dec.sv \
		tb/secded_exhaustive_tb.sv
	vvp build/secded_exhaustive.vvp

mbist: build
	iverilog -g2012 -o build/mbist_faults.vvp \
		rtl/memshield_mbist.sv tb/sram_fault_model.sv tb/mbist_faults_tb.sv
	vvp build/mbist_faults.vvp

sys: build
	iverilog -g2012 -o build/memshield_sys.vvp $(RTL_TOP) tb/memshield_sys_tb.sv
	vvp build/memshield_sys.vvp

vcd: build
	iverilog -g2012 -o build/memshield_sys.vvp $(RTL_TOP) tb/memshield_sys_tb.sv
	vvp build/memshield_sys.vvp +DUMP_VCD

chipflow-rtl: build
	iverilog -g2012 -o build/memshield_chipflow.vvp $(RTL_TOP) tb/memshield_chipflow_tb.sv
	vvp build/memshield_chipflow.vvp

formal: build
	@echo "[formal 1/3] secded_proof (Yosys SAT, all 2^32 words x 39 single + 741 double)"
	timeout 120 yosys -s formal/secded_proof.ys > build/secded_proof.log
	grep -E "SAT proof|SUCCESS" build/secded_proof.log
	@echo "[formal 2/3] mbist_formal (yosys-smtbmc, solver=$(SMT_SOLVER), depth=25)"
	yosys -q -s formal/mbist_bmc.ys
	timeout 120 yosys-smtbmc -s $(SMT_SOLVER) --unroll --noprogress -t 25 build/mbist_formal.smt2
	@echo "[formal 3/3] ctrl_formal (yosys-smtbmc, solver=$(SMT_SOLVER), depth=20)"
	yosys -q -s formal/ctrl_bmc.ys
	timeout 180 yosys-smtbmc -s $(SMT_SOLVER) --unroll --noprogress -t 20 build/ctrl_formal.smt2

lint:
	verilator --lint-only -Wall --top-module memshield_top $(RTL_TOP)

synth: build
	yosys -q -s scripts/synth_generic.ys
	cat build/synth_top_stat.txt

cocotb:
	$(MAKE) -C tb/cocotb

test: ref secded mbist sys chipflow-rtl

clean:
	rm -rf build tb/cocotb/sim_build tb/cocotb/results.xml
