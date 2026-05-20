################################################################################
# Block Design: ai_net_congestion_killer (v4, FREQ_HZ-fixed)
#
# Two-stage script:
#   STAGE 1: Re-package IP with proper ASSOCIATED_BUSIF clock-interface
#            associations (fixes the root cause - IP currently has hardcoded
#            FREQ_HZ=100M on all interfaces, doesn't inherit from clock).
#   STAGE 2: Build BD single-clock @ 100 MHz with FREQ_HZ override as a
#            fallback in case re-packaging didn't fully propagate.
#
# After this completes successfully, run:
#   reset_run synth_1
#   launch_runs impl_1 -to_step write_bitstream -jobs 4
#   wait_on_run impl_1
#
# Author: John Bagshaw
################################################################################

set BD_NAME       "ai_net_congestion_killer_bd"
set IP_INST_NAME  "ai_congestion_killer"
set IP_VLNV       "user.org:user:ai_net_congestion_killer_ip:1.0"
set IP_VLNV_PAT   "*ai_net_congestion_killer*"

set REPO_ROOT [file normalize [file join [file dirname [info script]] ..]]
set IP_REPO   [file join $REPO_ROOT "ip_repo"]
set IP_XML    [file join $IP_REPO "ai_net_congestion_killer_ip" "component.xml"]
set MAIN_PROJ "ai_net_congestion_killer_soc"

puts "============================================================"
puts "BD build v4 (re-package + FREQ_HZ fix)"
puts "============================================================"

# ============================================================================
# STAGE 1: Re-package IP with proper clock-interface associations
# ============================================================================
if {[file exists $IP_XML]} {
    puts ""
    puts ">>> STAGE 1: Re-packaging IP <<<"
    puts ""

    # Close any open BD designs to avoid conflicts during IP edit
    foreach bd_design [get_bd_designs -quiet] {
        catch {close_bd_design $bd_design}
    }

    # Open the IP for editing
    if {[catch {ipx::open_core $IP_XML} err]} {
        puts "WARN: could not open IP core: $err"
        puts "      proceeding without re-packaging - will rely on FREQ_HZ override"
    } else {
        set core [ipx::current_core]
        puts "Opened IP core for editing."

        # Associate interfaces with their clocks and resets
        # Data plane interfaces -> aclk_data / aresetn_data
        foreach busif {s_axis m_axis m_action_axis} {
            catch {ipx::associate_bus_interfaces -clock aclk_data -busif $busif $core}
            catch {ipx::associate_bus_interfaces -reset aresetn_data -busif $busif $core}
            puts "  Associated $busif <- aclk_data / aresetn_data"
        }

        # Control plane -> aclk_axi / aresetn_axi
        catch {ipx::associate_bus_interfaces -clock aclk_axi -busif s_axil $core}
        catch {ipx::associate_bus_interfaces -reset aresetn_axi -busif s_axil $core}
        puts "  Associated s_axil <- aclk_axi / aresetn_axi"

        # Re-save and re-package
        ipx::create_xgui_files $core
        ipx::update_checksums  $core
        ipx::save_core         $core
        ipx::unload_core       $core

        puts "IP re-packaged with clock-interface associations."
    }

    # Switch back to main project if we drifted
    if {[current_project] ne $MAIN_PROJ} {
        catch {current_project $MAIN_PROJ}
    }

    # Force-refresh catalog so BD sees the updated IP
    update_ip_catalog -rebuild
    puts "Catalog rebuilt."
} else {
    error "IP component.xml not found at $IP_XML. Package the IP first."
}

# ============================================================================
# STAGE 2: Build BD
# ============================================================================
puts ""
puts ">>> STAGE 2: Building BD <<<"
puts ""

# Ensure repo path is registered
set repo_paths [get_property ip_repo_paths [current_project]]
if {[lsearch -exact $repo_paths $IP_REPO] == -1} {
    set_property ip_repo_paths [concat $repo_paths $IP_REPO] [current_project]
    update_ip_catalog -rebuild
}

# Resolve IP VLNV
set ipdef_found [get_ipdefs -quiet $IP_VLNV]
if {[llength $ipdef_found] == 0} {
    set ipdef_found [get_ipdefs -all $IP_VLNV_PAT]
}
if {[llength $ipdef_found] == 0} {
    error "IP not in catalog. Re-package ai_net_congestion_killer_ip."
}
set IP_VLNV_R [lindex $ipdef_found 0]
puts "IP resolved: $IP_VLNV_R"

# Clean stale BDs
foreach old_bd [list $BD_NAME ai_net_congest_killer_bd] {
    if {[get_files -quiet "${old_bd}.bd"] ne ""} {
        puts "Removing stale BD: $old_bd"
        catch {close_bd_design [get_bd_designs $old_bd]}
        remove_files [get_files -quiet "${old_bd}.bd"]
    }
}

# Also remove any auto-generated wrapper from previous run
foreach old_wrapper [get_files -quiet "${BD_NAME}_wrapper.v"] {
    catch {remove_files $old_wrapper}
}

# Create BD
create_bd_design $BD_NAME
current_bd_design $BD_NAME
update_compile_order -fileset sources_1

# PS @ single 100 MHz domain
set ps [create_bd_cell -type ip -vlnv xilinx.com:ip:zynq_ultra_ps_e:3.5 zynq_ps]
apply_bd_automation -rule xilinx.com:bd_rule:zynq_ultra_ps_e \
    -config {apply_board_preset "0"} $ps
set_property -dict [list \
    CONFIG.PSU__USE__M_AXI_GP0                  {1}   \
    CONFIG.PSU__USE__M_AXI_GP2                  {0}   \
    CONFIG.PSU__USE__S_AXI_GP2                  {1}   \
    CONFIG.PSU__SAXIGP2__DATA_WIDTH             {128} \
    CONFIG.PSU__MAXIGP0__DATA_WIDTH             {32}  \
    CONFIG.PSU__FPGA_PL0_ENABLE                 {1}   \
    CONFIG.PSU__CRL_APB__PL0_REF_CTRL__FREQMHZ  {100} \
    CONFIG.PSU__FPGA_PL1_ENABLE                 {0}   \
] $ps

# Reset, interconnects, DMA, IP
create_bd_cell -type ip -vlnv xilinx.com:ip:proc_sys_reset:5.0 rst_100mhz

create_bd_cell -type ip -vlnv xilinx.com:ip:axi_interconnect:2.1 ps_axi_periph
set_property -dict [list CONFIG.NUM_SI {1} CONFIG.NUM_MI {2}] [get_bd_cells ps_axi_periph]

create_bd_cell -type ip -vlnv xilinx.com:ip:axi_interconnect:2.1 axi_mem_intercon
set_property -dict [list CONFIG.NUM_SI {2} CONFIG.NUM_MI {1}] [get_bd_cells axi_mem_intercon]

create_bd_cell -type ip -vlnv xilinx.com:ip:axi_dma:7.1 axi_dma
set_property -dict [list \
    CONFIG.c_include_sg                {0}   \
    CONFIG.c_include_mm2s              {1}   \
    CONFIG.c_include_s2mm              {1}   \
    CONFIG.c_sg_length_width           {23}  \
    CONFIG.c_m_axi_mm2s_data_width     {512} \
    CONFIG.c_m_axi_s2mm_data_width     {512} \
    CONFIG.c_m_axis_mm2s_tdata_width   {512} \
    CONFIG.c_s_axis_s2mm_tdata_width   {512} \
    CONFIG.c_mm2s_burst_size           {16}  \
    CONFIG.c_s2mm_burst_size           {16}  \
    CONFIG.c_addr_width                {49}  \
] [get_bd_cells axi_dma]

create_bd_cell -type ip -vlnv $IP_VLNV_R $IP_INST_NAME

# Clocks - everything on pl_clk0
foreach pin {
    rst_100mhz/slowest_sync_clk
    ps_axi_periph/ACLK
    ps_axi_periph/S00_ACLK
    ps_axi_periph/M00_ACLK
    ps_axi_periph/M01_ACLK
    axi_mem_intercon/ACLK
    axi_mem_intercon/S00_ACLK
    axi_mem_intercon/S01_ACLK
    axi_mem_intercon/M00_ACLK
    axi_dma/s_axi_lite_aclk
    axi_dma/m_axi_mm2s_aclk
    axi_dma/m_axi_s2mm_aclk
    zynq_ps/maxihpm0_fpd_aclk
    zynq_ps/saxihp0_fpd_aclk
    ai_congestion_killer/aclk_data
    ai_congestion_killer/aclk_axi
} {
    connect_bd_net [get_bd_pins zynq_ps/pl_clk0] [get_bd_pins $pin]
}

# Resets
connect_bd_net [get_bd_pins zynq_ps/pl_resetn0] [get_bd_pins rst_100mhz/ext_reset_in]
foreach pin {
    ps_axi_periph/ARESETN
    ps_axi_periph/S00_ARESETN
    ps_axi_periph/M00_ARESETN
    ps_axi_periph/M01_ARESETN
    axi_mem_intercon/ARESETN
    axi_mem_intercon/S00_ARESETN
    axi_mem_intercon/S01_ARESETN
    axi_mem_intercon/M00_ARESETN
    axi_dma/axi_resetn
    ai_congestion_killer/aresetn_data
    ai_congestion_killer/aresetn_axi
} {
    connect_bd_net [get_bd_pins rst_100mhz/peripheral_aresetn] [get_bd_pins $pin]
}

# AXI interfaces
connect_bd_intf_net [get_bd_intf_pins zynq_ps/M_AXI_HPM0_FPD]    [get_bd_intf_pins ps_axi_periph/S00_AXI]
connect_bd_intf_net [get_bd_intf_pins ps_axi_periph/M00_AXI]     [get_bd_intf_pins axi_dma/S_AXI_LITE]
connect_bd_intf_net [get_bd_intf_pins ps_axi_periph/M01_AXI]     [get_bd_intf_pins ai_congestion_killer/s_axil]
connect_bd_intf_net [get_bd_intf_pins axi_dma/M_AXI_MM2S]        [get_bd_intf_pins axi_mem_intercon/S00_AXI]
connect_bd_intf_net [get_bd_intf_pins axi_dma/M_AXI_S2MM]        [get_bd_intf_pins axi_mem_intercon/S01_AXI]
connect_bd_intf_net [get_bd_intf_pins axi_mem_intercon/M00_AXI]  [get_bd_intf_pins zynq_ps/S_AXI_HP0_FPD]
connect_bd_intf_net [get_bd_intf_pins axi_dma/M_AXIS_MM2S]       [get_bd_intf_pins ai_congestion_killer/s_axis]
connect_bd_intf_net [get_bd_intf_pins ai_congestion_killer/m_axis] [get_bd_intf_pins axi_dma/S_AXIS_S2MM]

# Action axis external
make_bd_intf_pins_external [get_bd_intf_pins ai_congestion_killer/m_action_axis]
catch {set_property name action_out [get_bd_intf_ports m_action_axis_0]}

# ============================================================================
# FREQ_HZ override (belt-and-suspenders - in case re-packaging didn't fully take)
# ============================================================================
puts ""
puts ">>> FREQ_HZ override <<<"
set actual_freq [get_property CONFIG.FREQ_HZ [get_bd_pins zynq_ps/pl_clk0]]
puts "Actual PS pl_clk0 frequency: $actual_freq Hz"

foreach intf {s_axis m_axis m_action_axis s_axil} {
    set ipin [get_bd_intf_pins -quiet ai_congestion_killer/$intf]
    if {[llength $ipin] > 0} {
        if {[catch {set_property CONFIG.FREQ_HZ $actual_freq $ipin} err]} {
            puts "WARN: FREQ_HZ override on $intf failed: $err"
        } else {
            puts "  $intf -> FREQ_HZ=$actual_freq"
        }
    }
}

# Also set CLK_DOMAIN association
catch {
    set actual_clk_domain [get_property CONFIG.CLK_DOMAIN [get_bd_pins zynq_ps/pl_clk0]]
    foreach intf {s_axis m_axis m_action_axis s_axil} {
        set ipin [get_bd_intf_pins -quiet ai_congestion_killer/$intf]
        if {[llength $ipin] > 0} {
            catch {set_property CONFIG.CLK_DOMAIN $actual_clk_domain $ipin}
        }
    }
}

# Address + layout + validate + save
assign_bd_address
regenerate_bd_layout

set vres [catch {validate_bd_design} verr]
if {$vres == 0} {
    puts "validate_bd_design: OK"
} else {
    puts "validate_bd_design errors/warnings present:"
    puts $verr
}
save_bd_design

# Make wrapper - only if validate passed
if {$vres == 0} {
    set bd_file [get_files ${BD_NAME}.bd]
    puts "Creating HDL wrapper for BD..."
    if {[catch {make_wrapper -files $bd_file -top} werr]} {
        puts "WARN: make_wrapper failed: $werr"
    } else {
        set wrapper [file join [file dirname $bd_file] hdl ${BD_NAME}_wrapper.v]
        if {[file exists $wrapper]} {
            add_files -norecurse $wrapper
            set_property top ${BD_NAME}_wrapper [current_fileset]
            update_compile_order -fileset sources_1
            puts "Wrapper added and set as top: ${BD_NAME}_wrapper"
        }
    }
} else {
    puts "Skipping make_wrapper - fix validate errors first."
}

# Export reproducible BD Tcl
set export_path [file join $REPO_ROOT "scripts" "bd_${BD_NAME}.tcl"]
if {[catch {write_bd_tcl -force $export_path} werr]} {
    puts "WARN: write_bd_tcl failed: $werr"
} else {
    puts "Exported BD Tcl: $export_path"
}

puts ""
puts "============================================================"
if {$vres == 0} {
    puts "BD complete and validated. Now run synth+impl+bitstream:"
    puts ""
    puts "  reset_run synth_1"
    puts "  launch_runs impl_1 -to_step write_bitstream -jobs 4"
    puts "  wait_on_run impl_1"
} else {
    puts "BD created but validate failed. Inspect errors above and fix manually."
}
puts "============================================================"
