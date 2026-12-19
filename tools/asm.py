#!/usr/bin/env python3
"""asm.py -- tiny assembler / ROM generator for the picoMIPS demo program.

Source of truth : prog/affine.asm
Generated files : rtl/prog1.sv  (synthesizable case ROM)
                  prog/affine.hex (one 15-bit word per line, address = line)

Usage (from the repository root):
    python tools/asm.py prog/affine.asm --sv rtl/prog1.sv --hex prog/affine.hex
    python tools/asm.py prog/affine.asm --sv rtl/prog1.sv --hex prog/affine.hex --check
    python tools/asm.py --selftest

Supported syntax
    label:            define a symbol for the current address (may share a line
                      with an instruction)
    .word <value>     emit a raw 15-bit word (0x.., 0b.., decimal, or 15'b..)
    INPUT %d
    ADD   %d, %s
    ADDI  %d, %s, imm     signed 8-bit integer (-128..127)
    MULI  %d, %s, coeff   Q0.7 coefficient: decimal 0.75 / 0.5 / -0.5 / ...,
                          or raw 0xNN byte
    HOLD  a, target       a in {0,1}; target is a label or an address
    ; or #                comment to end of line

The default PC width is 4 bits (16 words); the assembler rejects programs that
do not fit or HOLD targets outside the PC range.
"""
from __future__ import annotations

import argparse
import re
import sys
from dataclasses import dataclass, field
from pathlib import Path

# ---------------------------------------------------------------------------
# Encoding constants
# ---------------------------------------------------------------------------
OP_INPUT, OP_ADD, OP_ADDI, OP_MULI, OP_HOLD = 0, 1, 2, 3, 4
OPCODES = {"INPUT": OP_INPUT, "ADD": OP_ADD, "ADDI": OP_ADDI,
           "MULI": OP_MULI, "HOLD": OP_HOLD}
MASK15 = (1 << 15) - 1


class AsmError(Exception):
    """Assembly error with optional source location."""

    def __init__(self, msg: str, line: int | None = None, src: str = ""):
        self.line = line
        self.src = src
        loc = f"line {line}: " if line is not None else ""
        super().__init__(f"{loc}{msg}" + (f"  [{src.strip()}]" if src else ""))


@dataclass
class Item:
    addr: int
    line_no: int
    src: str
    labels: list[str] = field(default_factory=list)
    mnemonic: str = ""          # upper-case mnemonic or ".WORD"
    operands: str = ""          # raw operand text
    raw_word: int | None = None # for .word
    word: int | None = None     # resolved 15-bit instruction word


# ---------------------------------------------------------------------------
# Token helpers
# ---------------------------------------------------------------------------
def _strip_comment(line: str) -> str:
    """Remove ; or # comments (no string literals in this tiny language)."""
    cut = len(line)
    for ch in (";", "#"):
        i = line.find(ch)
        if i != -1:
            cut = min(cut, i)
    return line[:cut]


def _parse_reg(tok: str) -> int:
    m = re.fullmatch(r"%([0-3])", tok.strip()) or re.fullmatch(r"[rR]([0-3])", tok.strip())
    if not m:
        raise AsmError(f"invalid register '{tok}' (expected %0..%3 or r0..r3)")
    return int(m.group(1))


def _parse_int(tok: str, bits: int | None = None) -> int:
    """Parse decimal / 0x hex / 0b binary / 0o octal / 0b.. SystemVerilog binary."""
    t = tok.strip().replace("_", "")
    m = re.fullmatch(r"(\d+)'([bBoOdDhH])([0-9a-fA-F]+)", t)
    if m:
        base = {"b": 2, "o": 8, "d": 10, "h": 16}[m.group(2).lower()]
        val = int(m.group(3), base)
    elif re.fullmatch(r"[+-]?0[xX][0-9a-fA-F]+", t):
        val = int(t, 16)
    elif re.fullmatch(r"[+-]?0[bB][01]+", t):
        val = int(t, 2)
    elif re.fullmatch(r"[+-]?0[oO][0-7]+", t):
        val = int(t, 8)
    elif re.fullmatch(r"[+-]?\d+", t):
        val = int(t, 10)
    else:
        raise AsmError(f"invalid integer '{tok}'")
    if bits is not None and not (-(1 << (bits - 1)) <= val < (1 << (bits - 1))):
        raise AsmError(f"value {val} does not fit in signed {bits} bits")
    return val


def _parse_hold_a(tok: str) -> int:
    t = tok.strip().lower()
    if t in ("0", "1"):
        return int(t)
    raise AsmError(f"HOLD polarity must be 0 or 1, got '{tok}'")


def _parse_coeff(tok: str, frac_shift: int = 7) -> int:
    """Q0.7 coefficient -> raw byte. Decimal values are real values 0.75 etc.;
    hex values (0xNN) are taken as the raw 8-bit field."""
    t = tok.strip().replace("_", "")
    if re.fullmatch(r"[+-]?0[xX][0-9a-fA-F]+", t):
        raw = int(t, 16)
    else:
        try:
            val = float(t)
        except ValueError:
            raise AsmError(f"invalid MULI coefficient '{tok}' (use e.g. 0.75, 0.5, -0.5, or raw 0xNN)")
        scaled = val * (1 << frac_shift)
        if abs(scaled - round(scaled)) > 1e-9:
            raise AsmError(f"coefficient {tok} is not an exact multiple of 1/{1 << frac_shift}")
        raw = int(round(scaled))
    if not (-(1 << frac_shift) <= raw < (1 << frac_shift)):
        raise AsmError(f"coefficient {tok} out of range [-1, {1 - 1 / (1 << frac_shift):.6f}]")
    return raw & 0xFF


def _split_operands(rest: str, arity: int, line_no: int, src: str) -> list[str]:
    parts = [p.strip() for p in rest.split(",")] if rest.strip() else []
    if len(parts) != arity:
        raise AsmError(f"expected {arity} operand(s), got {len(parts)}", line_no, src)
    if any(not p for p in parts):
        raise AsmError("empty operand", line_no, src)
    return parts


def _fmt_word(word: int) -> str:
    """15-bit binary grouped as opcode_Rd_Rs_imm8, e.g. 100_00_00_00000000."""
    b = f"{word & MASK15:015b}"
    return f"15'b{b[0:3]}_{b[3:5]}_{b[5:7]}_{b[7:15]}"


# ---------------------------------------------------------------------------
# Assembler core
# ---------------------------------------------------------------------------
def assemble(text: str, pc_bits: int = 4, source_name: str = "<input>") -> list[Item]:
    """Parse and encode assembly text. Returns items in address order."""
    max_words = 1 << pc_bits
    items: list[Item] = []
    symbols: dict[str, int] = {}
    addr = 0

    # ---- pass 1: labels, addresses, syntax shape -------------------------
    for line_no, raw_line in enumerate(text.splitlines(), 1):
        body = _strip_comment(raw_line).strip()
        if not body:
            continue
        labels: list[str] = []
        # allow one or more leading labels on the same line
        while True:
            m = re.match(r"^([A-Za-z_][A-Za-z0-9_]*)\s*:\s*(.*)$", body)
            if not m:
                break
            labels.append(m.group(1))
            body = m.group(2).strip()
        if labels and not body:
            # label-only line: bind to the next instruction address
            for lb in labels:
                if lb in symbols:
                    raise AsmError(f"duplicate label '{lb}'", line_no, raw_line)
                symbols[lb] = addr
            continue
        if not body:
            continue
        if addr >= max_words:
            raise AsmError(f"program exceeds {max_words} words (pc_bits={pc_bits})", line_no, raw_line)
        for lb in labels:
            if lb in symbols:
                raise AsmError(f"duplicate label '{lb}'", line_no, raw_line)
            symbols[lb] = addr
        parts = body.split(None, 1)
        mnemonic = parts[0].upper()
        operands = parts[1].strip() if len(parts) > 1 else ""
        if mnemonic != ".WORD" and mnemonic not in OPCODES:
            raise AsmError(f"unknown mnemonic '{parts[0]}'", line_no, raw_line)
        items.append(Item(addr=addr, line_no=line_no, src=raw_line.strip(),
                          labels=labels, mnemonic=mnemonic, operands=operands))
        addr += 1

    if not items:
        raise AsmError("empty program")
    if len(items) > max_words:
        raise AsmError(f"program has {len(items)} words; only {max_words} fit in pc_bits={pc_bits}")

    # ---- pass 2: encode ---------------------------------------------------
    for it in items:
        op = it.mnemonic
        if op == ".WORD":
            try:
                val = _parse_int(it.operands.split()[0] if it.operands else "")
            except (AsmError, IndexError) as e:
                raise AsmError(f"bad .word operand: {e}", it.line_no, it.src)
            if not (0 <= val <= MASK15):
                raise AsmError(f".word value 0x{val:X} does not fit in 15 bits", it.line_no, it.src)
            it.word = val
            continue

        try:
            if op == "INPUT":
                (rd,) = _split_operands(it.operands, 1, it.line_no, it.src)
                word = (OP_INPUT << 12) | (_parse_reg(rd) << 10)
            elif op == "ADD":
                rd, rs = _split_operands(it.operands, 2, it.line_no, it.src)
                word = (OP_ADD << 12) | (_parse_reg(rd) << 10) | (_parse_reg(rs) << 8)
            elif op == "ADDI":
                rd, rs, imm = _split_operands(it.operands, 3, it.line_no, it.src)
                word = ((OP_ADDI << 12) | (_parse_reg(rd) << 10) | (_parse_reg(rs) << 8)
                        | (_parse_int(imm, bits=8) & 0xFF))
            elif op == "MULI":
                rd, rs, coeff = _split_operands(it.operands, 3, it.line_no, it.src)
                word = ((OP_MULI << 12) | (_parse_reg(rd) << 10) | (_parse_reg(rs) << 8)
                        | _parse_coeff(coeff))
            elif op == "HOLD":
                a_tok, tgt_tok = _split_operands(it.operands, 2, it.line_no, it.src)
                a = _parse_hold_a(a_tok)
                if re.fullmatch(r"[A-Za-z_][A-Za-z0-9_]*", tgt_tok):
                    if tgt_tok not in symbols:
                        raise AsmError(f"undefined label '{tgt_tok}'", it.line_no, it.src)
                    target = symbols[tgt_tok]
                else:
                    target = _parse_int(tgt_tok)
                if not (0 <= target < max_words):
                    raise AsmError(f"HOLD target {target} outside 0..{max_words - 1}", it.line_no, it.src)
                # HOLD encoding: {opcode[2:0], 2'b00, 2'b00, a, 2'b00, target[4:0]}
                word = (OP_HOLD << 12) | (a << 7) | (target & 0x1F)
            else:
                raise AsmError(f"unhandled mnemonic '{op}'", it.line_no, it.src)
        except AsmError as e:
            if e.line is None:
                raise AsmError(str(e), it.line_no, it.src)
            raise
        it.word = word & MASK15
    return items


# ---------------------------------------------------------------------------
# Artifact generation
# ---------------------------------------------------------------------------
def render_sv(items: list[Item], src_rel: str, pc_bits: int = 4) -> str:
    n = len(items)
    # localparam name for each instruction: from its first label, else I_PCxx
    names: list[str] = []
    used: set[str] = set()
    for it in items:
        if it.labels:
            base = "I_" + re.sub(r"[^A-Za-z0-9_]", "_", it.labels[0]).upper()
        else:
            base = f"I_PC{it.addr:02d}"
        name, k = base, 1
        while name in used:
            name = f"{base}_{k}"
            k += 1
        used.add(name)
        names.append(name)
    width = max(len(x) for x in names) + 2

    out: list[str] = []
    out.append("//-----------------------------------------------------------------------------")
    out.append("// prog1.sv -- program ROM for the picoMIPS affine-transform demo")
    out.append("//")
    out.append(f"// AUTO-GENERATED by tools/asm.py from {src_rel} -- DO NOT EDIT BY HAND.")
    out.append("// Regenerate:")
    out.append("//   python tools/asm.py prog/affine.asm --sv rtl/prog1.sv --hex prog/affine.hex")
    out.append("//")
    out.append(f"// {n} instructions fill the {pc_bits}-bit PC address space ({n}/{1 << pc_bits} entries).")
    out.append("// Instruction fields: {opcode[2:0], Rd[1:0], Rs[1:0], imm8[7:0]}")
    out.append("// HOLD imm8: {a, 2'b00, target[4:0]}; holds while a == sw8, else PC+1.")
    out.append("// LED is updated when an ADDI commits (ADDI doubles as the output instruction).")
    out.append("//-----------------------------------------------------------------------------")
    out.append('`include "opcodes.sv"')
    out.append("")
    out.append("module prog1 #(")
    out.append(f"    parameter int unsigned Psize = {pc_bits},")
    out.append("    parameter int unsigned Isize = 15")
    out.append(") (")
    out.append("    input  logic [Psize-1:0] address,")
    out.append("    output logic [Isize-1:0] I")
    out.append(");")
    out.append("")
    out.append("    // One localparam per instruction word (named from the source label).")
    for it, name in zip(items, names):
        label_txt = (it.labels[0] + ":") if it.labels else ""
        ident = f"{name:<{width}}"
        out.append(f"    localparam logic [14:0] {ident} = {_fmt_word(it.word)}; // PC {it.addr:2d}  {label_txt:<12} {it.mnemonic} {it.operands}".rstrip())
    out.append("")
    out.append("    always_comb begin")
    out.append("        case (address)")
    for it, name in zip(items, names):
        out.append(f"            {pc_bits}'d{it.addr}:{' ' * max(1, 6 - len(str(it.addr)))}I = {name};")
    out.append(f"            default: I = 15'b100_00_00_00000000; // HOLD a=0,target=0; defensive (unreachable for {pc_bits}-bit PC)")
    out.append("        endcase")
    out.append("    end")
    out.append("")
    out.append("endmodule")
    out.append("")
    return "\n".join(out)


def render_hex(items: list[Item], src_rel: str, pc_bits: int = 4) -> str:
    out = [f"// {src_rel} -> 15-bit instruction words, generated by tools/asm.py; do not edit.",
           f"// {len(items)} words; address = line index ({pc_bits}-bit PC, {len(items)}/{1 << pc_bits} entries)."]
    for it in items:
        out.append(f"{it.word:04X}")
    out.append("")
    return "\n".join(out)


# ---------------------------------------------------------------------------
# CLI
# ---------------------------------------------------------------------------
def _selftest() -> int:
    """Assembler self-test: labels, forward/backward refs, .word, Q0.7, negative imm."""
    src = """
start:  .word 0x4000          ; raw HOLD 0,0
loop:   HOLD 1, loop          ; backward ref, a=1 target=1 -> 0x4081
        MULI %2, %0, -0.5     ; 0x38C0
        ADDI %2, %2, 20       ; 0x2A14
next:   .word 15'b100_00_00_00000010 ; raw HOLD a=0 target=2 -> 0x4002
        HOLD 0, start         ; forward/backward ref to 0 -> 0x4000
        MULI r3, r1, 0.75     ; 0x3D60
        ADDI %1, %1, -128     ; imm 0x80; rd=1 rs=1 -> 0x2480
"""
    items = assemble(src, pc_bits=4, source_name="<selftest>")
    got = [it.word for it in items]
    want = [0x4000, 0x4081, 0x38C0, 0x2A14, 0x4002, 0x4000, 0x3D60, 0x2580]
    if got != want:
        print("ASM SELFTEST FAIL")
        for i, (g, w) in enumerate(zip(got, want)):
            print(f"  word {i}: got 0x{g:04X}, want 0x{w:04X}")
        return 1
    # The real source must also assemble and fit in 16 words.
    here = Path(__file__).resolve().parent.parent
    real = assemble((here / "prog" / "affine.asm").read_text(encoding="utf-8"), pc_bits=4,
                    source_name="prog/affine.asm")
    if len(real) != 16:
        print(f"ASM SELFTEST FAIL: affine.asm has {len(real)} words, expected 16")
        return 1
    # Unresolved label and overflow must be rejected.
    for bad, why in (("HOLD 0, nowhere\n", "undefined label"), ("NOP\n", "unknown mnemonic")):
        try:
            assemble(bad, pc_bits=4)
            print(f"ASM SELFTEST FAIL: expected error for {why}")
            return 1
        except AsmError:
            pass
    print(f"ASM SELFTEST PASS: selftest words match; affine.asm assembles to {len(real)} words; error cases rejected.")
    return 0


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description="Tiny assembler / ROM generator for picoMIPS")
    ap.add_argument("source", nargs="?", help="assembly source (e.g. prog/affine.asm)")
    ap.add_argument("--sv", default="rtl/prog1.sv", help="generated SystemVerilog ROM path")
    ap.add_argument("--hex", default="prog/affine.hex", help="generated hex path")
    ap.add_argument("--pc-bits", type=int, default=4, help="PC width in bits (default 4 -> 16 words)")
    ap.add_argument("--check", action="store_true", help="verify generated files are up to date; do not write")
    ap.add_argument("--selftest", action="store_true", help="run assembler self-test and exit")
    args = ap.parse_args(argv)

    if args.selftest:
        return _selftest()
    if not args.source:
        ap.error("source file required (or use --selftest)")
    if not (1 <= args.pc_bits <= 8):
        ap.error("--pc-bits must be in 1..8")

    src_path = Path(args.source)
    try:
        text = src_path.read_text(encoding="utf-8")
        items = assemble(text, pc_bits=args.pc_bits, source_name=str(src_path))
    except FileNotFoundError:
        print(f"ERROR: source not found: {src_path}", file=sys.stderr)
        return 1
    except AsmError as e:
        print(f"ERROR: {e}", file=sys.stderr)
        return 1

    src_rel = str(src_path).replace("\\", "/")
    sv_text = render_sv(items, src_rel, args.pc_bits)
    hex_text = render_hex(items, src_rel, args.pc_bits)

    if args.check:
        ok = True
        for path_s, expected in ((args.sv, sv_text), (args.hex, hex_text)):
            p = Path(path_s)
            if not p.exists():
                print(f"ASM CHECK FAIL: missing generated file {p}")
                ok = False
                continue
            actual = p.read_text(encoding="utf-8").replace("\r\n", "\n")
            if actual != expected:
                print(f"ASM CHECK FAIL: {p} is stale; rerun tools/asm.py without --check")
                ok = False
            else:
                print(f"ASM CHECK OK: {p} matches {src_rel}")
        if not ok:
            return 1
        print(f"ASM CHECK PASS: {len(items)} words, {len({it.addr for it in items})} addresses, pc_bits={args.pc_bits}")
        return 0

    Path(args.sv).parent.mkdir(parents=True, exist_ok=True)
    Path(args.hex).parent.mkdir(parents=True, exist_ok=True)
    Path(args.hex).write_text(hex_text, encoding="utf-8", newline="\n")
    Path(args.sv).write_text(sv_text, encoding="utf-8", newline="\n")
    print(f"Assembled {src_path} -> {len(items)} words (pc_bits={args.pc_bits})")
    print(f"  wrote {args.sv}")
    print(f"  wrote {args.hex}")
    print("  address map: " + ", ".join(f"{it.addr}:{it.mnemonic}" for it in items))
    return 0


if __name__ == "__main__":
    sys.exit(main())
