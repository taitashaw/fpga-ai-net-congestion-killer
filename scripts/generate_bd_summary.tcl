# Author: John Bagshaw
# SPDX-License-Identifier: Apache-2.0
#
# generate_bd_summary.tcl
# Parse the post-route reports + the hierarchical utilization report
# and produce reports/bd_summary.txt.

source [file join [file dirname [info script]] setup_env.tcl]

proc slurp {p} {
  if {![file exists $p]} { return "" }
  set fd [open $p r]; set s [read $fd]; close $fd; return $s
}

set ts   [slurp [file join $::REPORT_DIR bd_post_route_timing.rpt]]
set util [slurp [file join $::REPORT_DIR bd_post_route_utilization.rpt]]
set hier [slurp [file join $::REPORT_DIR bd_post_route_utilization_hier.rpt]]
set pwr  [slurp [file join $::REPORT_DIR bd_power.rpt]]
set meth [slurp [file join $::REPORT_DIR bd_methodology.rpt]]
set drc  [slurp [file join $::REPORT_DIR bd_drc.rpt]]

proc clk_wns {ts name} {
  if {[regexp -line "^\\s*${name}\\s+(-?\\d+\\.\\d+)\\s+(-?\\d+\\.\\d+)" $ts -> w t]} {
    return [list $w $t]
  }
  return [list "n/a" "n/a"]
}
proc fmax_mhz {target_ns wns} {
  if {$wns eq "n/a"} { return "n/a" }
  set p [expr {$target_ns - double($wns)}]
  if {$p <= 0} { return "n/a" }
  return [format "%.1f" [expr {1000.0 / $p}]]
}

# Vivado names the BD clocks after their pl_clkX origin. Search for
# common synth-emitted names.
lassign [clk_wns $ts pl_clk1] wns_data tns_data
if {$wns_data eq "n/a"} { lassign [clk_wns $ts clk_pl_1] wns_data tns_data }
lassign [clk_wns $ts pl_clk0] wns_axi  tns_axi
if {$wns_axi  eq "n/a"} { lassign [clk_wns $ts clk_pl_0] wns_axi  tns_axi }

set fmax_data [fmax_mhz 2.500  $wns_data]
set fmax_axi  [fmax_mhz 10.000 $wns_axi]

proc util_row {util label} {
  if {[regexp -line "^\\| ${label}\\s*\\|\\s*(\\d+(?:,\\d+)*)\\s*\\|.*?\\|\\s*(\\d+\\.\\d+)\\s*\\|" $util -> used pct]} {
    return [list [string map {"," ""} $used] $pct]
  }
  return [list "n/a" "n/a"]
}

lassign [util_row $util "CLB LUTs"]              total_lut    total_lut_pct
lassign [util_row $util "CLB Registers"]         total_ff     total_ff_pct
lassign [util_row $util "Block RAM Tile"]        total_bram   total_bram_pct
lassign [util_row $util "URAM"]                  total_uram   total_uram_pct
lassign [util_row $util "DSPs"]                  total_dsp    total_dsp_pct

# Heuristic hier-row scrape: each line in -hierarchical mode reads
# something like "  level | inst_name | (Module) | Total LUTs | ... | BRAM | URAM | DSP |"
proc hier_lut {hier inst_pattern} {
  foreach line [split $hier "\n"] {
    if {[regexp "\\|\\s*\\d+\\s*\\|\\s*${inst_pattern}\\s*\\|" $line]} {
      # Try to pull the numeric columns after the module name. Vivado
      # hier-util has many columns; we just grab the first decimal-int
      # group following the module.
      if {[regexp "\\|\\s*${inst_pattern}\\s*\\|\\s*\\([^)]+\\)\\s*\\|\\s*(\\d+(?:,\\d+)*)" $line -> n]} {
        return [string map {"," ""} $n]
      }
    }
  }
  return "n/a"
}

set lut_killer [hier_lut $hier "ai_killer"]
set lut_dma    [hier_lut $hier "axi_dma"]
set lut_sc_d   [hier_lut $hier "sc_data"]
set lut_sc_c   [hier_lut $hier "sc_ctrl"]
set lut_in_f   [hier_lut $hier "in_fifo"]
set lut_act_f  [hier_lut $hier "act_fifo"]
set lut_dwup   [hier_lut $hier "dwidth_up"]
set lut_dwdn   [hier_lut $hier "dwidth_down"]
set lut_ps     [hier_lut $hier "zynq_ps"]

set total_power [string trim [lindex [regexp -inline -line "Total On-Chip Power.*?\\|\\s*(\\d+\\.\\d+)" $pwr] 1]]
if {$total_power eq ""} { set total_power "n/a" }

# Methodology + DRC counts.
proc count_pat {s pat} {
  if {$s eq ""} { return "n/a" }
  set n 0
  foreach l [split $s "\n"] { if {[regexp -nocase $pat $l]} { incr n } }
  return $n
}
set meth_crit [count_pat $meth {CRITICAL WARNING}]
set meth_warn [count_pat $meth {^\s*WARNING:}]
set drc_crit  [count_pat $drc  {CRITICAL WARNING|Severity:\s*Critical}]
set drc_warn  [count_pat $drc  {Severity:\s*Warning}]

set summary [file join $::REPORT_DIR bd_summary.txt]
set fp [open $summary w]
puts $fp "=================================================================="
puts $fp "Block Design Integration Summary"
puts $fp "=================================================================="
puts $fp "System target : $::PART"
puts $fp "Tool          : Vivado [version -short]"
puts $fp ""
puts $fp "Whole-system utilization (post-route):"
puts $fp [format "  %-15s : %s   (%s %%)" "CLB LUTs"      $total_lut    $total_lut_pct]
puts $fp [format "  %-15s : %s   (%s %%)" "CLB Registers" $total_ff     $total_ff_pct]
puts $fp [format "  %-15s : %s   (%s %%)" "BRAM (36Kb)"   $total_bram   $total_bram_pct]
puts $fp [format "  %-15s : %s   (%s %%)" "URAM (288Kb)"  $total_uram   $total_uram_pct]
puts $fp [format "  %-15s : %s   (%s %%)" "DSP48E2"       $total_dsp    $total_dsp_pct]
puts $fp ""
puts $fp "Breakdown (LUT count, from hierarchical util):"
puts $fp [format "  %-32s : %s" "top_ai_net_congestion_killer" $lut_killer]
puts $fp [format "  %-32s : %s" "AXI DMA"                       $lut_dma]
puts $fp [format "  %-32s : %s" "SmartConnect (data)"           $lut_sc_d]
puts $fp [format "  %-32s : %s" "SmartConnect (ctrl)"           $lut_sc_c]
puts $fp [format "  %-32s : %s" "AXIS FIFO (input)"             $lut_in_f]
puts $fp [format "  %-32s : %s" "AXIS FIFO (action)"            $lut_act_f]
puts $fp [format "  %-32s : %s" "AXIS dwidth up"                $lut_dwup]
puts $fp [format "  %-32s : %s" "AXIS dwidth down"              $lut_dwdn]
puts $fp [format "  %-32s : %s" "Zynq PS (PS-PL infra)"         $lut_ps]
puts $fp ""
puts $fp "System Fmax (worst path):"
puts $fp [format "  %-9s : %s MHz   (target 400 MHz)   WNS = %s ns" "aclk_data" $fmax_data $wns_data]
puts $fp [format "  %-9s : %s MHz   (target 100 MHz)   WNS = %s ns" "aclk_axi"  $fmax_axi  $wns_axi]
puts $fp ""
puts $fp "Power (post-route, typical): $total_power W"
puts $fp ""
puts $fp "Methodology   : $meth_warn warnings, $meth_crit critical"
puts $fp "DRC           : $drc_warn warnings, $drc_crit critical"
puts $fp "=================================================================="
close $fp

puts ""
puts "==== reports/bd_summary.txt ===="
puts [slurp $summary]
