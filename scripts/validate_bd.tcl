# Author: John Bagshaw
# SPDX-License-Identifier: Apache-2.0
#
# validate_bd.tcl
# Re-opens an existing BD project and re-runs validation + wrapper
# generation. Idempotent — useful if build_block_design.tcl was edited
# and you only want to re-validate.

source [file join [file dirname [info script]] setup_env.tcl]

set bd_proj_xpr [file join $::BUILD_DIR bd_proj ai_congestion_bd_proj.xpr]
if {![file exists $bd_proj_xpr]} {
  error "BD project not found at $bd_proj_xpr — run create_bd_project.tcl"
}

if {[get_projects -quiet] ne ""} { close_project -quiet }
open_project $bd_proj_xpr

set bd_files [get_files -filter "FILE_TYPE == \"Block Designs\""]
if {[llength $bd_files] == 0} {
  error "no block design found in $bd_proj_xpr"
}
open_bd_design [lindex $bd_files 0]

set rep [file join $::REPORT_DIR bd_validation.rpt]
set fp  [open $rep w]
puts $fp "[clock format [clock seconds]]"
if {[catch {validate_bd_design -force} msg]} {
  puts $fp "validate_bd_design ERRORS:"
  puts $fp $msg
  close $fp
  error "validate_bd_design failed — see $rep"
}
puts $fp "validate_bd_design: OK"
close $fp
puts "\[validate_bd\] OK"
