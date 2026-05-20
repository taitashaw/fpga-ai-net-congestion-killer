# Author: John Bagshaw
# SPDX-License-Identifier: Apache-2.0
#
# Signal-logging Tcl for xsim runs. Sourced via xsim --tclbatch when a
# .wdb output is desired (used for the screenshot flow).

# Log every signal under the DUT recursively, so the GUI can navigate
# anywhere without re-running. This is expensive for long runs; for the
# regression flow consider commenting out the recursive line.
log_wave -recursive /tb_top/dut/*

# Also log the TB-side packet stream so input / output are both
# observable in a single wave window.
log_wave /tb_top/s_axis_*
log_wave /tb_top/m_axis_*
log_wave /tb_top/m_action_axis_*
log_wave /tb_top/sim_timestamp_in

run all
quit
