# Out-of-context Vivado implementation & Fmax sweep on XC7Z020 (PYNQ-Z2).
# Usage: vivado -mode batch -source scripts/build_pynq_impl.tcl -tclargs axil|ctrl_ff

set root [file normalize [file join [file dirname [info script]] ..]]
set mode [lindex $argv 0]
if {$mode eq ""} {set mode axil}

set out [file join $root build "xc7z020_$mode"]
file mkdir $out
set_param general.maxThreads 4

set srcs [list \
    [file join $root rtl prim_secded_39_32_enc.sv] \
    [file join $root rtl prim_secded_39_32_dec.sv] \
    [file join $root rtl memshield_mbist.sv] \
    [file join $root rtl memshield_bisr.sv] \
    [file join $root rtl memshield_scrubber.sv] \
    [file join $root rtl memshield_sram_ff.sv] \
    [file join $root rtl memshield_sram_bram.sv] \
    [file join $root rtl memshield_ctrl.sv] \
    [file join $root rtl memshield_top.sv] \
    [file join $root rtl memshield_axil.sv]]

read_verilog -sv $srcs

if {$mode eq "axil"} {
    set top memshield_axil
    set clk_port s_axi_aclk
    set target_ns 10.000
} elseif {$mode eq "ctrl_ff"} {
    set top memshield_top
    set clk_port clk
    set target_ns 10.000
} else {
    error "Expected mode: axil or ctrl_ff"
}

synth_design -top $top -part xc7z020clg400-1 -mode out_of_context
create_clock -name sys_clk -period $target_ns [get_ports $clk_port]
set_input_delay  2.0 -clock sys_clk [get_ports -filter "DIRECTION == IN && NAME != $clk_port"]
set_output_delay 2.0 -clock sys_clk [all_outputs]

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

# Binary-search Fmax on the routed netlist (keeping 2 ns I/O budgets)
set lo 50.0
set hi 300.0
for {set i 0} {$i < 12} {incr i} {
    set mid [expr {($lo + $hi) / 2.0}]
    set per [expr {1000.0 / $mid}]
    create_clock -name sys_clk -period $per [get_ports $clk_port]
    set_input_delay  2.0 -clock sys_clk [get_ports -filter "DIRECTION == IN && NAME != $clk_port"]
    set_output_delay 2.0 -clock sys_clk [all_outputs]
    set s [get_property SLACK [get_timing_paths -delay_type max]]
    if {$s >= 0.0} {set lo $mid} else {set hi $mid}
}

puts "XC7Z020_OOC mode=$mode WNS=$wns WHS=$whs RAMB36E1=$bram36 RAMB18E1=$bram18 FMAX_MHZ=[format %.2f $lo]"
