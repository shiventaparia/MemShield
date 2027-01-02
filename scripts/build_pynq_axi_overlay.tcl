# Build a full Zynq PS7 + AXI4-Lite MemShield Overlay (.bit + .hwh) for PYNQ-Z2.
# Maps MemShield (4 KiB ECC BRAM + 16 CSRs) at 0x43C0_0000 for Jupyter MMIO access.
# Usage: vivado -mode batch -source scripts/build_pynq_axi_overlay.tcl

set root [file normalize [file join [file dirname [info script]] ..]]
set proj_dir [file join $root build pynq_z2_axi]
file mkdir $proj_dir
set_param general.maxThreads 4

create_project memshield_axi $proj_dir -part xc7z020clg400-1 -force

# Add MemShield RTL sources as Verilog-2001/SV module reference
# Note: Vivado BD module reference requires a Verilog-2001 wrapper (.v).
add_files -norecurse [list \
    [file join $root rtl prim_secded_39_32_enc.sv] \
    [file join $root rtl prim_secded_39_32_dec.sv] \
    [file join $root rtl memshield_mbist.sv] \
    [file join $root rtl memshield_bisr.sv] \
    [file join $root rtl memshield_scrubber.sv] \
    [file join $root rtl memshield_sram_ff.sv] \
    [file join $root rtl memshield_sram_bram.sv] \
    [file join $root rtl memshield_ctrl.sv] \
    [file join $root rtl memshield_axil.sv] \
    [file join $root fpga memshield_axil_bd.v]]
update_compile_order -fileset sources_1

create_bd_design "memshield_bd"

# Processing System 7 (PYNQ-Z2 defaults: 100 MHz FCLK_CLK0, external DDR + FIXED_IO)
create_bd_cell -type ip -vlnv xilinx.com:ip:processing_system7:5.5 ps7
apply_bd_automation -rule xilinx.com:bd_rule:processing_system7 -config { \
    make_external "FIXED_IO, DDR" \
    Master "Disable" \
    Slave "Disable"} [get_bd_cells ps7]
set_property -dict [list \
    CONFIG.PCW_FPGA0_PERIPHERAL_FREQMHZ {100.0} \
    CONFIG.PCW_USE_M_AXI_GP0 {1} \
    CONFIG.PCW_USE_FABRIC_INTERRUPT {1} \
    CONFIG.PCW_IRQ_F2P_INTR {1}] [get_bd_cells ps7]

# Add MemShield AXI4-Lite module reference
create_bd_cell -type module -reference memshield_axil_bd memshield_0

# Connect AXI4-Lite GP0 -> memshield_0 @ 0x43C0_0000 (64 KiB)
apply_bd_automation -rule xilinx.com:bd_rule:axi4 -config { \
    Clk_master {Auto} Clk_slave {Auto} Clk_xbar {Auto} \
    Master {/ps7/M_AXI_GP0} Slave {/memshield_0/s_axi} \
    ddr_seg {Auto} intc_ip {New AXI Interconnect} master_apm {0}} \
    [get_bd_intf_pins memshield_0/s_axi]

set_property offset 0x43C00000 [get_bd_addr_segs {ps7/Data/SEG_memshield_0_reg0}]
set_property range 64K [get_bd_addr_segs {ps7/Data/SEG_memshield_0_reg0}]

# Concat irq_ce and irq_ue into PS7 IRQ_F2P
create_bd_cell -type ip -vlnv xilinx.com:ip:xlconcat:2.1 irq_cat
set_property -dict [list CONFIG.NUM_PORTS {2}] [get_bd_cells irq_cat]
connect_bd_net [get_bd_pins memshield_0/irq_ce] [get_bd_pins irq_cat/In0]
connect_bd_net [get_bd_pins memshield_0/irq_ue] [get_bd_pins irq_cat/In1]
connect_bd_net [get_bd_pins irq_cat/dout] [get_bd_pins ps7/IRQ_F2P]

validate_bd_design
save_bd_design

make_wrapper -files [get_files memshield_bd.bd] -top
add_files -norecurse [file join $proj_dir memshield_axi.gen sources_1 bd memshield_bd hdl memshield_bd_wrapper.v]
set_property top memshield_bd_wrapper [current_fileset]

set_property strategy Flow_PerfOptimized_high [get_runs synth_1]
set_property strategy Performance_ExplorePostRoutePhysOpt [get_runs impl_1]

launch_runs impl_1 -to_step write_bitstream -jobs 4
wait_on_run impl_1

if {[get_property PROGRESS [get_runs impl_1]] ne "100%"} {
    error "AXI overlay implementation failed"
}

open_run impl_1
set wns [get_property SLACK [get_timing_paths -max_paths 1 -nworst 1 -setup]]
set whs [get_property SLACK [get_timing_paths -max_paths 1 -nworst 1 -hold]]
puts "OVERLAY_TIMING WNS=${wns}ns WHS=${whs}ns"
if {$wns < 0.0 || $whs < 0.0} {
    error "AXI overlay failed timing closure: WNS=${wns}ns WHS=${whs}ns"
}

file copy -force [file join $proj_dir memshield_axi.runs impl_1 memshield_bd_wrapper.bit] \
    [file join $proj_dir memshield.bit]
file copy -force [file join $proj_dir memshield_axi.gen sources_1 bd memshield_bd hw_handoff memshield_bd.hwh] \
    [file join $proj_dir memshield.hwh]

puts "OVERLAY_OK [file join $proj_dir memshield.bit] [file join $proj_dir memshield.hwh]"
