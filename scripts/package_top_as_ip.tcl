# Author: John Bagshaw
# SPDX-License-Identifier: Apache-2.0
#
# package_top_as_ip.tcl
# Package top_ai_net_congestion_killer as a v1.0 AXI IP into ip_repo/.

source [file join [file dirname [info script]] setup_env.tcl]

set ip_root [file join $::ROOT ip_repo ai_net_congestion_killer_1.0]
file delete -force $ip_root
file mkdir $ip_root

# --- Stage RTL sources + the literal-width packaging wrapper into the
# IP root so the IP carries its own copy.
set src_dir [file join $ip_root src]
file mkdir $src_dir
foreach f $::RTL_SOURCES {
  file copy -force $f $src_dir
}
# Wrapper that exposes literal port widths to the IP packager.
file copy -force [file join $::ROOT ip_wrap ai_net_congestion_killer_ip.sv] $src_dir

# --- Temporary packaging project (in-memory; doesn't write .xpr).
if {[get_projects -quiet] ne ""} { close_project -quiet }
create_project pkg_ip_proj_tmp -in_memory -part $::PART

foreach f [glob -directory $src_dir *.sv] {
  read_verilog -sv $f
}

# Wrapper is the IP top.
set_property top ai_net_congestion_killer_ip [current_fileset]

# --- Package.
ipx::package_project \
  -root_dir       $ip_root \
  -vendor         user.org \
  -library        user \
  -name           ai_net_congestion_killer \
  -version        1.0 \
  -taxonomy       /UserIP \
  -import_files \
  -set_current    true \
  -force

# --- Interfaces auto-inferred during packaging are lowercase (matching
# port prefixes): s_axis, m_axis, m_action_axis, s_axil. Clocks and
# resets are NOT auto-inferred as bus interfaces — they only exist as
# plain ports. Explicitly create the clock and reset bus interfaces
# before associating them with the AXI buses.
set core [ipx::current_core]

# Add the four clock + reset bus interfaces.
foreach {port_name bus_def_vlnv abs_def_vlnv} {
  aclk_data    xilinx.com:signal:clock:1.0   xilinx.com:signal:clock_rtl:1.0
  aclk_axi     xilinx.com:signal:clock:1.0   xilinx.com:signal:clock_rtl:1.0
  aresetn_data xilinx.com:signal:reset:1.0   xilinx.com:signal:reset_rtl:1.0
  aresetn_axi  xilinx.com:signal:reset:1.0   xilinx.com:signal:reset_rtl:1.0
} {
  # Only add if not already present.
  if {[ipx::get_bus_interfaces $port_name -of_objects $core -quiet] eq ""} {
    ipx::add_bus_interface $port_name $core
  }
  set bif [ipx::get_bus_interfaces $port_name -of_objects $core]
  set_property bus_type_vlnv         $bus_def_vlnv $bif
  set_property abstraction_type_vlnv $abs_def_vlnv $bif
  set_property interface_mode        slave         $bif

  # Map the logical port (CLK or RST) to the physical port name.
  set logical [expr {[regexp aclk $port_name] ? "CLK" : "RST"}]
  if {[ipx::get_port_maps $logical -of_objects $bif -quiet] eq ""} {
    ipx::add_port_map $logical $bif
  }
  set_property physical_name $port_name [ipx::get_port_maps $logical -of_objects $bif]
}

# For active-low resets, mark POLARITY = ACTIVE_LOW.
foreach rst {aresetn_data aresetn_axi} {
  set bif [ipx::get_bus_interfaces $rst -of_objects $core]
  if {[ipx::get_bus_parameters POLARITY -of_objects $bif -quiet] eq ""} {
    ipx::add_bus_parameter POLARITY $bif
  }
  set_property value ACTIVE_LOW [ipx::get_bus_parameters POLARITY -of_objects $bif]
}

proc associate_clock_busif {clock_pin busif_list reset_pin} {
  set core [ipx::current_core]
  foreach b $busif_list {
    set bif [ipx::get_bus_interfaces $b -of_objects $core -quiet]
    if {$bif eq ""} {
      puts "\[package_top_as_ip\] WARN: bus interface '$b' not present, skipping"
      continue
    }
    ipx::associate_bus_interfaces -busif $b -clock $clock_pin $core
    puts "\[package_top_as_ip\] $b associated with $clock_pin"
  }
  # Set ASSOCIATED_RESET on the clock port for the reset pin.
  set clk_bif [ipx::get_bus_interfaces $clock_pin -of_objects $core -quiet]
  if {$clk_bif ne ""} {
    set rp [ipx::get_bus_parameters ASSOCIATED_RESET -of_objects $clk_bif -quiet]
    if {$rp eq ""} {
      ipx::add_bus_parameter ASSOCIATED_RESET $clk_bif
      set rp [ipx::get_bus_parameters ASSOCIATED_RESET -of_objects $clk_bif]
    }
    set_property value $reset_pin $rp
    puts "\[package_top_as_ip\] $clock_pin ASSOCIATED_RESET = $reset_pin"
  }
}

associate_clock_busif aclk_data {s_axis m_axis m_action_axis} aresetn_data
associate_clock_busif aclk_axi  {s_axil}                        aresetn_axi

# Note: do NOT pin FREQ_HZ on the clock interfaces. Setting a fixed
# value makes the BD complain when the upstream clock source can't
# produce that exact frequency. The IP itself doesn't depend on a
# specific clock; the timing constraints in top_ooc.xdc do, and they
# travel with the integrating design.

# --- IP identity.
set_property core_revision     2                                           $core
set_property version           1.0                                         $core
set_property display_name      "AI-Net Congestion Killer"                  $core
set_property description       "Per-flow telemetry + microburst + ECN / RL / DROP / PFC" $core
set_property vendor_display_name "user.org"                                $core
set_property company_url       "https://example.invalid"                    $core
set_property supported_families {zynquplus Production}                     $core

# --- Save + integrity check.
ipx::create_xgui_files $core
ipx::update_checksums  $core
ipx::save_core         $core
set integrity_ok [ipx::check_integrity $core]
puts "\[package_top_as_ip\] check_integrity: $integrity_ok"

# Close project; the IP is on disk under ip_repo/.
close_project

puts "\[package_top_as_ip\] packaged IP at $ip_root"
