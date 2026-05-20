# Author: John Bagshaw
# SPDX-License-Identifier: Apache-2.0
#
# create_project.tcl
# In-memory (no .xpr) project setup. Reads RTL + XDC. Does not run synth.
# Sourced by run_synth.tcl.

source [file join [file dirname [info script]] setup_env.tcl]

# Wipe any prior in-memory project.
if {[get_projects -quiet] ne ""} {
  close_project -quiet
}

create_project -in_memory -part $::PART
set_property target_language Verilog [current_project]

# --- RTL ---
foreach f $::RTL_SOURCES {
  read_verilog -sv $f
}

# --- XDC ---
foreach x $::XDC_SOURCES {
  read_xdc $x
}

# Top-level parameter values are forced via synth_design -generic in
# run_synth.tcl (not via set_property generic, which is for project flows).
puts "\[create_project\] ready: top=$::TOP, RTL files=[llength $::RTL_SOURCES], XDC=[llength $::XDC_SOURCES]"
