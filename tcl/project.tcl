set root [file dirname [file dirname [file normalize [info script]]]]
set tops [dict create single-cycle {riscv_single_cycle_rv32 tb_riscv_single_cycle_rv32} \
    pipeline {riscv_pipe_cpu tb_riscv_pipe_cpu}]

lassign $argv selection action
if {$argc != 2 || $selection ni {single-cycle pipeline compare} || $action ni {create simulate}
    || ($selection eq "compare" && $action ne "simulate")} {
    error "Usage: -tclargs single-cycle|pipeline create|simulate, or -tclargs compare simulate"
}

set variants [list $selection]
if {$selection eq "compare"} {
    set variants [dict keys $tops]
}

set cycles_by_variant [dict create]
foreach variant $variants {
    lassign [dict get $tops $variant] design_top sim_top
    set project "riscv_[string map {- _} $variant]"
    set project_dir [file join $root build $variant]
    file mkdir $project_dir
    create_project -force $project $project_dir -part xcvc1502-nsvg1369-1LHP-i-L

    set rtl_files [glob -directory [file join $root rtl $variant] *.vhd]
    set tb_files [glob -directory [file join $root sim $variant] *.vhd]
    add_files -fileset sources_1 -norecurse $rtl_files
    add_files -fileset sim_1 -norecurse $tb_files
    set_property file_type {VHDL 2008} [get_files [concat $rtl_files $tb_files]]
    set_property top $design_top [get_filesets sources_1]
    set_property top $sim_top [get_filesets sim_1]
    set_property xsim.simulate.runtime all [get_filesets sim_1]
    update_compile_order -fileset sources_1
    update_compile_order -fileset sim_1

    if {$action eq "simulate"} {
        launch_simulation
        close_sim
        set log_path [file join $project_dir ${project}.sim sim_1 behav xsim simulate.log]
        set channel [open $log_path r]
        set transcript [read $channel]
        close $channel
        set pass_line [format {PASS %s cycles=([0-9]+) result=55[ \t]*$} $variant]
        if {[regexp -nocase -line {^[ \t]*(failure|fatal|error):} $transcript]
            || ![regexp -line -- $pass_line $transcript -> cycles]} {
            error "$variant verification failed. See $log_path."
        }
        dict set cycles_by_variant $variant $cycles
        puts "PASS $variant cycles=$cycles result=55"
    }

    puts "Project [file join $project_dir $project.xpr]"
    close_project
}

if {$selection eq "compare"} {
    puts "Fibonacci F(10) = 55 at byte address 16 on both cores."
    puts "Cycles from reset release through the result store"
    dict for {variant cycles} $cycles_by_variant {
        puts "  $variant  $cycles"
    }
}
