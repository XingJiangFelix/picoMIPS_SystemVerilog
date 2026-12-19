# picoMIPS SystemVerilog — 5-stage pipelined general-purpose CPU

A general-purpose **picoMIPS** CPU implementation for the DE0 board, now organised as a classic **five-stage pipeline (IF → ID → EX → MEM → WB)** with data forwarding, hazard stalls, and a **pipelined multiplier that can accept a new multiply every clock (II = 1)**.

The full instruction set is preserved: `INPUT`, `ADD`, `ADDI`, `MULI`, `HOLD` (15-bit encoding, signed Q9.2 rounded/saturated datapath, `ADDI` doubles as the output instruction). The existing 16-instruction affine-transform demo program (`prog/affine.asm` → `rtl/prog1.sv`) runs on the pipelined core unchanged.

**Current `rtl/` contains only this implementation.** Earlier scalar and streaming-engine variants exist only in git history (see [History](#history)); this document describes the current tree.

---

## Highlights

| Feature | Implementation |
|---|---|
| Pipeline | **IF → ID → EX → MEM → WB**, in-order, 5 clocks latency without stalls |
| ISA | All 5 picoMIPS opcodes / encodings preserved (`INPUT/ADD/ADDI/MULI/HOLD`) |
| Data forwarding | **EX/MEM → EX**, **MEM/WB → EX**, **MEM/WB → ID** (WB bypass); ALU chains run with **0 stalls** |
| Hazard stall | Only a consumer **immediately after `MULI`** waits — **1 bubble**; consumers ≥2 instructions later are fully forwarded |
| Multiplier | Two-stage pipelined, **II = 1** (new `MULI` can enter EX every clock); partial sums via masked shifts/adds, **no `$mul`** |
| Control flow | `HOLD` resolved in **ID** as a conditional branch; self-target polls every 2 clocks, non-self targets supported |
| Verification | Human program 6 vectors + throughput benchmark + RAW/MULI-chain/WB-bypass/HOLD-branch directed tests → **0 errors** |
| Throughput proof | **15 consecutive WB commits in 15 clocks (IPC = 1)**; **14 MULIs issued in 14 consecutive clocks (II = 1, 0 gaps, 0 stalls)** |
| Lint / synthesis | Verilator `-Wall`: **0 warnings / 0 errors** (core + DE0 top); Yosys: core **1147** generic cells / **179** FFs, top **1308** / **219**, **0 latches, 0 `$mul`**, `check` 0 problems |

Full architecture, forwarding/hazard tables, multiplier derivation, per-test evidence and limitations: [`docs/CPU5.md`](docs/CPU5.md).

---

## Repository layout

```
rtl/
  picoMIPS5.sv          5-stage pipelined CPU core (IF/ID/EX/MEM/WB, forwarding, mul stage 1/2)
  picoMIPS5_4test.sv    DE0 top: reset_sync + sync_inputs + prog1 ROM + core
  opcodes.sv            opcode macros, DATA_W=11, FRAC_B=2
  alu.sv                11-bit saturating adder (ADD/ADDI)
  decoder.sv            instruction decoder (reused from the scalar design)
  prog1.sv              16-instruction demo ROM (generated from prog/affine.asm)
  reset_sync.sv         async-assert / sync-deassert reset bridge
  sync_inputs.sv        SW two-flop synchronizers + SW8 debounce
prog/
  affine.asm            single source of the demo program (labels, Q0.7 coeffs)
  affine.hex            generated hex image (16 words)
tools/
  asm.py                mini assembler: --selftest / --check / --sv / --hex
tb/
  tb_picoMIPS5.sv       self-checking pipeline testbench (human program + directed tests)
  golden_model.py       exhaustive 65,536-pair golden rounding/saturation statistics
sim/
  run_cpu5_verification.ps1  one-command reproduction (asm + TB + golden + lint + Yosys)
  yosys_cpu5_core.ys, yosys_cpu5_top.ys
docs/
  CPU5.md               current design documentation
  logs/cpu5_*           raw logs from the latest run
  REVIEW.md, ALT_REVIEW.md   historical review of the original upstream RTL (archive)
  verification/original_rtl/ historical baseline evidence for upstream main (archive)
6234Report_xj.pdf       original course report (unchanged)
LICENSE, .gitignore
```

---

## Microarchitecture in brief

```
IF: pc + external ROM ─► IF/ID ─► ID: decode, reg read (WB→ID bypass), HOLD branch, hazard detect
                                    │
                                    ▼
EX: operand forwarding (EX/MEM, MEM/WB), saturating ALU, INPUT select, multiplier stage 1 (partial sums)
                                    │
                                    ▼
MEM: pass ALU/INPUT result, or multiplier stage 2 (add partials, round half-up, saturate)
                                    │
                                    ▼
WB: write regfile, update LED if led_we; result is also the newest forwarding source
```

- **ID** reuses `rtl/decoder.sv`; register file is 4×11-bit signed Q9.2 with two read ports (ID) and one write port (WB, independent write address).
- **EX** forwards the newest producer into both source operands. Priority: EX/MEM > MEM/WB > ID value. `ADD` reads both Rs and Rd through the same forwarding network; `ADDI`/`MULI` use Rs + immediate.
- **MULI hazard**: the result is final at the end of MEM, so an instruction in ID that reads the MULI destination while the MULI is in EX is held one cycle (`stall`), a bubble is injected into EX, and the consumer then receives the result from MEM/WB. Back-to-back independent MULIs are never stalled.
- **Multiplier, II=1**: the signed Q0.7 coefficient is expanded as `sum_{i=0..6} b_i·2^i − b_7·128`; EX computes two 19-bit partial sums from the low and high nibbles using masked shifts/adds, MEM adds them, rounds `(prod+64)>>>7` and saturates to 11-bit Q9.2. No `*` operator is used.
- **HOLD**: resolved in ID. Taken (`hold_pol == sw8`) redirects `PC` to the low `Psize` bits of the instruction, flushes IF/ID and bubbles EX. With a self-target, the instruction is re-fetched and re-evaluated every 2 clocks. Not-taken HOLD is a no-op bubble.
- **INPUT** samples synchronized `sw_data` when it is in ID, converts to signed Q9.2 (`<<< 2`), and carries it to WB.
- **ADDI = OUT**: `led_we` only for ADDI; LED updates at WB with `sat8((raw+2)>>>2)` (round half-up, int8 saturation) — identical rounded/saturated arithmetic to the earlier designs.

Latency: IF→WB = 5 clocks without stalls. Throughput: 1 instruction/clock for independent instruction streams; MULI issue rate 1/clock.

---

## ISA and demo program

Instruction format: `[14:12] opcode`, `[11:10] Rd`, `[9:8] Rs`, `[7:0] imm8`.

| Opcode | Mnemonic | Semantics |
|---|---|---|
| `000` | `INPUT Rd` | `Rd ← sw_data` (signed 8-bit → Q9.2, sampled at ID) |
| `001` | `ADD Rd, Rs` | `Rd ← sat(Rd + Rs)` |
| `010` | `ADDI Rd, Rs, imm8` | `Rd ← sat(Rs + imm8)`; also **OUT**: commits `sat8((Rd+2)>>>2)` to `LED` at WB |
| `011` | `MULI Rd, Rs, imm8` | `Rd ← sat(round(Rs × imm8 / 128))`; `imm8` is signed Q0.7 coefficient (`0x60`=0.75, `0x40`=0.5, `0xC0`=−0.5) |
| `100` | `HOLD a, target` | `imm8={a,2'b00,target[4:0]}`; while `a == sw8` redirect to `target` (hold/branch), else fall through |
| `101`–`111` | reserved | NOP |

The 16-word program in `rtl/prog1.sv` (from `prog/affine.asm`) computes `x2 = 0.75·x1 + 0.5·y1 + 20`, `y2 = −0.5·x1 + 0.75·y1 − 20`:

| Addr | Label | Instruction | Purpose |
|---:|---|---|---|
| 0 | `WAIT_X` | `HOLD 0, WAIT_X` | wait for SW8=1 |
| 1 | `LOAD_X` | `INPUT %0` | capture x1 |
| 2 | `RELEASE_X` | `HOLD 1, RELEASE_X` | wait for SW8=0 |
| 3 | `WAIT_Y` | `HOLD 0, WAIT_Y` | wait for SW8=1 |
| 4 | `LOAD_Y` | `INPUT %1` | capture y1 |
| 5 | `RELEASE_Y` | `HOLD 1, RELEASE_Y` | wait for SW8=0 → compute x2 |
| 6 | `COMPUTE_X` | `MULI %2,%0,0.75` | x term |
| 7 | `X_TERM` | `MULI %3,%1,0.5` | y term |
| 8 | `ADD_X` | `ADD %2,%3` | sum |
| 9 | `OUTPUT_X` | `ADDI %2,%2,20` | LED ← x2 |
| 10 | `SHOW_X` | `HOLD 0, SHOW_X` | hold x2; wait SW8=1 |
| 11 | `COMPUTE_Y` | `MULI %2,%0,-0.5` | x term |
| 12 | `Y_TERM` | `MULI %3,%1,0.75` | y term |
| 13 | `ADD_Y` | `ADD %2,%3` | sum |
| 14 | `OUTPUT_Y` | `ADDI %2,%2,-20` | LED ← y2 |
| 15 | `SHOW_Y` | `HOLD 1, SHOW_Y` | hold y2; wait SW8=0 → PC wraps 15→0 |

Hex image (`prog/affine.hex`): `4000 0000 4082 4003 0400 4085 3860 3D40 1B00 2A14 400A 38C0 3D60 1B00 2AEC 408F`.

### Assembler and generated artifacts

`prog/affine.asm` is the single source of truth; `rtl/prog1.sv` and `prog/affine.hex` are generated:

```powershell
python tools/asm.py prog/affine.asm --sv rtl/prog1.sv --hex prog/affine.hex
python tools/asm.py --check --sv rtl/prog1.sv --hex prog/affine.hex prog/affine.asm
python tools/asm.py --selftest
```

`--check` is run by the verification script; do not hand-edit `rtl/prog1.sv` or `prog/affine.hex`.

---

## DE0 board usage

`rtl/picoMIPS5_4test.sv` keeps the original DE0 pin semantics:

| DE0 | Port | Function |
|---|---|---|
| 50 MHz | `fastclk` | full pipeline clock (no 10 Hz tick; HOLD + human input pace the demo) |
| SW[9] | `SW_RESET_N` | active-low reset (sync release) |
| SW[8] | `SW_HANDSHAKE` | synchronized + debounced (~10.5 ms) handshake, compared by HOLD |
| SW[7:0] | `SW_DATA` | synchronized signed data switches, sampled by INPUT in ID |
| LED[7:0] | `LED` | registered result; updates when ADDI (OUTPUT_X/Y) commits to WB |

Operation: SW9 high to run; set SW_DATA=x1 and raise SW8 → capture x1; lower SW8; set SW_DATA=y1 and raise SW8 → capture y1; lower SW8 → x2 is computed and held at `SHOW_X`; raise SW8 → y2 computed and held at `SHOW_Y`; lower SW8 → PC wraps to 0 for the next pair. The compute sections run at 50 MHz; only the human handshake is slow.

---

## Verification (actually run)

Reproduce from the repository root:

```powershell
powershell -ExecutionPolicy Bypass -File sim/run_cpu5_verification.ps1
```

The script runs assembler self-test/check, the Icarus testbench, the golden model, Verilator lint and Yosys synthesis; logs are written to [`docs/logs/cpu5_*`](docs/logs/).

### Testbench `tb/tb_picoMIPS5.sv`

- **A. Existing human program** (`prog/affine.hex`, 16 instructions): `(40,40)`, `(41,41)`, `(127,127)`, `(−128,−128)`, `(−127,−105)`, `(48,48)` with SW8 high at reset release. Checks LED, raw Q2 GPR values, HOLD hold behavior, PC 15→0 wrap, and MULI-use stalls/forwarding — **all PASS**.
- **B. Throughput benchmark**: `ADDI %0,%0,40` + 14 independent back-to-back MULIs + self HOLD. Measured **15 WB commits in 15 consecutive clocks (IPC=1)**, **14 MULIs issued in 14 consecutive clocks (II=1, 0 gaps)**, `stall_count=0`, every result checked (including ±20 raw Q2 results).
- **C. RAW hazard program**: `ADDI → MULI → ADD → MULI → ADDI → HOLD`. Exactly **2 stalls** (MULI→ADD, MULI→ADDI); results `160, 120, 240, 120, 200`; LED=50.
- **D. Dependent MULI chain**: `ADDI → MULI → MULI → ADDI`. **2 stalls**, forwarding into the multiplier input; results `160, 120, 60, 60`; LED=15.
- **E. WB→ID bypass**: three ADDIs then `ADD %1,%0`; **0 stalls**, `gpr0=20` (value written 3 instructions earlier), `gpr1=28`, LED=2.
- **F. Non-self HOLD branch**: `HOLD 0,2` at PC0 skips PC1 and continues at PC2. Only target PC2 commits (`rd0=28`); skipped PC1's `gpr1` stays 0; LED=7.

Result: `PICO-MIPS5 SIMULATION PASS: all human-program trials and directed pipeline tests, 0 errors.`

### Golden model (`tb/golden_model.py`)

Exhaustive 65,536-pair reference for the rounded/saturated arithmetic: in-range output max error **0.50 LSB**, mean **0.250 LSB**; 7,670 output values saturate correctly (3,848 x2 at +127, 3,822 y2 at −128; 11.70% of pairs have one output clamped). Log: [`docs/logs/cpu5_golden_model.txt`](docs/logs/cpu5_golden_model.txt).

### Lint and synthesis

| Check | Result |
|---|---|
| Verilator 5.050 `--lint-only -Wall` core `picoMIPS5` | **0 warnings / 0 errors** |
| Verilator 5.050 `--lint-only -Wall` top `picoMIPS5_4test` | **0 warnings / 0 errors** |
| Yosys 0.72 core `picoMIPS5` | **1147** generic cells / **179** FFs; `$mul=0`, latches 0, `check` 0 problems |
| Yosys 0.72 top `picoMIPS5_4test` | **1308** generic cells / **219** FFs; `$mul=0`, latches 0, `check` 0 problems |

These are Yosys generic-gate statistics, not Quartus LE/Fmax. Quartus/TimeQuest is not available in this environment, so Fmax, post-place-and-route simulation and board bring-up are **not** verified here. See [`docs/CPU5.md`](docs/CPU5.md) §4 for the full list of limitations.

---

## History

This repository started from the course project upstream at commit `262493c`. It was then reviewed/hardened as a scalar microcoded core (`dfbc700`, `d86ca2f`, `0e7c671`), followed by a dedicated streaming affine engine (`f13cc24`) and the general-purpose 5-stage pipelined CPU (`bcd2c10`). In the latest cleanup the working tree keeps **only the 5-stage pipelined CPU in `rtl/`**; the scalar and streaming implementations remain accessible in git history. The historical review reports in [`docs/REVIEW.md`](docs/REVIEW.md) and [`docs/ALT_REVIEW.md`](docs/ALT_REVIEW.md) and the upstream baseline archive in [`docs/verification/original_rtl/`](docs/verification/original_rtl/) are kept for provenance and may reference files that no longer exist in the current tree.

The original course report (`6234Report_xj.pdf`) is unchanged. Its `X2=80` for input `(40,40)` is an erratum: the actual value is `(70, −10)`; the report's other arithmetic and the later fixed-point rounding behavior are documented in `docs/CPU5.md` and covered by the tests above.

## License

See [`LICENSE`](LICENSE).
