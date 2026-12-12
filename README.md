# Simplified GPU Architecture — RTL Project

Final-year project: designing a simplified GPU from scratch in Verilog HDL,
built up incrementally from a baseline scalar CPU toward a SIMD/SIMT-style
processing element array, targeting FPGA implementation.

**Scope note:** this project implements SIMD-style execution with per-lane
thread masking, not full per-thread divergent control flow (full SIMT).
That distinction is intentional and documented — see `docs/`.

## Status

- [x] **Segment 1 — Baseline CPU** (single-cycle): ALU, register file, PC,
      instruction memory, control unit — verified in simulation.
- [x] **Segment 2 — Pipelining + hazard handling**: 4-stage pipeline (IF/ID/EX/WB)
      with selectable no-protection / stall / forwarding modes, performance counters,
      and a mini assembler — see `docs/segment2_notes.md`.
- [x] **Segment 3 — SIMD PE array**: one shared fetch/decode driving 4 lanes in
      lockstep, banked shared memory with an arbiter, LID/LD/ST instructions, and a
      Python reference model — see `docs/segment3_notes.md`.
- [x] **Segment 4 — GPU execution model**: per-lane masking (MALL/MEQ/MLT/MINV),
      a command FIFO, a round-robin scheduler over two queues, and a controller FSM
      that runs queued kernels on the PE array — see `docs/segment4_notes.md`.
- [ ] Segment 5 — Graphics & rasterization
- [ ] Segment 6 — Verification / regression suite
- [ ] Segment 7 — FPGA deployment

## Project structure

```
gpu-project/
├── rtl/      Verilog source
│             Segment 1: alu, register_file, program_counter, instruction_memory,
│                        control_unit, cpu_top (single-cycle)
│             Segment 2: cpu_pipelined
│             Segment 3: shared_memory, pe_lane, dispatch_unit, pe_array
│             Segment 4: thread_mask_reg, command_fifo, scheduler,
│                        gpu_controller_fsm, gpu_top
├── tb/       Testbenches, one per module plus system tests
│             (pipeline_tb, pe_array_tb, gpu_top_tb)
├── programs/ Test programs and kernels in readable assembly (.asm),
│             and initial memory images (.hex)
├── tools/    asm.py — assembler (.asm -> .hex)
│             simd_ref.py — golden reference model for the PE array
│             pack_kernels.py — packs several kernels into one ROM image
├── sim/      Assembled .hex programs, expected images, waveforms (generated)
├── docs/     Program listings, checkpoint notes, design decisions
└── run_tests.sh   One-command regression: assemble + run every testbench
```

## Instruction format (12 bits)

```
[ opcode(4) ][ rd(2) ][ rs1(2) ][ rs2 / immediate(4) ]
```

Opcodes: `1`=ADD `2`=SUB `3`=MUL `4`=AND `5`=OR `6`=XOR `7`=SHL `8`=SHR
`9`=CMP `A`=MOVI `F`=HALT. Full bit-by-bit breakdown of the sample program
is in `docs/program_listing.md`.

PE array only (Segment 3): `B`=LID (rd = lane ID), `C`=LD (`LD Rd, [Rs+imm]`),
`D`=ST (`ST Rs, [Rb+imm]`, data register in the rd field).

PE array only (Segment 4): `E` = lane mask, with the function in the rd field:
`MALL` (all lanes active), `MEQ Rs1, Rs2` (active where equal),
`MLT Rs1, Rs2` (active where less, unsigned), `MINV` (flip the mask).

The Segment 1/2 CPUs treat opcodes B to E as NOP.

## GPU commands (Segment 4)

`gpu_top` has two command queues. A command is one byte whose low 6 bits are the
start address of a kernel in the instruction ROM. Kernels are small programs
ending in `HALT`; `tools/pack_kernels.py` places kernel k at address 8k.

## Quick start (runs everything)

```bash
bash run_tests.sh
```

The last line should read `ALL SUITES PASSED`.

## Building and running the testbenches individually

Requires [Icarus Verilog](http://iverilog.icarus.com/) (`iverilog`/`vvp`) and Python 3 —
install via `sudo apt install iverilog` / `brew install icarus-verilog`.

```bash
# ALU unit test
iverilog -g2012 -o sim/alu_tb.vvp rtl/alu.v tb/alu_tb.v
vvp sim/alu_tb.vvp

# Register file unit test
iverilog -g2012 -o sim/register_file_tb.vvp rtl/register_file.v tb/register_file_tb.v
vvp sim/register_file_tb.vvp

# Full CPU integration test
iverilog -g2012 -o sim/cpu_tb.vvp \
    rtl/alu.v rtl/register_file.v rtl/program_counter.v \
    rtl/instruction_memory.v rtl/control_unit.v rtl/cpu_top.v \
    tb/cpu_tb.v
vvp sim/cpu_tb.vvp

# Segment 3: vector add on 4 lanes, with a cycle-by-cycle trace
python3 tools/asm.py programs/vector_add.asm sim/vector_add.hex
python3 tools/simd_ref.py sim/vector_add.hex programs/vec_data.hex 4 sim/vector_add.exp
iverilog -g2012 -o sim/pe_array.vvp \
    rtl/alu.v rtl/register_file.v rtl/program_counter.v \
    rtl/instruction_memory.v rtl/control_unit.v rtl/shared_memory.v \
    rtl/thread_mask_reg.v rtl/pe_lane.v rtl/dispatch_unit.v rtl/pe_array.v \
    tb/pe_array_tb.v
vvp -n sim/pe_array.vvp

# Segment 4: command FIFO on its own
iverilog -g2012 -o sim/fifo.vvp rtl/command_fifo.v tb/command_fifo_tb.v
vvp -n sim/fifo.vvp

# Segment 4: the whole GPU (run `bash run_tests.sh` once first, so that
# sim/kernels.hex and sim/kernels.exp exist)
iverilog -g2012 -o sim/gpu_top.vvp \
    rtl/alu.v rtl/register_file.v rtl/program_counter.v \
    rtl/instruction_memory.v rtl/control_unit.v rtl/shared_memory.v \
    rtl/thread_mask_reg.v rtl/pe_lane.v rtl/dispatch_unit.v rtl/pe_array.v \
    rtl/command_fifo.v rtl/scheduler.v rtl/gpu_controller_fsm.v rtl/gpu_top.v \
    tb/gpu_top_tb.v
vvp -n sim/gpu_top.vvp
```

All suites currently pass. View waveforms with `gtkwave sim/cpu_tb.vcd` after
running (the `.vcd` files are generated locally and gitignored).

## Toolchain

Verilog HDL · Icarus Verilog / ModelSim (simulation) · Xilinx Vivado / Quartus
(synthesis, later segments) · GTKWave (waveform viewing)