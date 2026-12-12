#!/usr/bin/env python3
"""
simd_ref.py — golden reference model for the Segment 3 PE array.

Usage:  python3 tools/simd_ref.py program.hex data.hex N_LANES expected.hex [start ...]

It executes the assembled program the way the ISA says it should behave,
with no clocks, no arbiter and no banks, and writes the final 256-byte
shared-memory image. The testbench compares the RTL's memory against it,
byte for byte. Because this model shares no code with the Verilog, a bug
has to be made twice, in two different languages, to slip through.

Segment 4: the model also keeps one "active" flag per lane. An inactive
lane skips every register write and every store.

Segment 4 (controller): optional start addresses run several kernels one
after another, in the order given, the way the GPU controller does. Each
kernel runs from its start address to HALT. Shared memory and the lane
registers carry over from one kernel to the next; the mask is switched
back to "all active" at the start of each. With no start address the
program runs once from address 0, as before.
"""
import sys


def load_hex(path, size):
    mem, addr = [0] * size, 0
    with open(path) as f:
        for tok in f.read().split():
            if tok.startswith("@"):
                addr = int(tok[1:], 16)
            else:
                mem[addr] = int(tok, 16)
                addr += 1
    return mem


def alu(op, a, b):
    return {
        0x1: a + b, 0x2: a - b, 0x3: a * b, 0x4: a & b, 0x5: a | b,
        0x6: a ^ b, 0x7: a << (b & 7), 0x8: a >> (b & 7),
    }[op] & 0xFF


def run(prog, mem, regs, pc):
    n_lanes = len(regs)
    active = [True] * n_lanes                           # the lane mask, reset per kernel
    while True:
        w = prog[pc]
        op, rd, rs1, low = w >> 8, (w >> 6) & 3, (w >> 4) & 3, w & 15
        if op == 0xF:                                   # HALT
            return regs
        if op == 0xE:                                   # mask instructions (function in rd)
            if rd == 0:                                 # MALL
                active = [True] * n_lanes
            elif rd == 1:                               # MEQ
                active = [r[rs1] == r[low & 3] for r in regs]
            elif rd == 2:                               # MLT (unsigned)
                active = [r[rs1] < r[low & 3] for r in regs]
            else:                                       # MINV
                active = [not a for a in active]
            pc += 1
            continue
        before = list(mem)                              # loads see memory as it was
        for lane in range(n_lanes):                     # lowest lane first, like the arbiter
            if not active[lane]:                        # masked lane: instruction has no effect
                continue
            r = regs[lane]
            if 0x1 <= op <= 0x8:
                r[rd] = alu(op, r[rs1], r[low & 3])
            elif op == 0xA:                             # MOVI
                r[rd] = low
            elif op == 0xB:                             # LID
                r[rd] = lane
            elif op == 0xC:                             # LD
                r[rd] = before[(r[rs1] + low) & 0xFF]
            elif op == 0xD:                             # ST (rd field = data register)
                mem[(r[rs1] + low) & 0xFF] = r[rd]
        pc += 1


def main():
    if len(sys.argv) < 5:
        print(__doc__)
        sys.exit(1)
    prog = load_hex(sys.argv[1], 64)
    mem = load_hex(sys.argv[2], 256)
    regs = [[0, 0, 0, 0] for _ in range(int(sys.argv[3]))]
    starts = [int(a, 0) for a in sys.argv[5:]] or [0]
    for start in starts:                                # one kernel per command
        run(prog, mem, regs, start)
    with open(sys.argv[4], "w") as f:
        f.write("\n".join(f"{b:02x}" for b in mem) + "\n")
    print(f"reference model: expected memory -> {sys.argv[4]}")


if __name__ == "__main__":
    main()