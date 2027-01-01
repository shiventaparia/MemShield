# Copyright 2026 Shiven Taparia
# Licensed under the Apache License, Version 2.0 (SPDX-License-Identifier: Apache-2.0)

RTL_CORE := \
	rtl/prim_secded_39_32_enc.sv \
	rtl/prim_secded_39_32_dec.sv \
	rtl/memshield_mbist.sv \
	rtl/memshield_bisr.sv \
	rtl/memshield_scrubber.sv \
	rtl/memshield_ctrl.sv

RTL_TOP := $(RTL_CORE) rtl/memshield_sram_ff.sv rtl/memshield_top.sv
RTL_BRAM := $(RTL_CORE) rtl/memshield_sram_bram.sv
RTL_AXIL := $(RTL_BRAM) rtl/memshield_sram_ff.sv rtl/memshield_axil.sv
RTL_PYNQ := $(RTL_BRAM) fpga/memshield_pynq_core.sv

SMT_SOLVER ?= z3

.PHONY: all test ref secded mbist fault-matrix bisr sys rand axil overlay pynq chipflow-rtl formal formal-mbist formal-bisr formal-axil formal-negctrl lint coverage mutate reliability tradeoffs synth synth-xc7 cocotb vcd regression clean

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

fault-matrix: build
	python3 scripts/fault_matrix.py

bisr: build
	iverilog -g2012 -o build/memshield_bisr.vvp $(RTL_CORE) tb/memshield_bisr_tb.sv
	vvp build/memshield_bisr.vvp

sys: build
	iverilog -g2012 -o build/memshield_sys.vvp $(RTL_TOP) tb/memshield_sys_tb.sv
	vvp build/memshield_sys.vvp

rand: build
	iverilog -g2012 -o build/memshield_rand.vvp $(RTL_TOP) tb/memshield_rand_tb.sv
	vvp build/memshield_rand.vvp +SEED=20270101

vcd: build
	iverilog -g2012 -o build/memshield_sys.vvp $(RTL_TOP) tb/memshield_sys_tb.sv
	vvp build/memshield_sys.vvp +DUMP_VCD

chipflow-rtl: build
	iverilog -g2012 -o build/memshield_chipflow.vvp $(RTL_TOP) tb/memshield_chipflow_tb.sv
	vvp build/memshield_chipflow.vvp

axil: build overlay
	iverilog -g2012 -o build/memshield_axil.vvp $(RTL_AXIL) tb/memshield_axil_tb.sv
	vvp build/memshield_axil.vvp

overlay: build
	iverilog -g2012 -s overlay_tb -o build/overlay.vvp $(RTL_AXIL) fpga/memshield_axil_bd.v tb/overlay_tb.sv
	PYTHONPATH=pynq timeout 120 python3 tb/overlay.py

pynq: build
	iverilog -g2012 -o build/memshield_pynq.vvp $(RTL_PYNQ) tb/memshield_pynq_tb.sv
	vvp build/memshield_pynq.vvp
	python3 pynq/memshield_pynq.py --selftest

mutate:
	python3 scripts/mutate.py

reliability: build
	python3 scripts/reliability_calc.py --depth 1024 --clk-mhz 100 --scrub-interval 1000 --json-out build/reliability_pynq.json

tradeoffs: build fault-matrix reliability
	python3 scripts/tradeoff_analysis.py

coverage: build
	verilator --cc --exe --build --coverage -j 0 -Wno-fatal -Wno-UNOPTFLAT \
		--top-module memshield_top $(RTL_TOP) $(CURDIR)/tb/verilator/tb_memshield_cov.cpp \
		--Mdir build/obj_cov -o Vmemshield_top
	./build/obj_cov/Vmemshield_top
	verilator_coverage --annotate build/cov_annotate --annotate-min 1 build/verilator_coverage.dat > build/cov_summary.txt
	cat build/cov_summary.txt

formal: build
	@echo "[formal 1/7] secded_proof (Yosys SAT, all 2^32 words x 39 single + 741 double)"
	timeout 120 yosys -s formal/secded_proof.ys > build/secded_proof.log
	grep -E "SAT proof|SUCCESS" build/secded_proof.log
	$(MAKE) formal-mbist
	$(MAKE) formal-bisr
	@echo "[formal 4/7] scrubber_formal (yosys-smtbmc, solver=$(SMT_SOLVER), depth=20)"
	yosys -q -s formal/scrubber_bmc.ys
	timeout 120 yosys-smtbmc -s $(SMT_SOLVER) --unroll --noprogress -t 20 build/scrubber_formal.smt2
	timeout 60 yosys-smtbmc -s $(SMT_SOLVER) --unroll --noprogress -c -t 20 build/scrubber_formal.smt2
	@echo "[formal 5/7] ctrl_formal (yosys-smtbmc, solver=$(SMT_SOLVER), depth=20)"
	yosys -q -s formal/ctrl_bmc.ys
	timeout 180 yosys-smtbmc -s $(SMT_SOLVER) --unroll --noprogress -t 20 build/ctrl_formal.smt2
	@echo "[formal 6/7] ctrl_data_formal (compositional 1-bit integrity + UE no-WB, depth=8 + covers)"
	yosys -q -s formal/ctrl_data_bmc.ys
	timeout 180 yosys-smtbmc -s $(SMT_SOLVER) --unroll --noprogress -t 8 build/ctrl_data_formal.smt2
	timeout 60 yosys-smtbmc -s $(SMT_SOLVER) --unroll --noprogress -c -t 8 build/ctrl_data_formal.smt2
	$(MAKE) formal-axil

formal-bisr: build
	@echo "[formal 3/7] bisr_formal (BMC depth=10 + UNBOUNDED k=1 induction + 6 covers)"
	yosys -q -s formal/bisr_bmc.ys
	timeout 60 yosys-smtbmc -s $(SMT_SOLVER) --unroll --noprogress -t 10 build/bisr_formal.smt2
	timeout 60 yosys-smtbmc -s $(SMT_SOLVER) --unroll --noprogress -i -t 2 build/bisr_formal.smt2
	timeout 60 yosys-smtbmc -s $(SMT_SOLVER) --unroll --noprogress -c -t 10 build/bisr_formal.smt2

formal-mbist: build
	@echo "[formal 2/6] mbist_formal (ADDR_W=4 depth=25) + mbist_induct (UNBOUNDED k=1) + mbist_full (ADDR_W=1 depth=38 + covers)"
	yosys -q -s formal/mbist_bmc.ys
	timeout 120 yosys-smtbmc -s $(SMT_SOLVER) --unroll --noprogress -t 25 build/mbist_formal.smt2
	yosys -q -s formal/mbist_induct_bmc.ys
	timeout 120 yosys-smtbmc -s $(SMT_SOLVER) --unroll --noprogress -t 2 build/mbist_induct_formal.smt2
	timeout 120 yosys-smtbmc -s $(SMT_SOLVER) --unroll --noprogress -i -t 2 build/mbist_induct_formal.smt2
	yosys -q -s formal/mbist_full_bmc.ys
	timeout 180 yosys-smtbmc -s $(SMT_SOLVER) --unroll --noprogress -t 38 build/mbist_full_formal.smt2
	timeout 120 yosys-smtbmc -s $(SMT_SOLVER) --unroll --noprogress -c -t 38 build/mbist_full_formal.smt2

formal-negctrl: build
	python3 scripts/formal_negctrl.py

formal-axil: build
	@echo "[formal 6/6] AXI4-Lite scoreboard and covers (solver=$(SMT_SOLVER), depth=12)"
	yosys -q -s formal/axil_bmc.ys
	timeout 180 yosys-smtbmc -s $(SMT_SOLVER) --unroll --noprogress -t 12 build/axil_formal.smt2
	timeout 120 yosys-smtbmc -s $(SMT_SOLVER) --unroll --noprogress -c -t 12 build/axil_formal.smt2

lint:
	verilator --lint-only -Wall --top-module memshield_top $(RTL_TOP)
	verilator --lint-only -Wall --top-module memshield_axil $(RTL_AXIL)
	verilator --lint-only -Wall --top-module memshield_pynq_core $(RTL_PYNQ)

synth: build synth-xc7
	yosys -q -s scripts/synth_generic.ys
	cat build/synth_top_stat.txt

synth-xc7: build
	yosys -q -p "read_verilog -sv $(RTL_AXIL) fpga/memshield_axil_bd.v; \
		synth_xilinx -family xc7 -noiopad -top memshield_axil_bd; \
		check -assert; select -assert-any t:RAMB18E1 t:RAMB36E1; \
		tee -o build/synth_xc7_stat.txt stat -tech xilinx"
	cat build/synth_xc7_stat.txt

cocotb:
	$(MAKE) -C tb/cocotb

test: ref secded mbist fault-matrix bisr sys rand axil pynq chipflow-rtl

regression: test mutate coverage lint reliability synth formal formal-negctrl

clean:
	rm -rf build tb/cocotb/sim_build tb/cocotb/results.xml
