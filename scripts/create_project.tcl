# Recreate the Vivado project from the sources in this repository.
#
#   cd FPGAFinal
#   vivado -mode batch -source scripts/create_project.tcl
#   (or, in the Vivado Tcl console:  source scripts/create_project.tcl)
#
# The project is generated into ./vivado/ (git-ignored). Never commit it:
# edit the files under rtl/, sim/ and constraints/, and rerun this script
# after adding or renaming files.

set root [file normalize [file join [file dirname [info script]] ..]]
set proj_name fpga_face
set proj_dir  [file join $root vivado]

create_project $proj_name $proj_dir -part xc7a35tcpg236-1 -force
set_property target_language VHDL [current_project]
set_property simulator_language VHDL [current_project]

# --- design sources (VHDL-2008) --------------------------------------------
set rtl [concat \
  [glob -nocomplain [file join $root rtl *.vhd]] \
  [glob -nocomplain [file join $root rtl * *.vhd]] \
  [glob -nocomplain [file join $root rtl * gen *.vhd]]]
add_files -norecurse -fileset sources_1 $rtl
set_property file_type {VHDL 2008} [get_files -of_objects [get_filesets sources_1] *.vhd]
set_property top top [get_filesets sources_1]

# --- constraints ------------------------------------------------------------
add_files -norecurse -fileset constrs_1 [file join $root constraints cmod_a7.xdc]

# --- simulation sources (Vivado's own unisim is used, not sim/stubs) --------
set tbs [glob -nocomplain [file join $root sim tb *.vhd]]
add_files -norecurse -fileset sim_1 $tbs
set_property file_type {VHDL 2008} [get_files -of_objects [get_filesets sim_1] *.vhd]
# tb_post is quick (~0.1 ms simulated). tb_nn runs a whole inference
# (~200 ms simulated) and is much faster in GHDL (sim/run_ghdl.sh).
set_property top tb_post [get_filesets sim_1]
set_property generic "VEC=[file join $root sim vectors face_left06]" [get_filesets sim_1]
set_property -name {xsim.simulate.runtime} -value {all} -objects [get_filesets sim_1]

# --- run settings -----------------------------------------------------------
set_property strategy Performance_ExplorePostRoutePhysOpt [get_runs impl_1]

puts "Project created in $proj_dir. Open $proj_dir/$proj_name.xpr in Vivado."
