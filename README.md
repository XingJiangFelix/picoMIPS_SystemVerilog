# picoMIPS_SystemVerilog

A small 8-bit picoMIPS-style microprocessor, originally designed as a University of Southampton ELEC6234 coursework project and run on a Terasic DE0 FPGA. The processor executes an affine transformation on two switched-in signed 8-bit coordinates:

```
x2 =  0.75*x1 + 0.5*y1 + 20
y2 = -0.5*x1  + 0.75*y1 - 20
```

This repository has been **reviewed, hardened and re-verified**. The original course report (`6234Report_xj.pdf`) is kept unchanged for provenance; its `X2=80` figure for input `(40,40)` is an erratum (actual `(70, -10)`, see [Errata](#errata)). All review findings and their resolutions are in [`docs/REVIEW.md`](docs/REVIEW.md), the independent second review in [`docs/ALT_REVIEW.md`](docs/ALT_REVIEW.md), and the measured verification results in [`docs/VERIFICATION.md`](docs/VERIFICATION.md).

---

## NEW: fully pipelined streaming engine — one result per clock

The latest iteration re-architects the datapath as a **5-stage feed-forward pipeline** ([`rtl/pipe/picoMIPS_pipe.sv`](rtl/pipe/picoMIPS_pipe.sv)) that consumes one signed 8-bit input per clock (`x0, y0, x1, y1, ...`) and emits **one signed 8-bit result on every clock** after fill (`x2_0, y2_0, x2_1, y2_1, ...`, `out_sel` = 0 for x2 / 1 for y2):

| Stage | Operation | Registers |
|---|---|---|
| S0 capture/align | capture x, pair it with y; convert to signed Q9.2 | `x_hold`, `s0_x_q`, `s0_y_q`, `s0_valid` |
| S1 terms | `0.75x`, `−0.5x`, `0.5y`, `0.75y` via shifts/adds only (no multiplier) | `s1_*` (4×11 b) |
| S2 accumulate | `x2_raw = 0.75x + 0.5y + 80`, `y2_raw = −0.5x + 0.75y − 80` | `s2_x2_raw`, `s2_y2_raw` |
| S3 round/saturate | `(raw + 2) >>> 2`, clamp to int8 | `s3_x2`, `s3_y2` |
| S4 serialize | emit x2 on one clock, y2 on the next | `out_valid/out_data/out_sel` |

Measured results (Icarus 13.0, exhaustive self-checking TB [`tb/tb_picoMIPS_pipe.sv`](tb/tb_picoMIPS_pipe.sv), logs [`docs/logs/pipe_*`](docs/logs/)):

- **All 65,536 signed (x,y) pairs** streamed as 131,072 input beats → **131,072 results, 0 errors**; every result matches the rounded/saturated golden arithmetic.
- After the first valid output (sampled cycle 6), `out_valid` stays high for **131,072 consecutive clocks for 131,072 results** → exactly **1 result/clock**, latency **5 clocks** from x0 capture (50 MHz: 100 ns; theoretical 50 M results/s).
- Verilator `-Wall`: **0 warnings / 0 errors** (core and DE0 wrapper); Yosys: core **406** generic cells / **118** FFs, wrapper **561** cells / **170** FFs, **0 latches, 0 `$mul`**; no Quartus/Fmax run (see limits).
- DE0 wrapper [`rtl/pipe/picoMIPS_pipe4test.sv`](rtl/pipe/picoMIPS_pipe4test.sv): built-in exhaustive stream source; `LED[7:0]` is a 10 Hz slow monitor of `out_data`, `LED[8]` = `out_sel`, `LED[9]` = valid-seen (actual 1/clock throughput is observed in simulation / with SignalTap on `out_valid/out_data`).
- Reproduce: `powershell -ExecutionPolicy Bypass -File sim/run_pipe_verification.ps1`.

Full architecture, cycle-by-cycle timing table, exactness argument, synthesis numbers and limitations are in [`docs/PIPELINE.md`](docs/PIPELINE.md). **Scope note:** this is a dedicated streaming datapath for the fixed affine transform, not a general-purpose 5-stage ISA CPU; the scalar picoMIPS core, assembler, ISS and human-handshake demo documented below are retained unchanged as the reference/legacy implementation.

---

## NEW: general-purpose 5-stage pipelined CPU — `picoMIPS5` (IF/ID/EX/MEM/WB + forwarding + stalls + II=1 multiply)

[`rtl/cpu5/picoMIPS5.sv`](rtl/cpu5/picoMIPS5.sv) is a classic five-stage in-order pipeline for the **full picoMIPS ISA** (`INPUT/ADD/ADDI/MULI/HOLD`, same 15-bit encodings, same Q9.2 rounded/saturated datapath, same `ADDI = OUT` convention). The existing 16-instruction human program (`prog/affine.hex`) runs on it unchanged, and the same core runs arbitrary TB-supplied programs through its external `imem_addr/imem_instr` fetch interface.

- **Stages**: IF (`pc` + external ROM) → ID (decode, reg read, WB→ID bypass, HOLD resolution, hazard detect) → EX (operand forwarding, saturating ALU, multiplier stage 1) → MEM (multiplier stage 2: add partials, round half-up, saturate) → WB (write regfile, LED on `led_we`).
- **Forwarding**: EX/MEM→EX, MEM/WB→EX, MEM/WB→ID. ALU chains (ADDI→ADD, ADD→MULI, …) run at **1 instruction/clock with zero stalls**.
- **Hazard stall**: a MULI result is final at the end of MEM. Only a consumer **immediately** after MULI stalls — exactly **one bubble**; consumers ≥2 instructions later are covered by forwarding/WB bypass. Taken `HOLD` is resolved in ID as a branch (redirect + flush; self-target polls every 2 clocks, non-self targets supported).
- **Pipelined multiplier, initiation interval 1**: EX computes two 19-bit partial sums from the low/high nibbles of the signed Q0.7 coefficient using masked shifts/adds only (`$mul = 0`); MEM adds them and rounds/saturates. A **new MULI can enter EX on every clock**; back-to-back independent MULIs stream at 1 multiply/clock.
- **Measured** (Icarus 13.0, `tb/tb_picoMIPS5.sv`, logs [`docs/logs/cpu5_*`](docs/logs/)):
  - **Human program**: `(40,40)`, `(41,41)`, `(127,127)`, `(−128,−128)`, `(−127,−105)`, `(48,48)` with SW8-high-at-reset — all LED/GPR/HOLD/wrap checks pass.
  - **Throughput benchmark**: ADDI + 14 independent MULIs → **15 WB commits in 15 consecutive clocks (IPC = 1)**, **14 MULIs issued in 14 consecutive clocks (II = 1, 0 gaps)**, 0 stalls, all results correct.
  - **Hazard tests**: MULI→ADD→MULI→ADDI chain stalls **exactly 2 cycles** and produces correct results; dependent MULI→MULI chain stalls 2 cycles with forwarding into the multiplier input; WB→ID bypass test runs with **0 stalls**; non-self `HOLD 0,2` taken branch flushes PC1 correctly.
  - Verilator 5.050 `-Wall`: **0 warnings / 0 errors** for core and DE0 wrapper. Yosys 0.72: core **1147** generic cells / **179** FFs, wrapper **1308** cells / **219** FFs, **0 latches, 0 `$mul`**, `check` 0 problems. Quartus/Fmax not rerun (not available here).
- **DE0 wrapper**: [`rtl/cpu5/picoMIPS5_4test.sv`](rtl/cpu5/picoMIPS5_4test.sv) keeps the same `SW_RESET_N/SW_HANDSHAKE/SW_DATA/LED` interface and the same generated `prog1` ROM; the compute section streams at 50 MHz while the human SW8 handshake paces the demo.
- **Reproduce**: `powershell -ExecutionPolicy Bypass -File sim/run_cpu5_verification.ps1`.
- **Docs**: full microarchitecture, forwarding/hazard tables, multiplier derivation, per-test evidence, synthesis and limitations in [`docs/CPU5.md`](docs/CPU5.md).

**Three implementations now coexist** (all verified by their own scripts): `rtl/` scalar reference/legacy (707 cells / 105 FFs), `rtl/pipe/` dedicated streaming engine (one affine result every clock, 406 cells / 118 FFs), and `rtl/cpu5/` general-purpose 5-stage pipelined CPU (IPC=1, MULI II=1, 1147 cells / 179 FFs). The scalar docs below remain valid for `rtl/`/`prog/`/`tools/`.

---

## What changed (review findings → fixes)

| # | Original issue (upstream `main` @ `262493c`) | Fix in this commit |
|---|---|---|
| F1 | `LED` assigned only on ADDI inside `always_comb` → inferred 8-bit latch, no reset, power-up X, transparent-period glitches | LED is a reset flip-flop updated only when ADDI commits (`rtl/picoMIPS.sv`) |
| F2 | `counter.sv` was a broken stub (`count` 1 bit, divider commented out, `clk = fastclk`), never instantiated; `n=24` is 2.98 Hz at 50 MHz, not 10 Hz; main had no board top | Deleted `counter.sv`; added `tick_gen.sv` (50 MHz / 5,000,000 = 10 Hz single-cycle `ce`) and restored `picoMIPS4test.sv` top with `reset_sync`, `sync_inputs`, `tick_gen`, core |
| F3 | `mulResult[14:7]` truncated toward −∞ (no rounding; up to 1.25 LSB low, 43 in-range sign flips) and 8-bit ADD/ADDI wrapped (`x2` wrapped to negative for 22.2% of non-negative inputs) | Datapath widened to signed 11-bit **Q9.2**; all program intermediates are exact multiples of 0.25; only the final LED conversion rounds half-up and saturates to int8. In-range error ≤ 0.50 LSB (mean 0.25); out-of-range values clamp to +127/−128 |
| F4 | Register file / LED had no reset; `MULI %0,%0,0` cannot clear X (`X*0=X`) and is redundant | Synchronous reset on `regs`, LED, PC, multiplier, tick, debounce; the dead clear instruction removed and the restart HOLD folded into a 4-bit PC wrap (18 → **16 instructions**, HOLD targets re-indexed) |
| F5 | Raw mechanical switches fed the FSM (`SW[8]`), data path (`SW[7:0]`) and async reset | `sync_inputs.sv`: 2-FF synchronizers for SW[8]/SW[7:0] + 2^19-clock (~10.5 ms) debounce for SW[8]; `reset_sync.sv`: async assert / sync deassert of SW[9] |
| F6 | Combinational 8×8 multiplier on the single-cycle path; multiplier toggled every cycle | 8-step shift-add `mul_unit.sv` (160 ns at 50 MHz, invisible at 10 Hz); single-cycle path now only 11-bit saturating add; no `$mul`, ALU 433 → 73 generic cells |
| F7 | No testbench, Quartus files, constraints or CI in `main`; old `master` TB was non-self-checking with inconsistent timing/comments | Self-checking core + board-level TBs, golden model, one-command verification script, logs and reports (see below) |
| F8 | Redundant ALU double decode, dead default, fake `n` parameterisation, dead `alucodes.sv` macros | Clean `alu.sv` saturating adder, truly `W`-parameterised `mul_unit.sv`, `alucodes.sv` removed |
| F9 | Hand-written 15-bit magic numbers, unused 32×16 `progMem`, stale 2012 file header, inconsistent `master` `prog.hex` | Program source of truth is now `prog/affine.asm` (symbolic labels, `.word`, Q0.7 coefficients); `tools/asm.py` generates `rtl/prog1.sv` (named localparams + comments) and `prog/affine.hex`, with `--check` in regression; unused array removed |
| F10 | Wrong comments (`top 2 bits`, `sync reset`, `MULI` operand), thin README, report vector `(40,40)→(80,−10)` | All RTL rewritten with comments; this README; erratum documented below |

### Follow-up: 16-instruction program in a 4-bit PC

The program was then tightened from 17 to **16 instructions**, which exactly fills a **4-bit PC** (`Psize = 4`, 16-entry ROM). The former PC16 `HOLD a=0 -> 0` restart instruction is gone: the last instruction, PC15 `HOLD a=1 -> 15`, holds y2 while SW8 is high, and when SW8 is released the 4-bit PC simply increments and wraps `15 -> 0`, landing back at the idle `HOLD` at PC0. All HOLD targets (0, 2, 3, 5, 10, 15) fit in four bits; ISA, LED values and the user-facing switch sequence are unchanged. Measured effect (same testbenches, unchanged): 17 → 16 instruction executions per pair (HOLD wait cycles not counted), ROM 17/32 → 16/16 entries used, Yosys core 726 → **709** generic cells (`prog1` 58 → 45, `pc` 18 → 14), FFs 106 → **105**, top 927 → **910**; all 24 core + 6 top trials and Verilator `-Wall` still pass. A final small RTL cleanup (drive `reg_wdata` only when `reg_we=1`, and rename the decoder's ADDI strobe to `led_we`) trims another 2 gates: core **707**, top **908**, with identical behaviour.

Trade-off, stated honestly: versus the original RTL, Yosys generic gate count for the core rises 634 → **707** (11-bit register file, saturating adder, 49 flip-flops in the iterative multiplier, plus synchronisers in the top; partly offset by the 16-entry ROM and 4-bit PC). Quartus was not available here, so the original 126 LE / <1% figure and Fmax were **not** re-measured; see [`docs/VERIFICATION.md`](docs/VERIFICATION.md) §4 and §6.

---

## Repository layout

```
rtl/
  opcodes.sv        instruction encoding + datapath format constants (guarded `include)
  picoMIPS.sv       optimized core (Q9.2, registered LED, mul handshake)
  picoMIPS4test.sv  DE0 top: reset_sync + sync_inputs + tick_gen + core
  decoder.sv        combinational decoder
  alu.sv            11-bit saturating adder (ADD / ADDI)
  mul_unit.sv       8-step shift-add multiplier (MULI)
  regs.sv           4 x 11-bit register file with reset
  pc.sv             4-bit PC with clock enable and reset (16-entry program; wraps 15 -> 0)
  prog1.sv          16-instruction program ROM (all 16 addresses used)
  tick_gen.sv       50 MHz -> 10 Hz single-cycle tick
  sync_inputs.sv    2-FF synchronizers + SW8 debounce
  reset_sync.sv     async-assert / sync-deassert reset bridge
rtl/pipe/           NEW: pipelined streaming engine (1 affine result/clock)
  picoMIPS_pipe.sv     5-stage feed-forward pipeline core (406 cells / 118 FFs)
  picoMIPS_pipe4test.sv DE0 wrapper: exhaustive stream source + 10 Hz LED monitor
rtl/cpu5/           NEW: general-purpose 5-stage pipelined CPU (IF/ID/EX/MEM/WB)
  picoMIPS5.sv         pipelined ISA core: forwarding, MULI-use stall, 2-stage mul II=1 (1147 cells / 179 FFs)
  picoMIPS5_4test.sv   DE0 wrapper: reset_sync + sync_inputs + prog1 ROM + core
tools/
  asm.py               tiny assembler: prog/affine.asm -> rtl/prog1.sv + prog/affine.hex
                       (labels, .word, Q0.7 coefficients; --check, --selftest)
prog/
  affine.asm           assembly source of truth (symbolic labels for every HOLD target)
  affine.hex           generated 15-bit words (address = line index), cross-checked by ISS
tb/
  tb_picoMIPS.sv       self-checking core testbench (24 trials) + per-commit TRACE for the ISS
  tb_picoMIPS4test.sv  self-checking board-level testbench (6 trials + glitch test)
  tb_picoMIPS_pipe.sv  NEW: exhaustive streaming TB (65,536 pairs -> 131,072 results, 1/clock)
  tb_picoMIPS5.sv      NEW: 5-stage CPU TB: human program 6 vectors + throughput/hazard/bypass/HOLD-branch tests
  golden_model.py      exhaustive 65,536-pair golden model / statistics
  iss.py               instruction-set simulator: decodes rtl/prog1.sv and checks every trace
sim/
  run_verification.ps1       scalar core: asm + Icarus + ISS + Verilator + Yosys + golden
  run_pipe_verification.ps1  NEW: streaming engine: exhaustive sim + Verilator + Yosys
  run_cpu5_verification.ps1  NEW: 5-stage CPU: TB + Verilator + Yosys
  yosys_core.ys, yosys_top.ys, yosys_pipe_core.ys, yosys_pipe_top.ys, yosys_cpu5_core.ys, yosys_cpu5_top.ys
docs/
  CPU5.md               NEW: 5-stage pipelined CPU architecture, forwarding/hazards, multiplier, results, limits
  PIPELINE.md           NEW: pipelined streaming engine architecture, timing, results, limits
  REVIEW.md             accepted review report + resolution table
  ALT_REVIEW.md         independent second review (historical record)
  VERIFICATION.md       verification report for the optimized scalar RTL
  logs/                 raw logs (pipe_* for the pipelined engine)
  verification/original_rtl/  baseline evidence for upstream main (old TB, old model, old logs)
6234Report_xj.pdf   original coursework report (unchanged)
LICENSE             Unlicense
```

---

## Instruction set

15-bit instruction word: `[14:12]` opcode, `[11:10]` Rd, `[9:8]` Rs, `[7:0]` imm8.

| Opcode | Mnemonic | Behaviour (optimized RTL) |
|---|---|---|
| `000` | `INPUT` | `gpr[Rd] <- SW[7:0]` (signed integer, stored in Q9.2) |
| `001` | `ADD` | `gpr[Rd] <- sat(Rs + Rd)` (Q9.2) |
| `010` | `ADDI` | `gpr[Rd] <- sat(Rs + imm8)`; also `LED <- sat8(round(result))` |
| `011` | `MULI` | `gpr[Rd] <- sat(round(Rs * imm8 / 128))`; `imm8` is a signed Q0.7 coefficient (`0x60`=+0.75, `0x40`=+0.5, `0xC0`=−0.5); executed by the iterative shift-add unit |
| `100` | `HOLD` | `imm8 = {a, 2'b00, target[4:0]}`. While `a == sw8`: `PC <- target` (hold); when `a != sw8`: `PC <- PC+1`. With the 4-bit PC only `target[3:0]` is used (all targets are ≤ 15); when PC=15 passes it wraps to 0 |
| `101/110/111` | — | reserved, behave as NOP |

External behaviour is unchanged for the demo program, except that results are now correctly rounded and saturated instead of floored/wrapped. `(40,40)` still gives `(70, -10)`.

### Program (`rtl/prog1.sv`)

| PC | Instruction | Effect |
|---:|---|---|
| 0 | `HOLD a=0 -> 0` | wait for SW8=1 |
| 1 | `INPUT %0` | `%0 <- x1` |
| 2 | `HOLD a=1 -> 2` | wait for SW8=0 |
| 3 | `HOLD a=0 -> 3` | wait for SW8=1 |
| 4 | `INPUT %1` | `%1 <- y1` |
| 5 | `HOLD a=1 -> 5` | wait for SW8=0 |
| 6 | `MULI %2,%0,0.75` | `%2 <- 0.75*x1` |
| 7 | `MULI %3,%1,0.5` | `%3 <- 0.5*y1` |
| 8 | `ADD %2,%3` | `%2 <- %2+%3` |
| 9 | `ADDI %2,%2,20` | `%2 <- %2+20`; `LED <- x2` |
| 10 | `HOLD a=0 -> 10` | hold x2 on LED; wait for SW8=1 |
| 11 | `MULI %2,%0,-0.5` | `%2 <- -0.5*x1` |
| 12 | `MULI %3,%1,0.75` | `%3 <- 0.75*y1` |
| 13 | `ADD %2,%3` | `%2 <- %2+%3` |
| 14 | `ADDI %2,%2,-20` | `%2 <- %2-20`; `LED <- y2` |
| 15 | `HOLD a=1 -> 15` | hold y2 on LED while SW8=1; when SW8 falls, the 4-bit PC increments and wraps `15 -> 0`, restarting at PC0 |

The 16 instructions occupy **all 16 addresses** of the 4-bit PC; there is no unused ROM slot and no separate restart HOLD. A full x1,y1 → x2,y2 pair commits 16 instructions (1.6 s of instruction ticks at 10 Hz, excluding HOLD wait ticks and user think/press time).

### Assembler and generated ROM

[`rtl/prog1.sv`](rtl/prog1.sv) and [`prog/affine.hex`](prog/affine.hex) are **generated** from [`prog/affine.asm`](prog/affine.asm) by [`tools/asm.py`](tools/asm.py); do not edit them by hand. Every HOLD target is a symbolic label (`WAIT_X`, `RELEASE_X`, `WAIT_Y`, `RELEASE_Y`, `SHOW_X`, `SHOW_Y`), so inserting/removing an instruction no longer requires renumbering hand-written targets.

```
prog/affine.asm
   WAIT_X:     HOLD 0, WAIT_X       ; hold while SW8=0
   LOAD_X:     INPUT %0
   ...
   OUTPUT_X:   ADDI %2, %2, 20      ; ADDI = OUT: LED <- x2
   ...
   SHOW_Y:     HOLD 1, SHOW_Y       ; release -> 4-bit PC wraps 15 -> 0
```

```powershell
# regenerate both artifacts after editing prog/affine.asm
python tools/asm.py prog/affine.asm --sv rtl/prog1.sv --hex prog/affine.hex
# regression guard: fail if the generated files are stale
python tools/asm.py prog/affine.asm --sv rtl/prog1.sv --hex prog/affine.hex --check
# assembler self-test (labels, forward/backward refs, .word, Q0.7, negative imm, error cases)
python tools/asm.py --selftest
```

Assembler syntax: `label:` (may share a line with an instruction), `.word <15-bit value>` for raw words, `INPUT %d`, `ADD %d,%s`, `ADDI %d,%s,imm` (signed integer), `MULI %d,%s,coeff` (`0.75`, `0.5`, `-0.5`, … in Q0.7, or raw `0xNN`), `HOLD a,target` (`a∈{0,1}`, target label or address), `;`/`#` comments. It rejects undefined/duplicate labels, unknown mnemonics, bad register numbers, out-of-range immediates, PC overflow (>16 words) and HOLD targets outside the 4-bit PC. The generated `rtl/prog1.sv` keeps one named `localparam` per instruction (e.g. `I_WAIT_X`, `I_OUTPUT_X`) and a readable address `case`; `prog/affine.hex` contains the same 16 words, and `tb/iss.py --hex` verifies the two agree word-for-word.

### Output convention: ADDI is the output instruction

The core has **no separate `OUT` instruction**. Instead, `ADDI` doubles as the architectural output: the decoder asserts `led_we` only for `ADDI`, and the core registers `LED <= sat8(round(result))` when that ADDI commits. The program is written under this convention — `OUTPUT_X` (`ADDI %2,%2,20`) and `OUTPUT_Y` (`ADDI %2,%2,-20`) are the final steps of x2 and y2 respectively. Consequences, stated explicitly:

- inserting an `ADDI` in the middle of a computation will refresh `LED` with that intermediate value;
- if the last operation of an output is changed to `ADD`/`MULI`, `LED` will **not** update for it;
- adding a dedicated `OUT Rd` on a free opcode (e.g. `101`) would decouple display from arithmetic, at the cost of one extra instruction per output (16 → 18 instructions) and a slightly larger decoder. For this compact course demo the convention is kept and documented here and in [`rtl/decoder.sv`](rtl/decoder.sv) / [`rtl/picoMIPS.sv`](rtl/picoMIPS.sv) (`led_we` strobe), rather than paying two extra instructions. `tb/iss.py` checks the convention on every commit via the `led_we` trace field.

---

## Using it on the DE0 board

Top module: `picoMIPS4test` (default `TICK_DIV = 5_000_000`, `DEBOUNCE_LOG2 = 19`).

| DE0 resource | Top-level port | Function |
|---|---|---|
| 50 MHz clock | `fastclk` | single system clock for everything |
| SW[9] | `SW_RESET_N` | reset, active low (up = run) |
| SW[8] | `SW_HANDSHAKE` | debounced handshake / "next" switch |
| SW[7:0] | `SW_DATA[7:0]` | signed data switches |
| LED[7:0] | `LED` | signed result (two's complement), 0 after reset |

Sequence (each SW8 level must be held longer than the ~10.5 ms debounce):

1. `SW_RESET_N = 1` (SW9 up). LED reads `00`.
2. Set `SW_DATA[7:0] = x1`, toggle `SW_HANDSHAKE` up (1). `x1` is captured on the rising level.
3. Toggle `SW_HANDSHAKE` down (0).
4. Set `SW_DATA[7:0] = y1`, toggle `SW_HANDSHAKE` up, then down again. The core computes `x2`; it appears on `LED[7:0]` and is held.
5. Toggle `SW_HANDSHAKE` up: `y2` is computed and shown on `LED[7:0]`.
6. Toggle `SW_HANDSHAKE` down: PC15 passes and the 4-bit PC wraps to PC0; LED keeps y2 and the core is ready for the next pair (no reset needed).

Example: `x1 = 40 (0x28)`, `y1 = 40 (0x28)` → LED shows `0x46` (70) for x2, then `0xF6` (−10) for y2. Fractions are rounded and out-of-range results saturate (e.g. `x1=y1=127` → x2 `0x7F` = 127 instead of a wrapped negative value).

No Quartus project is included; create a project with top `picoMIPS4test`, assign the DE0 pins to the ports above, and use a single 50 MHz clock constraint. `rtl/picoMIPS.sv` can be synthesised alone to measure the core.

---

## Verification

Everything below was actually run with Icarus Verilog 13.0, Verilator 5.050 and Yosys 0.72 (open-source, installed under `../tools/` during this review).

- **Scalar core / assembler / ISS (legacy reference)** — reproduce with `sim/run_verification.ps1` (this section).
- **Pipelined streaming engine** — reproduce with `sim/run_pipe_verification.ps1`; results in [`docs/PIPELINE.md`](docs/PIPELINE.md).
- **General-purpose 5-stage pipelined CPU** — reproduce with `sim/run_cpu5_verification.ps1`; results in [`docs/CPU5.md`](docs/CPU5.md).

Reproduce the scalar-core regression from the repository root:

```powershell
powershell -ExecutionPolicy Bypass -File sim/run_verification.ps1
```

Latest results (raw logs in [`docs/logs/`](docs/logs/)):

| Check | Result |
|---|---|
| Assembler `tools/asm.py` | `ASM SELFTEST PASS` (labels, `.word`, Q0.7, negative imm, error cases); `ASM CHECK PASS`: `rtl/prog1.sv` and `prog/affine.hex` match `prog/affine.asm` (16 words, 16/16 addresses) |
| Core simulation `tb/tb_picoMIPS.sv` | **24 trials, 0 errors** — rounding, saturation, HOLD dwell, wrap, SW8-high-at-reset, reset-during-multiply recovery; emits a per-commit `TRACE` |
| Per-instruction ISS `tb/iss.py` | decodes the generated `rtl/prog1.sv` + checks `prog/affine.hex`; **matched 582 RTL commits across 78 resets, 0 mismatches** (PC, opcode, Rd, we, wdata, led_we, LED after every commit, HOLD branch via sw8). Negative test: corrupting `OUTPUT_X` imm 20→21 is caught at trace line 20 / PC 9 (`wdata mismatch: RTL=280, ISS=284`, `led mismatch: RTL=70, ISS=71`) |
| Board-level simulation `tb/tb_picoMIPS4test.sv` | **6 trials + glitch test, 0 errors** — full reset-sync → sync/debounce → tick → core path with scaled dividers (`TICK_DIV=8`, `DEBOUNCE_LOG2=3`); a 4-clock SW8 pulse is rejected |
| Golden model `tb/golden_model.py` | 65,536 pairs: in-range max error **0.50 LSB**, mean **0.250 LSB**; 7,670 out-of-range outputs correctly saturated; old RTL differed on 94.4% of pairs |
| Verilator `--lint-only -Wall` | **0 warnings, 0 errors** (old RTL: 8 warnings incl. LATCH) |
| Yosys synthesis | no latches (`$_DLATCH_*` = 0), no `$mul`; `check` reports 0 problems. Core **707** generic cells / **105** FFs; top **908** cells / 168 FFs; `prog1` 45 cells, `pc` 14 cells |
| Not run | Quartus synthesis/P&R, TimeQuest Fmax, gate-level simulation (no Altera tools on this machine) |

Details, limits and the full old-vs-new tables are in [`docs/VERIFICATION.md`](docs/VERIFICATION.md). Baseline evidence for the original RTL (latch inference by Yosys/Verilator, 11-trial simulation, floor/wrap statistics) is archived under [`docs/verification/original_rtl/`](docs/verification/original_rtl/).

---

## Errata in the original report

`6234Report_xj.pdf` (kept unchanged) states that input `X1=40, Y1=40` produces `X2=80, Y2=-10`. The correct result is **`X2=70, Y2=-10`**:

- exact: `0.75*40 + 0.5*40 + 20 = 70`; `-0.5*40 + 0.75*40 - 20 = -10`;
- the original RTL also produced `(70, -10)` on the LED (confirmed by 4-state simulation);
- `80` is exactly what the combinational ALU computes during the `HOLD` at PC=11 (`func` defaults to ADD, `Rd=Rs=0` → `%0 + %0 = 40 + 40 = 80`). The LED latch holds 70, so the report most likely recorded the internal ALU result rather than the LED. (With input `(48,48)` the result is `(80,-8)`.)

Other documentation corrections: `MULI` is `%d = %s * imm` (not `%d = %d * imm`), the opcode field is 3 bits (not 2), and the PC reset in the original was asynchronous (the comment said synchronous).

---

## License

[Unlicense](LICENSE) — public domain, as in the original repository.
