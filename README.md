# Single-cycle and five-stage RISC-V CPUs in VHDL

Two educational 32-bit RISC-V cores run the same Fibonacci loop. The single-cycle core completes each supported instruction in one clock cycle. The pipeline divides execution into fetch, decode, execute, memory, and writeback.

I wrote the single-cycle core and the original testbenches for both designs as part of my VLSI Architectures and Systems for DSP coursework.

## What the simulations verify

Both cores run the [same program](sim/fibonacci.s) through its first result store. Each testbench checks that the actual write stores **55 (F(10))** at byte address **16**.

| Design | Mechanism | Cycles to the result store |
| --- | --- | ---: |
| [Single-cycle](rtl/single-cycle/riscv_single_cycle_rv32.vhd) | Fetch, decode, execute, and write the result in one cycle per instruction | 66 |
| [Five-stage pipeline](rtl/pipeline/riscv_pipe_cpu.vhd) | Overlap instructions, forward data, and flush younger instructions after a taken branch | 91 |

Cycle 1 is the first rising edge with reset deasserted. The pipeline count includes 66 instructions through the store, 3 cycles of pipeline fill through the memory stage, and 22 cycles for the 11 taken branches. The pipeline test also checks that the trailing `ADDI` writes 5 to `x31`.

Both designs execute `LW`, `SW`, `ADD`, `SUB`, `OR` and `BEQ` in this test. The pipeline includes an immediate load-use stall. The Fibonacci program leaves at least one instruction between a load and its first dependent use. These are behavioral simulation results. Comparing hardware speed would require synthesis, implementation, and timing analysis. [RISC-V RV32I reference](https://docs.riscv.org/reference/isa/unpriv/rv32.html)

## Reproduce the comparison

Use **Vivado 2024.1** with XSim and support for the Versal part `xcvc1502-nsvg1369-1LHP-i-L` used in the original projects. With Vivado on your `PATH`, run from the repository root.

```sh
vivado -mode batch -nojournal -nolog -source tcl/project.tcl -tclargs compare simulate
```

The script recreates both projects under `build/`, runs the testbenches, and prints the two cycle counts. A missing pass marker or assertion failure causes the command to fail. The simulator logs are in each project's `.sim/sim_1/behav/xsim/` directory.

To open one design in the Vivado GUI, run the same command with `-tclargs single-cycle create` or `-tclargs pipeline create`, then open the generated `.xpr` under `build/`.

## Repository layout

- [rtl/](rtl) contains the two VHDL cores.
- [sim/](sim) contains the self-checking testbenches and shared program listing. The program and its initial data are embedded in each core.
- [tcl/project.tcl](tcl/project.tcl) recreates the Vivado projects and runs the simulation checks.

The portfolio versions expose the address and data of each architectural store so the testbenches can check the same event on both cores. The pipeline also exposes `x31` for its immediate-instruction check.

The pipeline forwards the writeback value to decode when both stages access the same register in one cycle. A separate directed simulation used a short ROM that wrote 7 to `x1`, ran two independent instructions, then stored `x1`. The correction made the store write 7. The Fibonacci program and its cycle counts stayed the same.

An academic project developed by **Gianluca Siena** under the supervision of **Marcello Barbirotta**.
