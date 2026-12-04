# Synthesis + implementation + bitstream in one go.
#   GUI Tcl Console:  cd <this folder>; source build_bitstream.tcl
#   Batch:            vivado -mode batch -source build_bitstream.tcl
# Output: top.bit and reports/ in this folder.

set here [file normalize [file dirname [info script]]]
set xpr [file join $here project fpga_face.xpr]
if {[catch {current_project}]} {
  if {[file exists $xpr]} { open_project $xpr } else { source [file join $here create_project.tcl] }
}

reset_run synth_1
launch_runs impl_1 -to_step write_bitstream -jobs 4
wait_on_run impl_1
if {[get_property PROGRESS [get_runs impl_1]] ne "100%"} {
  error "Implementation failed: see the Messages tab or project/fpga_face.runs/impl_1/runme.log"
}

open_run impl_1
file mkdir [file join $here reports]
report_utilization    -file [file join $here reports utilization.txt]
report_timing_summary -file [file join $here reports timing.txt] -max_paths 20
set wns [get_property SLACK [get_timing_paths -max_paths 1 -nworst 1 -setup]]
file copy -force [file join $here project fpga_face.runs impl_1 top.bit] [file join $here top.bit]
puts "Worst setup slack: $wns ns (must be >= 0)"
puts "Bitstream: [file join $here top.bit]"
