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

## Checkpoint log

- **What I built:**
A SIMD processing element array. One program counter, one instruction ROM and
one dispatch unit form a shared front end, and its decoded instruction is
broadcast to four lanes. Each lane is only a register file, an ALU and two
muxes, reusing my Segment 1 modules unchanged. The lanes share a 256-byte
memory split into four banks with an arbiter in front. I added three
instructions: LID gives a lane its own ID, LD loads from shared memory and ST
stores to it. I also added a Python reference model, and the testbench compares
all 256 memory bytes against it.

**Results:**
- Vector add of 4 elements ran in 8 cycles on four lanes and 25 cycles on one
  lane of the same design, about 3.1x fewer cycles. It is not 4x because LID
  and HALT are fixed overhead.
- In cycle 6 of the trace, one ADD instruction produced 11, 22, 33 and 44 in
  the four lanes at the same time.
- When lanes access consecutive addresses they hit four different banks and
  are all served in one cycle. When all four hit the same bank, a load took 5
  cycles instead of 2 and a store took 4 instead of 1.
- On every run, cycles = instructions + loads + conflict cycles.

**Biggest surprise:**
How little has to be copied to get parallelism. I did not need four CPUs. Only
the register file and ALU are repeated; the PC, ROM and decoder exist once. The
lanes give different results only because each one knows its own ID.

**What would break if every lane had its own PC and instruction memory?**
(Reasoning, not tested.) It would stop being SIMD and become four small CPUs,
which is a multicore design. The lanes could drift onto different instructions,
so there would be no lockstep and the dispatch unit's broadcast would mean
nothing. It would also cost four ROMs and four decoders instead of one.

**What would break if I removed the `served` register from the dispatch unit?**
Any instruction with a bank conflict would never finish. The dispatch unit
would forget which lanes were already granted, so every lane would request
again each cycle, the lowest lane would win every time, and the others would
never be served. I tested this: the bank_conflict program timed out and never
halted. Programs with no conflicts still passed, because all lanes are granted
in the same cycle.

**Why does a load take two cycles and a store only one?**
The shared memory is synchronous, like FPGA block RAM. A store is finished at
the clock edge that ends the grant cycle, because that edge writes the memory.
A load only gets its data into the memory's output register at that edge, so
the lane sees it in the next cycle and needs one more edge to write it into its
own register file.

**Limitations:**
The 3.1x is a cycle count on a 4-element vector, not a time speedup. Clock
frequency is not measured until Vivado, and the arbiter may lengthen the
critical path. The array's front end is not pipelined, so it does not use my
Segment 2 pipeline. Two lanes storing to the same address is a data race where
the highest lane wins. There are no branches and no lane masking yet.

- **Waveform evidence:** cycle trace above; VCD at `sim/pe_array_vector_add.vcd`