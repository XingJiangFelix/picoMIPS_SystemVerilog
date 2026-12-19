#!/usr/bin/env python3
"""Cycle-accurate Python model of the picoMIPS RTL as committed in
picoMIPS_SystemVerilog/ (not a Verilog simulator; mirrors the RTL semantics).

Used to cross-check the report's test vector and to quantify fixed-point
error / overflow.  Run:  python review/rtl_model.py
"""
from __future__ import annotations
import re
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent / "picoMIPS_SystemVerilog"
X = None  # unknown / uninitialised (4-state X)


def s8(v):
    if v is X:
        return X
    v &= 0xFF
    return v - 0x100 if v >= 0x80 else v


def load_rom():
    src = (ROOT / "prog1.sv").read_text(encoding="utf-8", errors="replace")
    rom = {}
    for m in re.finditer(r"(\d+):\s*I\s*=\s*15'b([01_]+);", src):
        rom[int(m.group(1))] = int(m.group(2).replace("_", ""), 2)
    # default branch: HOLD a=0, target 0
    for a in range(32):
        rom.setdefault(a, 0b100_00_00_00000000)
    return rom


ROM = load_rom()


class PicoMIPS:
    def __init__(self, init_regs=0):
        self.pc = 0
        self.gpr = [init_regs] * 4  # hardware: FPGA GSR = 0; 4-state sim: X
        self.led = X

    def step(self, sw):
        """One rising clock edge.  sw: 10-bit int (SW[9:0])."""
        sw9 = (sw >> 9) & 1
        sw8 = (sw >> 8) & 1
        data = sw & 0xFF
        I = ROM[self.pc & 0x1F]
        opcode = (I >> 12) & 7
        rd = (I >> 10) & 3
        rs = (I >> 8) & 3
        imm8 = I & 0xFF
        # ---- decoder (combinational) ----
        PCup, func, writeSelect, imm, w = 1, 0, 0, 0, 0
        if opcode == 0:      # INPUT
            w, writeSelect = 1, 1
        elif opcode == 1:    # ADD
            w, func = 1, 0
        elif opcode == 2:    # ADDI
            w, imm, func = 1, 1, 0
        elif opcode == 3:    # MULI
            w, imm, func = 1, 1, 1
        elif opcode == 4:    # HOLD: pass when I[7] != SW8
            if ((I >> 7) & 1) == sw8:
                PCup = 0
        # ---- register read ----
        Rd, Rs = self.gpr[rd], self.gpr[rs]
        alub = imm8 if imm else Rd               # unsigned 8-bit, same bits
        a, b = s8(Rs), s8(alub)
        # ---- ALU ----
        if func == 1:  # RMUL
            if a is X or b is X:
                mul = X
            else:
                mul = a * b  # exact signed product
            if mul is X:
                result = X
            else:
                # RTL: mulResult = a*b (16-bit); result = mulResult[14:7]
                bits = (mul & 0xFFFF) >> 7 & 0xFF
                result = s8(bits)
        else:          # RADD
            result = X if (a is X or b is X) else s8(a + b)
        # ---- write-back mux ----
        Wdata = data if writeSelect else result
        # ---- LED: latch, transparent only when opcode == ADDI ----
        if opcode == 2:
            self.led = result
        # ---- sequential update ----
        if w:
            self.gpr[rd] = Wdata if Wdata is not X else X
        if sw9 == 0:
            self.pc = 0
        elif PCup:
            self.pc = (self.pc + 1) & 0x1F
        else:
            self.pc = I & 0x1F
        return dict(opcode=opcode, rd=rd, rs=rs, imm=imm8, result=result,
                    led=self.led, pc=self.pc, wdata=Wdata)


def run_pair(x, y, init_regs=0):
    """Emulate the human SW8 handshake and return (x2_led, y2_led)."""
    m = PicoMIPS(init_regs=init_regs)
    SW = lambda d, s8v, s9v=1: (s9v << 9) | (s8v << 8) | (d & 0xFF)
    # reset
    for _ in range(2):
        m.step(SW(0, 0, 0))
    # release reset, SW8 low: PC 0 -> 1, stall at HOLD 0
    for _ in range(4):
        m.step(SW(0, 0))
    assert m.pc == 1, m.pc
    # load x1: raise SW8 with data=x
    x2 = None
    for _ in range(4):
        r = m.step(SW(x, 1))
    assert m.pc == 3, m.pc
    # lower SW8: PC 3 -> 4, stall at HOLD 0
    for _ in range(3):
        m.step(SW(x, 0))
    assert m.pc == 4, m.pc
    # load y1: raise SW8 with data=y
    for _ in range(4):
        m.step(SW(y, 1))
    assert m.pc == 6, m.pc
    # lower SW8 and let it compute x2 until HOLD 0 at 11
    for _ in range(10):
        m.step(SW(y, 0))
    assert m.pc == 11, m.pc
    x2 = m.led
    # raise SW8: compute y2 until HOLD 1 at 16
    for _ in range(10):
        m.step(SW(y, 1))
    assert m.pc == 16, m.pc
    y2 = m.led
    # lower SW8: restart
    for _ in range(4):
        m.step(SW(y, 0))
    assert m.pc == 1, m.pc
    return x2, y2, m.gpr[:]


def golden(x, y):
    return 0.75 * x + 0.5 * y + 20, -0.5 * x + 0.75 * y - 20


def main():
    print("report claims (40,40) -> X2=80, Y2=-10;  exact math ->",
          tuple(round(v, 2) for v in golden(40, 40)))
    print(f"{'x1':>5} {'y1':>5} | {'RTL x2':>7} {'RTL y2':>7} | {'exact x2':>9} {'exact y2':>9} | {'err x2':>6} {'err y2':>6}")
    vectors = [(40, 40), (48, 48), (41, 41), (1, 1), (0, 0), (33, 33), (10, 20), (20, 10),
               (127, 127), (100, 100), (127, -128), (-128, 127), (-128, -128), (100, -100),
               (-100, 100), (-1, -1), (3, 5), (7, 9)]
    for x, y in vectors:
        x2, y2, _ = run_pair(x, y)
        ex, ey = golden(x, y)
        print(f"{x:>5} {y:>5} | {str(x2):>7} {str(y2):>7} | {ex:>9.2f} {ey:>9.2f} | {x2-ex:>6.2f} {y2-ey:>6.2f}")

    print("\n-- 4-state power-up (regs = X, as in a plain RTL simulation) --")
    x2, y2, gpr = run_pair(40, 40, init_regs=X)
    print("after (40,40): LED x2 =", x2, " LED y2 =", y2, " regs =", gpr)

    print("\n-- exhaustive error statistics over x,y in [-128,127] --")
    from collections import Counter
    ex2 = Counter(); ey2 = Counter(); wrap_x = 0; wrap_y = 0
    n = 0
    for x in range(-128, 128):
        for y in range(-128, 128):
            # fast model: floor semantics as implemented by RTL datapath
            t2 = ((x * 96) >> 7) + ((y * 64) >> 7)       # floor(0.75x)+floor(0.5y)
            t2 = s8(t2)                                   # 8-bit wrap in ADD
            t2 = s8(t2 + 20)                              # 8-bit wrap in ADDI
            t3 = ((x * -64) >> 7) + ((y * 96) >> 7)       # floor(-0.5x)+floor(0.75y)
            t3 = s8(t3)
            t3 = s8(t3 - 20)
            ex, ey = golden(x, y)
            n += 1
            ex2[t2 - ex] += 1; ey2[t3 - ey] += 1
            if not (-128 <= ex <= 127): wrap_x += 1
            if not (-128 <= ey <= 127): wrap_y += 1
    print("x2 error distribution (RTL - exact):", dict(sorted(ex2.items())))
    print("y2 error distribution (RTL - exact):", dict(sorted(ey2.items())))
    print(f"exact x2 outside int8: {wrap_x}/{n} pairs; exact y2 outside int8: {wrap_y}/{n} pairs")
    # how often does RTL disagree with exact rounded value
    for name, cnt in (("x2", ex2), ("y2", ey2)):
        pass


if __name__ == "__main__":
    main()
