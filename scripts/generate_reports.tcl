# Author: John Bagshaw
# SPDX-License-Identifier: Apache-2.0
#
# generate_reports.tcl
# Parses the post-route .rpt files via Tcl string ops and writes
# reports/summary.txt with bottom-line numbers.

source [file join [file dirname [info script]] setup_env.tcl]

# --- Helper: read file into string ---
proc slurp {path} {
  if {![file exists $path]} { return "" }
  set fd [open $path r]
  set s  [read $fd]
  close $fd
  return $s
}

# --- Helper: regexp pull, return $1 or default ---
proc pull {re text {default "n/a"}} {
  if {[regexp -line $re $text -> m]} { return [string trim $m] }
  return $default
}

# --- Parse timing summary ---
set ts [slurp [file join $::REPORT_DIR timing_post_route.rpt]]

# WNS / TNS by clock — scan the per-clock timing block.
# Vivado timing summary contains lines such as:
#   Clock                          WNS(ns)     TNS(ns)     ...
#   aclk_data                       0.156       0.000      ...
proc clk_wns_tns {ts clk_name} {
  if {[regexp -line "^\\s*${clk_name}\\s+(-?\\d+\\.\\d+)\\s+(-?\\d+\\.\\d+)" $ts -> w t]} {
    return [list $w $t]
  }
  return [list "n/a" "n/a"]
}

lassign [clk_wns_tns $ts aclk_data] wns_data tns_data
lassign [clk_wns_tns $ts aclk_axi ] wns_axi  tns_axi

# Achieved Fmax from period - WNS.
proc fmax_mhz {target_ns wns} {
  if {$wns eq "n/a"} { return "n/a" }
  set achieved_period [expr {$target_ns - double($wns)}]
  if {$achieved_period <= 0} { return "n/a" }
  return [format "%.1f" [expr {1000.0 / $achieved_period}]]
}

set fmax_data [fmax_mhz 2.500  $wns_data]
set fmax_axi  [fmax_mhz 10.000 $wns_axi]

set status_data "FAIL"
set status_axi  "FAIL"
if {$wns_data ne "n/a" && [expr {double($wns_data) >= 0.0}]} { set status_data "PASS" }
if {$wns_axi  ne "n/a" && [expr {double($wns_axi)  >= 0.0}]} { set status_axi  "PASS" }

# --- Parse utilization ---
set util [slurp [file join $::REPORT_DIR utilization_post_route.rpt]]

# Extract a "| Resource | Used | ... | Util% |" row.
proc util_row {util label} {
  # Match e.g.: | CLB LUTs                | 16234 |   ...   | 5.93 |
  if {[regexp -line "^\\| ${label}\\s*\\|\\s*(\\d+(?:,\\d+)*)\\s*\\|.*?\\|\\s*(\\d+\\.\\d+)\\s*\\|" $util -> used pct]} {
    return [list [string map {"," ""} $used] $pct]
  }
  return [list "n/a" "n/a"]
}

lassign [util_row $util "CLB LUTs"]                    lut_used    lut_pct
lassign [util_row $util "CLB Registers"]               ff_used     ff_pct
lassign [util_row $util "Block RAM Tile"]              bram_used   bram_pct
lassign [util_row $util "URAM"]                        uram_used   uram_pct
lassign [util_row $util "DSPs"]                        dsp_used    dsp_pct
if {$bram_used eq "n/a"} {
  lassign [util_row $util "RAMB36/FIFO\\*"] bram_used bram_pct
}
if {$bram_used eq "n/a"} {
  lassign [util_row $util "Block RAM"] bram_used bram_pct
}

# --- Parse power ---
set pwr [slurp [file join $::REPORT_DIR power_post_route.rpt]]
set total_power [pull "^\\| Total On-Chip Power.*?\\|\\s*(\\d+\\.\\d+)" $pwr]

# --- Methodology + DRC criticals ---
proc count_criticals {path} {
  set s [slurp $path]
  if {$s eq ""} { return "n/a" }
  set n 0
  foreach line [split $s "\n"] {
    if {[regexp -nocase {(CRITICAL WARNING|CRITICAL_WARNING|^\s*\[CRITICAL\])} $line]} {
      incr n
    }
  }
  return $n
}
proc count_warnings {path} {
  set s [slurp $path]
  if {$s eq ""} { return "n/a" }
  set n 0
  foreach line [split $s "\n"] {
    if {[regexp -nocase {^\s*WARNING:|^\s*\[WARNING\]} $line]} {
      incr n
    }
  }
  return $n
}

set meth_crit [count_criticals [file join $::REPORT_DIR methodology_post_route.rpt]]
set meth_warn [count_warnings  [file join $::REPORT_DIR methodology_post_route.rpt]]
set drc_crit  [count_criticals [file join $::REPORT_DIR drc_post_route.rpt]]
set drc_warn  [count_warnings  [file join $::REPORT_DIR drc_post_route.rpt]]

# --- Compose summary ---
set summary [file join $::REPORT_DIR summary.txt]
set fp [open $summary w]
puts $fp "================================================================"
puts $fp "FPGA AI-Net Congestion Killer — Implementation Summary"
puts $fp "================================================================"
puts $fp "Device      : $::PART"
puts $fp "Tool        : Vivado [version -short]"
puts $fp "Flow        : OOC synthesis + full implementation"
puts $fp "Parameters  : USE_HLS_EXPORT=$::PARAM_USE_HLS_EXPORT  USE_AMD_DIV_IP=$::PARAM_USE_AMD_DIV_IP"
puts $fp ""
puts $fp [format "%-9s %-10s %-11s %-11s %-11s %s" "Clock" "Target" "Achieved" "WNS" "TNS" "Status"]
puts $fp [format "%-9s %-10s %-11s %-11s %-11s %s" "aclk_data" "400.0 MHz" "$fmax_data MHz" "$wns_data ns" "$tns_data ns" $status_data]
puts $fp [format "%-9s %-10s %-11s %-11s %-11s %s" "aclk_axi"  "100.0 MHz" "$fmax_axi MHz"  "$wns_axi ns"  "$tns_axi ns"  $status_axi]
puts $fp ""
puts $fp "Utilization (post-route):"
puts $fp [format "  %-15s : %s  (%s %%)" "CLB LUTs"      $lut_used  $lut_pct]
puts $fp [format "  %-15s : %s  (%s %%)" "CLB Registers" $ff_used   $ff_pct]
puts $fp [format "  %-15s : %s  (%s %%)" "BRAM (36Kb)"   $bram_used $bram_pct]
puts $fp [format "  %-15s : %s  (%s %%)" "URAM (288Kb)"  $uram_used $uram_pct]
puts $fp [format "  %-15s : %s  (%s %%)" "DSP48E2"       $dsp_used  $dsp_pct]
puts $fp ""
puts $fp "Power (post-route, typical):"
puts $fp "  Total on-chip : $total_power W"
puts $fp ""
puts $fp "Methodology   : $meth_warn warnings, $meth_crit critical"
puts $fp "DRC           : $drc_warn warnings, $drc_crit critical"
puts $fp "================================================================"
close $fp

puts ""
puts "==== reports/summary.txt ===="
puts [slurp $summary]
