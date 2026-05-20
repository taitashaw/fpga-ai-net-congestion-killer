# Author: John Bagshaw
# SPDX-License-Identifier: Apache-2.0
#
# export_bd_diagram.tcl
# Re-open the BD project and dump the block diagram as SVG + PDF for
# the README / posts.

source [file join [file dirname [info script]] setup_env.tcl]

set bd_proj_xpr [file join $::BUILD_DIR bd_proj ai_congestion_bd_proj.xpr]
if {![file exists $bd_proj_xpr]} {
  error "BD project not found — run build_block_design.tcl first"
}

if {[get_projects -quiet] ne ""} { close_project -quiet }
open_project $bd_proj_xpr

set bd_files [get_files -filter "FILE_TYPE == \"Block Designs\""]
if {[llength $bd_files] == 0} { error "no block design in project" }
open_bd_design [lindex $bd_files 0]

regenerate_bd_layout

set img_dir [file join $::ROOT docs img]
file mkdir $img_dir

set pdf [file join $img_dir block_diagram.pdf]
set svg [file join $img_dir block_diagram.svg]

if {[catch {write_bd_layout -force -format pdf -orientation landscape $pdf} msg]} {
  puts "\[export_bd_diagram\] PDF write skipped: $msg"
} else {
  puts "\[export_bd_diagram\] wrote $pdf"
}

if {[catch {write_bd_layout -force -format svg -orientation landscape $svg} msg]} {
  puts "\[export_bd_diagram\] SVG write skipped: $msg"
} else {
  puts "\[export_bd_diagram\] wrote $svg"
}
