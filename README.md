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
- [ ] Segment 4 — GPU execution model (FSM, FIFO, thread masking)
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
├── tb/       Testbenches: unit tests, cpu_tb, pipeline_tb, shared_memory_tb,
│             pe_lane_tb, pe_array_tb
├── programs/ Test programs in readable assembly (.asm) and memory images (.hex)
├── tools/    asm.py — assembler (.asm -> .hex)
│             simd_ref.py — golden reference model for the PE array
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
`D`=ST (`ST Rs, [Rb+imm]`, data register in the rd field). The Segment 1/2 CPUs
treat these as NOP.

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
    rtl/pe_lane.v rtl/dispatch_unit.v rtl/pe_array.v \
    tb/pe_array_tb.v
vvp -n sim/pe_array.vvp
```

All suites currently pass. View waveforms with `gtkwave sim/cpu_tb.vcd` after
running (the `.vcd` files are generated locally and gitignored).

## Toolchain

Verilog HDL · Icarus Verilog / ModelSim (simulation) · Xilinx Vivado / Quartus
(synthesis, later segments) · GTKWave (waveform viewing)