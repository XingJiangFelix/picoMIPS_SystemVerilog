#!/usr/bin/env python3
"""Golden reference model for the optimized picoMIPS Q9.2 datapath.

Compares, over the complete signed 8-bit input space (65,536 pairs):
  * exact real arithmetic   x2 = 0.75*x + 0.5*y + 20
                            y2 = -0.5*x + 0.75*y - 20
  * the optimized RTL model (signed Q9.2, exact intermediate values,
    final round-half-up to integer, saturated to int8)
  * the original RTL model (floor-truncated Q0.7 products, 8-bit wrap)

Run:  python tb/golden_model.py
"""
from __future__ import annotations

from collections import Counter


def clamp8(v: int) -> int:
    return 127 if v > 127 else (-128 if v < -128 else v)


def round_div4(num: int) -> int:
    """Round num/4 to nearest integer, ties toward +infinity (matches +2 >>> 2)."""
    t = num + 2
    if t >= 0:
        return t // 4
    return -((-t + 3) // 4)


def exact(x: int, y: int):
    return 0.75 * x + 0.5 * y + 20.0, -0.5 * x + 0.75 * y - 20.0


def new_rtl(x: int, y: int):
    """Q9.2 datapath: raw_x2 = 3x+2y+80, raw_y2 = -2x+3y-80; LED = sat8(round(raw/4))."""
    rx = 3 * x + 2 * y + 80
    ry = -2 * x + 3 * y - 80
    return clamp8(round_div4(rx)), clamp8(round_div4(ry))


def s8(v: int) -> int:
    v &= 0xFF
    return v - 256 if v >= 128 else v


def old_rtl(x: int, y: int):
    """Original RTL: floor(product/128) per MULI, 8-bit wrapping ADD/ADDI."""
    a = s8(((x * 96) >> 7) + ((y * 64) >> 7) + 20)
    b = s8(((x * -64) >> 7) + ((y * 96) >> 7) - 20)
    return a, b


def main() -> None:
    n = 0
    sat_x = sat_y = sat_union = 0
    old_diff = 0
    # Error statistics are split into two regimes:
    #  (a) exact result fits in int8 -> RTL must be within 0.5 LSB of exact;
    #  (b) exact result is outside int8 -> RTL saturates to +127 / -128.
    in_range_outputs = 0
    new_max_in = 0.0
    new_abs_in = 0.0
    old_max_in = 0.0
    old_abs_in = 0.0
    new_err_hist = Counter()
    old_wrap_sign_flips = 0

    for x in range(-128, 128):
        for y in range(-128, 128):
            n += 1
            ex, ey = exact(x, y)
            nx, ny = new_rtl(x, y)
            ox, oy = old_rtl(x, y)

            if (ox, oy) != (nx, ny):
                old_diff += 1

            if not (-128 <= ex <= 127):
                sat_x += 1
            if not (-128 <= ey <= 127):
                sat_y += 1
            if not (-128 <= ex <= 127) or not (-128 <= ey <= 127):
                sat_union += 1

            for e, nv, ov in ((ex, nx, ox), (ey, ny, oy)):
                if -128 <= e <= 127:
                    in_range_outputs += 1
                    dn, do = abs(nv - e), abs(ov - e)
                    new_abs_in += dn
                    old_abs_in += do
                    new_max_in = max(new_max_in, dn)
                    old_max_in = max(old_max_in, do)
                    new_err_hist[round(nv - e, 2)] += 1
                    # old RTL sign flip: exact negative but wrapped positive
                    if e < 0 and ov > 0:
                        old_wrap_sign_flips += 1
                else:
                    # saturation must hit the correct rail
                    want = 127 if e > 127 else -128
                    assert nv == want, (x, y, e, nv)

    print("=" * 78)
    print("picoMIPS golden model: optimized Q9.2 RTL vs exact real arithmetic")
    print("=" * 78)
    print(f"input pairs                              : {n}")
    print(f"in-range output values checked           : {in_range_outputs} / {2 * n} (rest saturate)")
    print(f"new RTL max |error|, in-range outputs    : {new_max_in:.2f} LSB (spec <= 0.5)")
    print(f"new RTL mean |error|, in-range outputs   : {new_abs_in / in_range_outputs:.3f} LSB")
    print(f"new RTL rounding-error histogram (LSB)   : " +
          ", ".join(f"{k:+.2f}:{v}" for k, v in sorted(new_err_hist.items())))
    print(f"old RTL max |error|, in-range outputs    : {old_max_in:.2f} LSB")
    print(f"old RTL mean |error|, in-range outputs   : {old_abs_in / in_range_outputs:.3f} LSB")
    print(f"old RTL sign flips (exact<0 -> RTL>0)    : {old_wrap_sign_flips} in-range outputs")
    print(f"pairs where old RTL != new RTL           : {old_diff} ({old_diff / n:.1%})")
    print(f"exact x2 outside int8 -> clamped to 127  : {sat_x} ({sat_x / n:.2%})")
    print(f"exact y2 outside int8 -> clamped to -128 : {sat_y} ({sat_y / n:.2%})")
    print(f"at least one output clamped              : {sat_union} ({sat_union / n:.2%})")

    # Non-negative (pixel-like) inputs
    nx_out = 0
    for x in range(0, 128):
        for y in range(0, 128):
            ex, _ = exact(x, y)
            if ex > 127:
                nx_out += 1
    print(f"non-negative x,y in [0,127]: exact x2>127 -> clamped to 127: {nx_out}/16384 ({nx_out / 16384:.1%})")

    # Table of the vectors used in the testbenches
    vectors = [(40, 40), (48, 48), (0, 0), (41, 41), (1, 1), (10, 20), (20, 10), (3, 5),
               (7, 9), (-1, -1), (127, 127), (100, 100), (127, -128), (-128, 127),
               (-128, -128), (100, -100), (-100, 100), (-127, -105), (-126, -107),
               (85, 85), (86, 86)]
    print("-" * 78)
    print("TB vectors: (x1,y1) -> exact (x2,y2) | new RTL (x2,y2) | old RTL (x2,y2)")
    for x, y in vectors:
        ex, ey = exact(x, y)
        nx, ny = new_rtl(x, y)
        ox, oy = old_rtl(x, y)
        print(f"  ({x:4d},{y:4d}) -> ({ex:7.2f},{ey:8.2f}) | ({nx:4d},{ny:4d}) | ({ox:4d},{oy:4d})")
    print("=" * 78)


if __name__ == "__main__":
    main()
