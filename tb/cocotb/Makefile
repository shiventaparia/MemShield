# Copyright 2026 Shiven Taparia
# Licensed under the Apache License, Version 2.0 (SPDX-License-Identifier: Apache-2.0)

TOPLEVEL_LANG ?= verilog
SIM ?= icarus
WAVES ?= 0

PWD := $(shell pwd)
VERILOG_SOURCES := \
	$(PWD)/../../rtl/prim_secded_39_32_enc.sv \
	$(PWD)/../../rtl/prim_secded_39_32_dec.sv \
	$(PWD)/../../rtl/memshield_mbist.sv \
	$(PWD)/../../rtl/memshield_bisr.sv \
	$(PWD)/../../rtl/memshield_scrubber.sv \
	$(PWD)/../../rtl/memshield_sram_ff.sv \
	$(PWD)/../../rtl/memshield_ctrl.sv \
	$(PWD)/../../rtl/memshield_top.sv

TOPLEVEL := memshield_top
MODULE := test_memshield

ifeq ($(SIM),icarus)
	COMPILE_ARGS += -g2012
endif

include $(shell cocotb-config --makefiles)/Makefile.sim
