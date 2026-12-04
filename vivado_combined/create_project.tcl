# Creates the Vivado project for the combined face-detection design.
#
#   Vivado GUI:  Tools > Run Tcl Script... > pick this file
#                (or in the Tcl Console:  cd <this folder>; source create_project.tcl)
#   Batch:       vivado -mode batch -source create_project.tcl
#
# The project is written to ./project/fpga_face.xpr next to this script.

set here [file normalize [file dirname [info script]]]
set proj_dir [file join $here project]

create_project fpga_face $proj_dir -part xc7a35tcpg236-1 -force
set_property target_language VHDL [current_project]

# sources, in compile order (packages first)
set fh [open [file join $here src compile_order.txt] r]
set files {}
foreach name [split [string trim [read $fh]] "\n"] {
  lappend files [file join $here src [string trim $name]]
}
close $fh
add_files -norecurse -fileset sources_1 $files
set_property file_type {VHDL 2008} [get_files -of_objects [get_filesets sources_1] *.vhd]
set_property top top [get_filesets sources_1]
update_compile_order -fileset sources_1

add_files -norecurse -fileset constrs_1 [file join $here constraints cmod_a7.xdc]

set_property strategy Performance_ExplorePostRoutePhysOpt [get_runs impl_1]

puts "Project ready: [file join $proj_dir fpga_face.xpr]"
puts "Click 'Generate Bitstream', or run:  source build_bitstream.tcl"
