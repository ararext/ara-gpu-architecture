# Segment 3 — SIMD Processing Element Array (Checkpoint Notes)

## What was built

`rtl/pe_array.v` — one shared front end driving N execution lanes in lockstep.

```
  ONE program counter ─┐
  ONE instruction ROM  ├─ shared front end (Segment 1 modules, reused unchanged)
  ONE dispatch unit   ─┘
          │  decoded instruction, broadcast to every lane
          ▼
  lane 0   lane 1   lane 2   lane 3      each: its own register file + ALU
          │  per-lane address and data
          ▼
  shared memory: 4 banks, one access per bank per cycle, arbiter in front
```

- `rtl/pe_lane.v`: a lane is a register file, an ALU and two muxes. It has no PC, no ROM and no decoder. Its only unique input is a constant `LANE_ID`.
- `rtl/dispatch_unit.v`: decodes each instruction once and broadcasts the result. It reuses `control_unit.v` and adds three opcodes. It also sequences multi-cycle instructions and remembers which lanes have been served during a bank conflict.
- `rtl/shared_memory.v`: 256 bytes split into 4 interleaved banks (bank = address mod 4), with a fixed-priority arbiter and a synchronous read, like FPGA block RAM.
- New instructions: `LID Rd` (lane ID), `LD Rd, [Rs+imm]`, `ST Rs, [Rb+imm]`.
- Built-in counters: `cycle_cnt`, `instr_cnt`, `load_cnt`, `conflict_cnt`.

Supporting changes: `tools/asm.py` assembles the three new instructions; `tools/simd_ref.py` is a Python golden model that produces the expected final memory image; `run_tests.sh` now runs Segments 1, 2 and 3.

## Cycle cost of each instruction

| Instruction | Cycles |
|---|---|
| ALU ops, MOVI, LID, NOP | 1 |
| ST | 1, plus 1 for each extra cycle of bank conflict |
| LD | 2 (request, then data returns), plus 1 for each extra cycle of bank conflict |
| HALT | 1 |

Invariant checked by the testbench on every run: **cycles = instructions + loads + conflict cycles**.

## Measured results (Icarus Verilog, from `bash run_tests.sh`)

| Program | Lanes | Result | Cycles | Instructions | Loads | Conflict cycles |
|---|---|---|---|---|---|---|
| vector_add | 4 | C = 11 22 33 44 | 8 | 6 | 2 | 0 |
| scale_add | 4 | C = 31 62 93 124 | 10 | 8 | 2 | 0 |
| bank_conflict | 4 | 33 66 99 132 | 15 | 8 | 1 | 6 |
| scalar_vector_add | 1 | C = 11 22 33 44 | 25 | 17 | 8 | 0 |

Shared memory on its own (`tb/shared_memory_tb.v`): four lanes with stride-1 addresses are served in 1 cycle, a 2-way bank conflict takes 2 cycles, a 4-way conflict takes 4.

Cycle trace of `vector_add` (req, gnt and we are one bit per lane, lane 0 on the right):

```
  cyc  pc  instr      req   gnt   we   | ALU output of lane 0..3
    1   0  b00 LID   0000  0000  1111  |    0    1    2    3
    2   1  c40 LD    1111  1111  0000  |    0    1    2    3
    3   1  c40 LD    0000  0000  1111  |    0    1    2    3
    4   2  c84 LD    1111  1111  0000  |    4    5    6    7
    5   2  c84 LD    0000  0000  1111  |    4    5    6    7
    6   3  1d2 ADD   0000  0000  1111  |   11   22   33   44
    7   4  dc8 ST    1111  1111  0000  |    8    9   10   11
    8   5  f00 HALT  0000  0000  0000  |    0    0    0    0
```

Cycle 6 is the proof of parallel execution: one ADD instruction, four different sums, all four lanes writing in the same cycle.

## How to read these numbers (viva-ready)

1. **Why it is SIMD and not multicore.** There is one PC and one decoder. Every lane receives the same instruction in the same cycle. The lanes differ only in data, and the data differs only because each lane knows its own ID.
2. **Speedup.** The same 4-element vector add takes 25 cycles on one lane and 8 cycles on four lanes, about 3.1x. It is not 4x because LID and HALT are fixed overhead that does not shrink with more lanes.
3. **Why the memory is banked.** FPGA block RAM has at most two ports. Four single-port banks give four accesses per cycle when the lanes hit different banks, which is exactly what a vector