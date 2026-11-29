# Batch build: synthesis, implementation, bitstream, plus reports.
#   vivado -mode batch -source scripts/build.tcl
# Output: vivado/fpga_face.runs/impl_1/top.bit and reports/ (utilisation, timing).

set root [file normalize [file join [file dirname [info script]] ..]]
set xpr [file join $root vivado fpga_face.xpr]
if {![file exists $xpr]} {
  source [file join $root scripts create_project.tcl]
} else {
  open_project $xpr
}

reset_run synth_1
launch_runs impl_1 -to_step write_bitstream -jobs 4
wait_on_run impl_1

open_run impl_1
file mkdir [file join $root reports]
report_utilization    -file [file join $root reports utilization.txt]
report_timing_summary -file [file join $root reports timing.txt] -max_paths 20
set wns [get_property SLACK [get_timing_paths -max_paths 1 -nworst 1 -setup]]
puts "Worst setup slack: $wns ns"
puts "Bitstream: [file join $root vivado fpga_face.runs impl_1 top.bit]"
