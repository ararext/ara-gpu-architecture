#!/usr/bin/env python3
"""
pack_kernels.py — put several assembled kernels into ONE instruction ROM image.

Usage:  python3 tools/pack_kernels.py out.hex SLOT kernel0.hex kernel1.hex ...

Kernel number k is placed at address k * SLOT. That address is the
"command" the host pushes into a queue to run that kernel. The output
uses $readmemh's "@address" syntax, so the gaps between kernels are
simply left unprogrammed.

Example with SLOT = 8:  kernel0 at 0, kernel1 at 8, kernel2 at 16, ...
"""
import sys


def main():
    if len(sys.argv) < 4:
        print(__doc__)
        sys.exit(1)
    out, slot, kernels = sys.argv[1], int(sys.argv[2]), sys.argv[3:]
    lines = []
    for k, path in enumerate(kernels):
        with open(path) as f:
            words = f.read().split()
        if len(words) > slot:
            sys.exit(f"error: {path} has {len(words)} instructions, slot size is {slot}")
        if words[-1].lower() != "f00":
            sys.exit(f"error: {path} does not end in HALT, the array would run into the next slot")
        lines.append(f"@{k * slot:02x}")
        lines.extend(words)
        print(f"  kernel {k}: address {k * slot:2d}  {len(words)} instructions  {path}")
    with open(out, "w") as f:
        f.write("\n".join(lines) + "\n")
    print(f"packed {len(kernels)} kernels -> {out}")


if __name__ == "__main__":
    main()