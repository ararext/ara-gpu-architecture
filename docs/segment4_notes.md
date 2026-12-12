# Segment 4 — GPU Execution Model (Checkpoint Notes)

## What was built

`rtl/gpu_top.v` — a GPU that is driven by queued commands instead of running one program from reset.

```
  host --> [ queue 0 FIFO ] --+
                              +--> scheduler --> controller FSM --> PE array
  host --> [ queue 1 FIFO ] --+    (who is next)  (start / wait)    (4 lanes, lane mask,
                                                                     shared memory)
```

Built in three parts:

- **4A, lane masking.** `rtl/thread_mask_reg.v` holds one "active" bit per lane. Four new instructions share opcode E: `MALL`, `MEQ Rs1,Rs2`, `MLT Rs1,Rs2`, `MINV`. An inactive lane still receives every instruction, but the dispatch unit suppresses its register writes and memory requests.
- **4B, command FIFO.** `rtl/command_fifo.v` is a synchronous FIFO, 8 entries of 8 bits. Its pointers are one bit wider than the address so that full and empty can be told apart.
- **4C, scheduler and controller.** `rtl/scheduler.v` picks round-robin between two queues. `rtl/gpu_controller_fsm.v` takes one command at a time, starts the array at that kernel's address and waits for `HALT`. `dispatch_unit.v` and `pe_array.v` gained a `start` input and a `START_HALTED` mode.

A **command** is one byte whose low 6 bits are the start address of a **kernel** (a small program ending in `HALT`). `tools/pack_kernels.py` places five kernels in one ROM, 8 instructions apart.

## Two levels of control

| Level | Module | Decides |
|---|---|---|
| Per command | `gpu_controller_fsm.v` | Which kernel runs and when it starts |
| Per instruction | `dispatch_unit.v` | Decode, memory access, write-back |

Controller states: IDLE → FETCH → LOAD → RUN → DONE → IDLE. The fetch, decode, execute, memory and write-back steps of each instruction all happen inside RUN, under the dispatch unit.

## Measured results (Icarus Verilog, from `bash run_tests.sh`)

Lane masking:

| Program | Result | Cycles | Instructions | Loads | Conflict cycles |
|---|---|---|---|---|---|
| masked_add | C = 6 EE 10 EE (EE = untouched) | 11 | 9 | 2 | 0 |
| abs_diff | C = 5 15 0 60 | 12 | 10 | 2 | 0 |
| masked_conflict | mem[13] = 66, mem[15] = 132 | 12 | 10 | 1 | 1 |
| mask_none | C untouched, mem[12..15] = 7 | 12 | 11 | 1 | 0 |

Cycle trace of `masked_add` (mask, req, gnt and we are one bit per lane, lane 0 on the right):

```
  cyc  pc  instr      mask  req   gnt   we   | ALU output of lane 0..3
    6   3  ac0 MOVI  1111  0000  0000  1111  |    0    0    0    0
    7   4  eb1 MASK  1111  0000  0000  0000  |  251    0  249    0
    8   5  1d2 ADD   0101  0000  0000  0101  |    6    2   10    4
    9   6  dc8 ST    0101  0101  0101  0000  |    8    9   10   11
```

Cycle 8 is the proof of masking: all four ALUs compute, but only lanes 0 and 2 write.

Command FIFO (`tb/command_fifo_tb.v`, 19869 checks against a queue model):

```
  3135 cycles: 1583 writes, 1572 reads, 409 overflows, 376 underflows,
  1134 simultaneous read+write (129 of them while full)
```

GPU top (`tb/gpu_top_tb.v`). Commands pushed: queue 0 = add, double, clamp; queue 1 = snap D, snap E.

```
    command  1: queue 0  kernel add    (address  0)   8 cycles in the array
    command  2: queue 1  kernel snap D (address 24)   5 cycles in the array
    command  3: queue 0  kernel double (address  8)   6 cycles in the array
    command  4: queue 1  kernel snap E (address 32)   7 cycles in the array
    command  5: queue 0  kernel clamp  (address 16)   7 cycles in the array
    C = 4 6 15 15   D = 2 3 8 10   E = 4 6 16 20
```

- D is a snapshot taken after `add`, E after `double`, and C is the final value after `clamp`. They differ only because the two queues were interleaved.
- Whole test: 15 kernels, 83 cycles in the array, 143 cycles busy. Controller overhead is 4 busy cycles per kernel.
- Overflow phase: 10 pushes in 10 cycles into an 8-deep queue. One was dropped, `cmd_dropped` was set, and all accepted commands ran exactly once.
- Controller FSM unit test: all 8 state transitions exercised.

## How to read these numbers (viva-ready)

1. **Branch divergence.** Lanes run in lockstep. A per-lane mask decides which lanes keep the result of each instruction. An if/else is: set the mask, run the then-code, `MINV`, run the else-code, `MALL`.
2. **Masking costs time, not correctness.** Both branches always execute in every lane. `abs_diff` runs both subtractions.
3. **Full versus empty.** FIFO pointers are one bit wider than the address. All bits equal means empty. Low bits equal with different top bits means full.
4. **Round-robin.** With both queues waiting, the scheduler serves the one it did not serve last, so neither can starve the other.
5. **Why the tests mean something.** 23 deliberate bugs were injected across the three parts. 22 were caught immediately. One (a mask instruction that is itself masked when every lane is off) was missed by the first version of `mask_none`; the program was extended and now catches it.

## Honest limitations (say these before an examiner asks)

- **The controller states differ from the proposal's list.** FETCH/DECODE/EXECUTE/MEM/WRITEBACK are not controller states here. They happen per instruction inside RUN, under the dispatch unit.
- **Conditions cannot be nested.** A compare replaces the mask. Nesting needs a stack of saved masks, which is the step to full SIMT and is future work.
- **Compares are unsigned only**, and masked lanes still compute, so masking saves no power.
- **Controller overhead is large for short kernels**: 4 cycles each on kernels of 5 to 8 cycles (60 of 143 busy cycles).
- **A command is only an address.** There are no arguments, so kernels work on fixed memory locations.
- **Registers carry over between kernels.** Every kernel must start with `LID`.
- **Single clock.** The FIFO is not safe between two clock domains. Its overflow and underflow flags are one-cycle pulses; only `cmd_dropped` in the top level is sticky.
- **Round-robin is fair by count, not by time**, and queue 1 has no real client until Segment 5.
- Still no branch instructions, and the instruction ROM still reads asynchronously.

## Checkpoint log

- **What I built:**
A command-driven GPU. A host pushes commands into two FIFO queues. A round-robin
scheduler picks the next one, and a five-state controller starts the PE array at
that kernel's address and waits for HALT. Inside the array I added a lane mask:
one active bit per lane, set by compare instructions, which stops inactive lanes
from writing registers or touching memory.

**Results:**
- masked_add wrote C only in the two lanes where A was greater than 0 and left
  the other two at 0xEE.
- The FIFO passed 19869 checks, including 129 simultaneous read and writes while full.
- Five commands from two queues ran in the order add, snap D, double, snap E,
  clamp, and the final memory matched the Python model byte for byte.
- The controller costs 4 cycles per kernel on top of the kernel itself.

**Biggest surprise:**
That a test can pass and still be missing something. The mask_none program
passed even when the mask instruction was broken, because nothing checked that
the lanes came back on afterwards. Only breaking the design on purpose showed it.

**What would break if the mask were applied to register writes but not to memory requests?**
Inactive lanes would still store to shared memory, so a masked store would
corrupt data the program meant to leave alone. I tested this: masked_add and
mask_none both failed against the reference model.

**What would break if the FIFO pointers were only as wide as the address?**
Full and empty would look the same, because in both cases the two pointers are
equal. The FIFO could not tell a completely full queue from an empty one, so it
would either refuse writes when empty or lose data when full.

**Why does the controller latch the address in FETCH instead of reading it from the FIFO later?**
Popping the command moves the FIFO on to the next entry, so one cycle later the
head is a different command, or nothing. I tested this: without the latch the
controller started the wrong kernel and the system test timed out.

**Why does `start` reset the mask?**
A kernel may end with some lanes switched off. Without the reset, the next
kernel would silently run on fewer lanes. k_clamp