# Build standalone PL-only MemShield PYNQ-Z2 bitstream (4 KiB ECC BRAM @ 100 MHz).
# Usage: vivado -mode batch -source scripts/build_pynq_pl.tcl

set root [file normalize [file join [file dirname [info script]] ..]]
set out  [file join $root build pynq_z2_pl]
file mkdir $out
set_param general.maxThreads 4

read_verilog -sv [list \
    [file join $root rtl prim_secded_39_32_enc.sv] \
    [file join $root rtl prim_secded_39_32_dec.sv] \
    [file join $root rtl memshield_mbist.sv] \
    [file join $root rtl memshield_bisr.sv] \
    [file join $root rtl memshield_scrubber.sv] \
    [file join $root rtl memshield_sram_bram.sv] \
    [file join $root rtl memshield_ctrl.sv] \
    [file join $root fpga memshield_pynq_core.sv] \
    [file join $root fpga memshield_pynq_z2.sv]]

read_xdc [file join $root fpga memshield_pynq_z2.xdc]

synth_design -top memshield_pynq_z2 -part xc7z020clg400-1
opt_design
place_design
route_design

report_route_status -file [file join $out route.rpt]
report_utilization  -file [file join $out utilization.rpt]
report_timing_summary -delay_type min_max -report_unconstrained -file [file join $out timing.rpt]
report_power        -file [file join $out power.rpt]
report_drc          -file [file join $out drc.rpt]

set wns [get_property SLACK [get_timing_paths -delay_type max]]
set whs [get_property SLACK [get_timing_paths -delay_type min]]
set bram36 [llength [get_cells -hierarchical -quiet -filter {REF_NAME == RAMB36E1}]]
set bram18 [llength [get_cells -hierarchical -quiet -filter {REF_NAME == RAMB18E1}]]
puts "PYNQ_Z2_PL WNS=$wns WHS=$whs RAMB36E1=$bram36 RAMB18E1=$bram18"

if {$wns < 0 || $whs < 0} {
    error "PYNQ-Z2 100 MHz timing failed: WNS=$wns WHS=$whs"
}

write_bitstream -force [file join $out memshield_pynq_z2.bit]
puts "BITSTREAM_OK [file join $out memshield_pynq_z2.bit]"
