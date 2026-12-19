#!/usr/bin/env python3
"""iss.py -- instruction-set simulator + per-instruction RTL trace checker.

The ISS decodes the *actual generated ROM* in rtl/prog1.sv (localparam words
and the address case table), not the assembly source. It then replays every
commit reported by the RTL simulation (TRACE lines emitted by tb/tb_picoMIPS.sv)
and compares, instruction by instruction:

    PC, opcode, Rd, register write enable, write data, LED write enable,
    LED value after the commit, and (for HOLD) the branch direction via sw8.

Because the trace includes the raw SW[7:0] data and conditioned SW8 sampled at
each commit, the ISS independently predicts INPUT writeback and HOLD next-PC.
Any wrong opcode/Rd/Rs/imm/target in the ROM, or a datapath mismatch, shows up
at the exact trace line / PC.

Usage (from the repository root):
    python tb/iss.py rtl/prog1.sv docs/logs/sim_core.log --hex prog/affine.hex
Exit code 0 = all commits matched; 1 = mismatch or malformed input.
"""
from __future__ import annotations

import argparse
import re
import sys
from collections import Counter
from pathlib import Path

W = 11          # datapath width (signed Q9.2)
FRAC = 2
PC_BITS = 4
PC_MASK = (1 << PC_BITS) - 1
OP_INPUT, OP_ADD, OP_ADDI, OP_MULI, OP_HOLD = 0, 1, 2, 3, 4
OPNAME = {0: "INPUT", 1: "ADD", 2: "ADDI", 3: "MULI", 4: "HOLD"}


def sxt(v: int, bits: int) -> int:
    """Sign-extend a bits-wide two's-complement value."""
    v &= (1 << bits) - 1
    return v - (1 << bits) if v & (1 << (bits - 1)) else v


def clamp(v: int, bits: int) -> int:
    lo, hi = -(1 << (bits - 1)), (1 << (bits - 1)) - 1
    return lo if v < lo else hi if v > hi else v


def q_to_led(q: int) -> int:
    """Q9.2 raw -> rounded integer (half up), saturated to signed int8 (RTL q_to_led)."""
    return clamp((q + (1 << (FRAC - 1))) >> FRAC, 8)


def load_rom_sv(path: Path) -> list[int]:
    """Decode the generated ROM directly from rtl/prog1.sv."""
    text = path.read_text(encoding="utf-8")
    values: dict[str, int] = {}
    for m in re.finditer(r"localparam\s+logic\s+\[14:0\]\s+(\w+)\s*=\s*15'b([01_]+)\s*;", text):
        values[m.group(1)] = int(m.group(2).replace("_", ""), 2)
    slots: dict[int, int] = {}
    for m in re.finditer(r"(\d+)'d(\d+)\s*:\s*I\s*=\s*(\w+)\s*;", text):
        addr = int(m.group(2))
        name = m.group(3)
        if name not in values:
            raise ValueError(f"case entry at PC {addr} refers to unknown localparam '{name}'")
        if addr in slots:
            raise ValueError(f"duplicate ROM case address {addr}")
        slots[addr] = values[name]
    if not slots:
        raise ValueError(f"no ROM case entries found in {path}")
    n = max(slots) + 1
    missing = [a for a in range(n) if a not in slots]
    if missing:
        raise ValueError(f"ROM address gap(s) in {path}: {missing}")
    if n > (1 << PC_BITS):
        raise ValueError(f"ROM has {n} entries; does not fit {PC_BITS}-bit PC")
    return [slots[a] for a in range(n)]


def load_hex(path: Path) -> list[int]:
    words: list[int] = []
    for raw in path.read_text(encoding="utf-8").splitlines():
        line = raw.split("//", 1)[0].strip()
        if not line:
            continue
        words.append(int(line, 16) & 0x7FFF)
    return words


def decode(word: int):
    return ((word >> 12) & 7, (word >> 10) & 3, (word >> 8) & 3, word & 0xFF)


def disasm(word: int) -> str:
    op, rd, rs, imm = decode(word)
    if op == OP_INPUT:
        return f"INPUT %{rd}"
    if op == OP_ADD:
        return f"ADD %{rd}, %{rs}"
    if op == OP_ADDI:
        return f"ADDI %{rd}, %{rs}, {sxt(imm, 8)}"
    if op == OP_MULI:
        return f"MULI %{rd}, %{rs}, {sxt(imm, 8)}/128"
    if op == OP_HOLD:
        return f"HOLD {(imm >> 7) & 1}, {imm & 0x1F}"
    return f"reserved op{op} (NOP)"


def _read_text_auto(path: Path) -> str:
    """Read UTF-8 (with/without BOM) or UTF-16 (PowerShell '>' redirection)."""
    b = path.read_bytes()
    if b.startswith((b"\xff\xfe", b"\xfe\xff")):
        return b.decode("utf-16")
    if b.startswith(b"\xef\xbb\xbf"):
        return b.decode("utf-8-sig")
    return b.decode("utf-8", errors="replace")


def parse_trace(path: Path):
    """Yield ('RESET', None) or ('TRACE', {field: int}) in order."""
    for line_no, raw in enumerate(_read_text_auto(path).splitlines(), 1):
        line = raw.strip()
        if line == "TRACE_RESET":
            yield line_no, "RESET", None
        elif line.startswith("TRACE "):
            fields = {k: int(v) for k, v in re.findall(r"(\w+)=(-?\d+)", line[len("TRACE "):])}
            yield line_no, "TRACE", fields


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description="picoMIPS ISS / RTL commit-trace checker")
    ap.add_argument("sv", help="generated ROM (rtl/prog1.sv)")
    ap.add_argument("trace", help="simulation log containing TRACE / TRACE_RESET lines")
    ap.add_argument("--hex", help="optional generated hex file to cross-check against the ROM")
    ap.add_argument("--quiet", action="store_true", help="only print the summary / errors")
    args = ap.parse_args(argv)

    try:
        rom = load_rom_sv(Path(args.sv))
    except (OSError, ValueError) as e:
        print(f"ISS FAIL: {e}", file=sys.stderr)
        return 1
    if args.hex:
        try:
            hx = load_hex(Path(args.hex))
        except (OSError, ValueError) as e:
            print(f"ISS FAIL: cannot read hex: {e}", file=sys.stderr)
            return 1
        if hx != rom:
            print("ISS FAIL: prog/affine.hex does not match ROM decoded from prog1.sv", file=sys.stderr)
            for a, (w1, w2) in enumerate(zip(rom, hx)):
                if w1 != w2:
                    print(f"  PC {a}: sv=0x{w1:04X} hex=0x{w2:04X}", file=sys.stderr)
            return 1

    if not args.quiet:
        print(f"ROM: {len(rom)} words decoded from {args.sv} (PC width {PC_BITS} bits)")
        for a, w in enumerate(rom):
            print(f"  PC {a:2d}: 0x{w:04X}  {disasm(w)}")
        if args.hex:
            print(f"HEX: {args.hex} matches the decoded ROM word-for-word")

    # ISS architectural state
    regs = [0, 0, 0, 0]
    led = 0
    pc = 0
    # Expected values are derived only from ROM + observed inputs (sw8/data)
    commits = 0
    resets = 0
    errors = 0
    op_hist: Counter[int] = Counter()
    ERR_LIMIT = 20

    def err(msg: str):
        nonlocal errors
        errors += 1
        if errors <= ERR_LIMIT:
            print(f"ISS ERROR: {msg}", file=sys.stderr)

    for line_no, kind, fields in parse_trace(Path(args.trace)):
        if kind == "RESET":
            regs = [0, 0, 0, 0]
            led = 0
            pc = 0
            resets += 1
            continue

        f = fields
        commits += 1
        ctx = f"trace line {line_no} (commit #{commits}, ISS PC {pc})"
        if pc >= len(rom):
            err(f"{ctx}: PC out of ROM range")
            break
        word = rom[pc]
        op, rd, rs, imm = decode(word)
        op_hist[op] += 1

        # ---- independent ISS execution of the instruction at PC ----
        we, wdata, led_we = 0, 0, 0
        next_pc = (pc + 1) & PC_MASK
        if op == OP_INPUT:
            if rd != f.get("rd", -1):
                err(f"{ctx}: trace rd {f.get('rd')} != ROM Rd {rd}")
            we = 1
            wdata = sxt(f.get("data", 0), 8) << FRAC
            regs[rd] = wdata
        elif op == OP_ADD:
            we = 1
            wdata = clamp(regs[rs] + regs[rd], W)
            regs[rd] = wdata
        elif op == OP_ADDI:
            we = 1
            wdata = clamp(regs[rs] + (sxt(imm, 8) << FRAC), W)
            regs[rd] = wdata
            led_we = 1
            led = q_to_led(wdata)
        elif op == OP_MULI:
            we = 1
            prod = regs[rs] * sxt(imm, 8)      # raw Q2 * Q0.7
            rounded = (prod + 64) >> 7         # RTL: (prod_signed + RND) >>> 7
            wdata = clamp(rounded, W)
            regs[rd] = wdata
        elif op == OP_HOLD:
            a = (imm >> 7) & 1
            target = imm & 0x1F
            if target >= len(rom):
                err(f"{ctx}: HOLD target {target} outside ROM")
            sw8 = f.get("sw8", -1)
            next_pc = target if a == sw8 else ((pc + 1) & PC_MASK)
        else:
            next_pc = (pc + 1) & PC_MASK      # reserved: NOP

        # ---- compare every observable commit field ----
        exp = {"pc": pc, "op": op, "rd": rd, "we": we, "wdata": wdata,
               "led_we": led_we, "led": led}
        for key, want in exp.items():
            got = f.get(key)
            if got != want:
                err(f"{ctx}: {key} mismatch: RTL={got}, ISS={want} [{disasm(word)}]")
        if not args.quiet:
            print(f"  ok PC {pc:2d} {disasm(word):<24} we={we} wdata={wdata:5d} led_we={led_we} led={led:4d} sw8={f.get('sw8')}")
        pc = next_pc & PC_MASK

    if commits == 0:
        err("no TRACE lines found in simulation log (was tb_picoMIPS.sv used?)")

    hist = ", ".join(f"{OPNAME.get(o, 'op' + str(o))}={op_hist[o]}" for o in sorted(op_hist))
    if errors == 0:
        print(f"ISS PASS: matched {commits} RTL commits across {resets} reset(s); op histogram: {hist}")
        return 0
    print(f"ISS FAIL: {errors} mismatch(es) over {commits} commits (showing first {ERR_LIMIT}); op histogram: {hist}", file=sys.stderr)
    return 1


if __name__ == "__main__":
    sys.exit(main())
