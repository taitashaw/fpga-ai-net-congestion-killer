# Author: John Bagshaw
# SPDX-License-Identifier: Apache-2.0
#
# create_bd_project.tcl
# Project-mode .xpr in build/, with our packaged IP registered.

source [file join [file dirname [info script]] setup_env.tcl]

set bd_proj_dir [file join $::BUILD_DIR bd_proj]
file delete -force $bd_proj_dir
file mkdir $bd_proj_dir

if {[get_projects -quiet] ne ""} { close_project -quiet }
create_project ai_congestion_bd_proj $bd_proj_dir -part $::PART -force

set ip_repo [file join $::ROOT ip_repo]
set_property ip_repo_paths $ip_repo [current_project]
update_ip_catalog

# Sanity: confirm our IP is visible.
set found_ips [get_ipdefs -all -filter {NAME =~ "*ai_net_congestion_killer*"}]
if {[llength $found_ips] == 0} {
  error "ai_net_congestion_killer IP not found in $ip_repo — run package_top_as_ip.tcl first"
}
puts "\[create_bd_project\] found IP defs: $found_ips"
