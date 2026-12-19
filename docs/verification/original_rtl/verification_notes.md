# picoMIPS RTL verification notes (real EDA tools)

Date: 2026-12-19 (Asia/Shanghai). Source under test: `picoMIPS_SystemVerilog/`, downloaded from
<https://github.com/XingJiangFelix/picoMIPS_SystemVerilog> (no `.git` metadata in the workspace, so no
commit hash can be quoted). **Nothing under `picoMIPS_SystemVerilog/` was modified.** All generated
artifacts are in `sim/`; downloaded tools are in `tools/`.

Everything below is **actually observed** with the tools unless explicitly marked "inferred" or "model".
The independent Python calculation in `sim/model_expected.py` is a **model** used only to explain
numbers; the RTL simulation is `sim/sim_log.txt` (Icarus Verilog).

---

## 0. TL;DR

| Question | Observed answer |
|---|---|
| Real tools obtained? | **Yes** — Icarus Verilog 13.0, Verilator 5.050, Yosys 0.72 (YoWASP/WASM). |
| Latch inferred for `LED`? | **Yes.** 8-bit level-sensitive latch. Verilator `%Warning-LATCH`; Yosys `Latch inferred for signal \picoMIPS.\LED`; post-synth 8 × `$_DLATCH_P_`. |
| Yosys on unmodified RTL? | `read_verilog -sv` + `hierarchy` succeed; `proc` **aborts with `ERROR: Latch inferred ... from always_comb process ...`**, exit code 1, even with `proc -latches warn`. |
| Synthesis size (analysis copy, see §3) | 634 generic leaf cells, **37 flip-flops** (32 GPR + 5 PC) and **8 LED latches**; no memories after `synth`. |
| Simulation result | 11/11 trials matched the RTL's floor-truncation model; **0 errors**. Handshake, HOLD dwell, wrap-around and LED retention all exercised. |
| LED before first `ADDI`? | **X** (`8'bxxxxxxxx`) in 4-state simulation. |
| `%0` after instruction 0 (`MULI %0,%0,0`)? | **X** (`8'bxxxxxxxx`) in 4-state simulation — the "clear %0" does **not** clear X; `X * 0 = X`. |
| vs ideal real math? | Exact for integer-valued cases (40,40 / 48,48 / 0,0); **up to 1.25 lower** for fractional cases (41,41 / 1,1 / 127,127), and 8-bit wrap for out-of-range results (−140→116, −145→111). Details in §4.6. |

---

## 1. Tools: versions and how they were installed

The machine had no EDA tools in `PATH`, and direct GitHub release downloads were very slow
(~20 KB/s). The working route was the Tsinghua PyPI / MSYS2 mirrors, which were fast.

| Tool | Version string observed | Installation / launch |
|---|---|---|
| **Icarus Verilog** | `Icarus Verilog version 13.0 (stable) (v13_0)` | MSYS2 `mingw-w64-x86_64-iverilog 1~13.0-2` + runtime DLL packages, from `https://mirrors.tuna.tsinghua.edu.cn/msys2/mingw/mingw64/`, extracted with `tar.exe` to `tools/msys/`. Run `tools/msys/mingw64/bin/iverilog.exe` and `vvp.exe` with `tools/msys/mingw64/bin` on `PATH` (so `lib/ivl/ivl.exe` finds `libgcc_s_seh-1.dll`, `libstdc++-6.dll`). |
| **Verilator** | `Verilator 5.050 2026-07-01 rev vUNKNOWN-built20260702` | MSYS2 `mingw-w64-x86_64-verilator 5.050-1` from the same mirror, extracted to `tools/msys/`. `verilator_bin.exe` is run **directly** (the Perl wrapper is not used; Perl is not installed), with `VERILATOR_ROOT=tools/msys/mingw64/share/verilator`. |
| **Yosys** | `Yosys 0.72 (git sha1 fef57373c, Release, Clang /workspace/YoWASP/yosys/wasi-sdk-33.0-x86_64-linux/share/cmake/../..//bin/clang++ 22.1.0)` | `yowasp-yosys 0.72.0.0.post1310` (+ `yowasp-runtime 1.96`, `wasmtime 47.0.1`, `click 8.5.1`, `platformdirs 4.16.0`, `colorama 0.4.6`) wheels from `https://pypi.tuna.tsinghua.edu.cn/simple/`, extracted to `tools/py/`. Launched through `tools/yowasp-yosys.py`. |
| Python (only for model script) | Python 3.12.14 | bundled runtime interpreter. |
| Node | v24.22.3 | used only for HTTP downloads (`fetch`); not an EDA tool. |

Notes on the YoWASP launch workaround (does not change what Yosys computes): `pip install` initially
failed with sandbox `PermissionError` on its temp files, and `tempfile.mkdtemp` directories created
inside the sandbox could not be passed to wasmtime's `preopen_dir`. The wrapper therefore fetches
wheels directly with Node, and monkey-patches `tempfile.mkdtemp` to use a pre-created
`tools/tmp/yowasp_work` directory; the Yosys WASM is then unpacked/cached under `tools/tmp/yowasp_cache`.
The wrapper is needed only to start the tool. `tools/yowasp-yosys.py -V` reproduces the version line.

Icarus compile/run, Verilator lint and both Yosys runs can be reproduced with:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File sim\run_all.ps1
```

A `bleyer.org` Icarus Windows installer was also downloaded as a fallback but was **not** used
(`tools/iverilog-setup.exe`).

---

## 2. Lint

### 2.1 Verilator 5.050 `--lint-only -Wall` — exit 1 (8 warnings)

Command (run from workspace root):

```text
verilator_bin.exe --lint-only -Wall --top-module picoMIPS -IpicoMIPS_SystemVerilog \
    picoMIPS_SystemVerilog/alu.sv decoder.sv pc.sv prog1.sv regs.sv picoMIPS.sv
```

Full log: `sim/verilator_lint_log.txt`. Warning headlines, verbatim:

```text
%Warning-EOFNEWLINE: picoMIPS_SystemVerilog\decoder.sv:68:60: Missing newline at end of file (POSIX 3.206).
%Warning-EOFNEWLINE: picoMIPS_SystemVerilog\pc.sv:19:23: Missing newline at end of file (POSIX 3.206).
%Warning-EOFNEWLINE: picoMIPS_SystemVerilog\regs.sv:23:25: Missing newline at end of file (POSIX 3.206).
%Warning-VARHIDDEN: picoMIPS_SystemVerilog\regs.sv:7:15: Declaration of signal hides declaration in upper scope: 'gpr'
%Warning-UNUSEDSIGNAL: picoMIPS_SystemVerilog\alu.sv:9:21: Bits of signal are not used: 'mulResult'[15,6:0]
%Warning-UNUSEDSIGNAL: picoMIPS_SystemVerilog\prog1.sv:12:17: Signal is not driven, nor used: 'progMem'
%Warning-LATCH: picoMIPS_SystemVerilog\picoMIPS.sv:56:2: Latch inferred for signal 'LED' (not all control paths of combinational always assign a value)
%Warning-SYNCASYNCNET: picoMIPS_SystemVerilog\picoMIPS.sv:3:22: Signal flopped as both synchronous and async: 'SW'
%Error: Exiting due to 8 warning(s)
```

Relevant continuation lines from the log:

```text
%Warning-LATCH: ... : ... Suggest use of always_latch for intentional latches
%Warning-SYNCASYNCNET: ... : ... Location of async usage: picoMIPS.sv:3:22
%Warning-SYNCASYNCNET: ... : ... Location of sync usage:  picoMIPS.sv:3:22
```

What each means (short reading):

- **EOFNEWLINE ×3** — `decoder.sv`, `pc.sv`, `regs.sv` lack a trailing newline. Cosmetic.
- **VARHIDDEN** — the `gpr` array declared in `regs.sv:7` has the same name as the top-level `regs`
  instance `gpr` (`picoMIPS.sv:45`). Legal, but confusing.
- **UNUSEDSIGNAL `mulResult[15,6:0]`** — only `mulResult[14:7]` is read in `alu.sv:36`; the product bits
  `15` and `6:0` are dropped. This is exactly the truncation that causes the fractional differences in §4.6.
- **UNUSEDSIGNAL `progMem`** — `prog1.sv:12` declares `logic [Isize:0] progMem[31:0]` but never drives or
  reads it; the actual program comes from the `case(address)`.
- **LATCH `LED`** — the key finding; confirmed independently by Yosys and simulation.
- **SYNCASYNCNET `SW`** — `SW[9]` is used as an asynchronous reset (`pc.reset`), while `SW[8:0]` are used
  synchronously as data/switch inputs. Not a functional error, but a lint smell.

For completeness, linting the **unused** `counter.sv` by itself (`--top-module counter`; it is not
instantiated by `picoMIPS`, so it is absent from the top-level lint above) gives 3 warnings:
`EOFNEWLINE` (line 20), `UNUSEDPARAM` (`n` is unused, line 2), `UNUSEDSIGNAL` (`count` declared but not
used, line 6). Log: `sim/verilator_lint_counter_log.txt`.

### 2.2 Icarus Verilog 13.0 compile (`-g2012 -Wall`) — exit 0

Command compile log is `sim/iverilog_compile_log.txt`; sources + `sim/tb_picoMIPS.sv`:
`-g2012 -Wall -I picoMIPS_SystemVerilog -o sim/tb_picoMIPS.vvp`. Warnings verbatim:

```text
warning: Some design elements have no explicit time unit and/or
       : time precision. This may cause confusing timing results.
       : Affected design elements are:
       :   -- module alu declared here: picoMIPS_SystemVerilog\alu.sv:3
       :   -- module decoder declared here: picoMIPS_SystemVerilog\decoder.sv:7
       :   -- module pc declared here: picoMIPS_SystemVerilog\pc.sv:2
       :   -- module picoMIPS declared here: picoMIPS_SystemVerilog\picoMIPS.sv:1
       :   -- module prog1 declared here: picoMIPS_SystemVerilog\prog1.sv:7
       :   -- module regs declared here: picoMIPS_SystemVerilog\regs.sv:2
picoMIPS_SystemVerilog\alu.sv:36: sorry: constant selects in always_* processes are not fully supported (the process will be sensitive to all bits in '+mulResult[15:0]').
picoMIPS_SystemVerilog\picoMIPS.sv:58: sorry: constant selects in always_* processes are not fully supported (the process will be sensitive to all bits in 'SW[9:0]').
picoMIPS_SystemVerilog\picoMIPS.sv:59: sorry: constant selects in always_* processes are not fully supported (the process will be sensitive to all bits in 'I[14:0]').
picoMIPS_SystemVerilog\picoMIPS.sv:61: sorry: constant selects in always_* processes are not fully supported (the process will be sensitive to all bits in 'I[14:0]').
picoMIPS_SystemVerilog\picoMIPS.sv:63: sorry: constant selects in always_* processes are not fully supported (the process will be sensitive to all bits in 'I[14:0]').
```

No latch warning comes from Icarus (Icarus accepts the incomplete `always_comb` and keeps the old
`LED` value in the omitted paths, which is what the simulation exercises). The `sorry:` lines are
Icarus's known limitation on constant bit-selects inside `always_*` blocks, not RTL errors.

---

## 3. Synthesis / elaboration (Yosys 0.72, YoWASP build)

Scripts: `sim/yosys_check.ys` (unmodified sources) and `sim/yosys_check_analysis.ys` (analysis copy).
Both run from the workspace root with `scripts/../picoMIPS_SystemVerilog` paths.

### 3.1 Unmodified sources: `proc` aborts on the `always_comb` latch

`read_verilog -sv -I picoMIPS_SystemVerilog ...` and `hierarchy -check -top picoMIPS` both succeed
(top = `picoMIPS`, submodules `alu`, `regs`, `decoder`, `prog1`, `pc` all elaborated). Then `proc`
reports (log `sim/yosys_log.txt`, exit code 1):

```text
9.8. Executing PROC_DLATCH pass (convert process syncs to latches).
ERROR: Latch inferred for signal `\picoMIPS.\LED' from always_comb process `\picoMIPS.$picoMIPS_SystemVerilog/picoMIPS.sv:56$proc$25'.
```

The same error still occurs with `proc -latches warn`; Yosys 0.72 treats a latch from an
`always_comb` process as a hard error. The other signals assigned in the same block are reported as
`No latch inferred ...` (`BranchAddress`, `Wdata`, `alub`). Because `proc` exits, no cell statistics are
produced from the unmodified top by Yosys. This is itself a strong synthesis-level signal: the RTL does
not pass a strict always-combinational check.

### 3.2 Analysis copy (only `always_comb` → `always @*`) for cell counts

To let Yosys finish and quantify the latch, `sim/picoMIPS_analysis.sv` is a copy of `picoMIPS.sv`
with the single textual change `always_comb` → `always @*` and a two-line header comment (hence its
line numbers are +2). All other files are read from the untouched repository. With
`proc -latches warn` Yosys then reports (log `sim/yosys_analysis_log.txt`, exit code 0):

```text
Warning: Latch inferred for signal `\picoMIPS.\LED' from process `\picoMIPS.$sim/picoMIPS_analysis.sv:58$proc$25': $auto$proc_dlatch.cc:691:proc_dlatch$124
```

Then `check` says `Found and reported 0 problems.` after `proc` (and again after `synth`).

**Post-`proc` (pre-synthesis):**

- `picoMIPS` local: 5 cells — **1 `$dlatch`**, 1 `$eq`, 2 `$mux`, 1 `$not`.
- Whole design: 48 cells; 1 `$dlatch`, 1 `$adff`, 3 `$dff`, 1 `$mul`, 2 `$add`, 10 `$eq`, 4 `$logic_not`,
  14 `$mux`, 4 `$not`, 3 `$pmux`, 2 `$memrd`, 1 `$memrd_v2`, 1 `$memwr_v2`, 1 `$meminit`.
- Memories: 3 memories / 1024 memory bits (`regs.gpr`: 32 bits; `prog1`: 2 memories / 992 bits — one is
  the unused `progMem`, the other is the ROM inferred from the `case` statement; interpretation).
- `pc` uses 1 `$adff` (5-bit, async reset); `regs` has 3 `$dff` + 1 memory at this stage.

**The inferred latch cell** (`sim/picoMIPS_postproc.il`, search `cell $dlatch`):

```text
cell $dlatch $priv@1314  # $auto$proc_dlatch.cc:691:proc_dlatch$124
  parameter \EN_POLARITY 1
  parameter \WIDTH 8
  connect \EN $priv@1182  # \EN $sim/picoMIPS_analysis.sv:65$eq$28_Y
  connect \D $priv@1233   # \D $procmux$56_Y
  connect \Q $pub@1163    # \Q \LED
end
```

Interpretation: width 8 (one latch per LED bit), `Q = LED`, enable from the equality against opcode
`3'b010` (ADDI) — analysis line 65 = original `picoMIPS.sv:63` — and `D` from the `result` path. So
`LED` changes only while an ADDI is the current instruction and holds otherwise. This matches §4's
retention observations.

**After `synth -top picoMIPS` (generic mapping, `abc`):**

- **634 cells** total, no memories remain; `check` reports 0 problems.
- Cell mix: `25 $_ANDNOT_`, `90 $_AND_`, `32 $_DFFE_PP_`, `5 $_DFF_PN0_`, **`8 $_DLATCH_P_`**, `74 $_MUX_`,
  `205 $_NAND_`, `9 $_NOR_`, `5 $_NOT_`, `19 $_ORNOT_`, `39 $_OR_`, `36 $_XNOR_`, `87 $_XOR_`.
- **37 flip-flops** = 32 `$_DFFE_PP_` (the four 8-bit GPRs, with enable) + 5 `$_DFF_PN0_` (PC, async reset).
- **8 latches** = one per `LED` bit.
- The ALU alone accounts for 433 cells (it contains the 8×8 signed `$mul`); `regs` 89, `prog1` 58, `pc` 18,
  `decoder` 10, top 26. Gate count is a Yosys generic-gate count, not an FPGA LUT count.

Artifacts: `sim/picoMIPS_postproc.il` (RTLIL), `sim/picoMIPS_synth.v` (gate-level Verilog). The
analysis copy is **not** a fix proposal and was not used for simulation.

---

## 4. Simulation (Icarus Verilog 13.0, 4-state)

### 4.1 Testbench

`sim/tb_picoMIPS.sv` instantiates `picoMIPS` unmodified, with a 10 ns clock (5 ns half period),
`SW[9]` active-low reset, `SW[8]` handshake, `SW[7:0]` data. It drives the human handshake and checks
PC via `dut.PCout`, registers via `dut.gpr.gpr[0..3]`, and the output `LED`. Run:

```text
vvp -n sim/tb_picoMIPS.vvp > sim/sim_log.txt
```

Handshake decoded from `decoder.sv`/`prog1.sv` and confirmed by the trace: `HOLD a` passes when
`SW8 != a` (PC increments), and branches to its target when `SW8 == a`. So the sequence is:

| PC | instruction | SW8 needed to leave / action |
|---|---|---|
| 1 | `HOLD 0` → PC 1 | hold at PC 1 while **SW8=0**; raise SW8=1 with x1 on SW |
| 2 | `INPUT %0` | captures x1 on the next posedge; PC→3 |
| 3 | `HOLD 1` → PC 3 | hold at PC 3 while **SW8=1**; drop SW8=0 after x1 captured |
| 4 | `HOLD 0` → PC 4 | hold at PC 4 while **SW8=0**; raise SW8=1 with y1 on SW |
| 5 | `INPUT %1` | captures y1 on the next posedge; PC→6 |
| 6 | `HOLD 1` → PC 6 | hold at PC 6 while **SW8=1**; drop SW8=0 to compute |
| 7–10 | MULI/MULI/ADD/ADDI | x2 computed; at PC=10 the ADDI updates LED |
| 11 | `HOLD 0` → PC 11 | hold at PC 11 while **SW8=0** (LED must retain x2); raise SW8=1 |
| 12–15 | MULI/MULI/ADD/ADDI | y2 computed; at PC=15 the ADDI updates LED |
| 16 | `HOLD 1` → PC 16 | hold at PC 16 while **SW8=1** (LED retains y2); drop SW8=0 |
| 17 | `HOLD 0` → PC 0 | with SW8=0 branches to 0; 0→1, then PC=1 waits (SW8=0) for the next pair |

The testbench **dwells** at each waiting state for 2–3 extra clock edges with the blocking SW8 value and
asserts that PC does not move (e.g. `PC stayed at 11 for 3 extra clock edge(s) with SW8=0`). All dwell
checks passed.

### 4.2 Power-up / X probes (trial 1, 4-state)

From `sim/sim_log.txt` (time unit in `$time` is ps because of the `1ns/1ps` timescale):

```text
PROBE0 t=1000 (before first clock edge): PCout=00000 LED=xxxxxxxx gpr[0]=xxxxxxxx gpr[1]=xxxxxxxx gpr[2]=xxxxxxxx gpr[3]=xxxxxxxx
PROBE1 t=6000 after first posedge with SW9=0: PCout=00000 LED=xxxxxxxx gpr[0]=xxxxxxxx
PROBE2 t=16000 after reset held: PCout=00000 LED=xxxxxxxx gpr[0]=xxxxxxxx
PROBE3 t=26000 after instruction 0 (MULI %0,%0,0) at PC=0 -> PCout=1: gpr[0]=xxxxxxxx LED=xxxxxxxx (LED not yet driven by an ADDI)
```

- At power-up SW[9]=0 holds PC at 0; `gpr[0..3]` and `LED` are **X**.
- After instruction 0 (`MULI %0,%0,0`) runs, **`gpr[0]` is still X**. The comment's "clear %0" does not
  hold in 4-state simulation: `X * 0 = X`, so `mulResult[14:7]` is X and `%0` is reloaded with X. (This
  is an observation, not an inference.)
- **LED is X until the first `ADDI` at PC=10.** With `SW8` low after reset release, the design sits at
  PC=1 (`HOLD 0`, x1 on SW) with no ADDI executed; the latch is never written, so LED remains X.
  Trial 1 first shows a known LED at PC=11: `0x46` (70).
- No X reaches the displayed results after the first ADDI: all 11 trials report known 0/1 LED and
  `gpr[2]` values, and the TB's `!==` comparisons against the known model pass. (The X in `%0` is removed
  by `INPUT %0`; `%1` is written by `INPUT %1`; `%2`/`%3` are written by the first two MULIs before use.)
- LED is not reset by SW[9] (the reset only drives `pc`). Inferred from RTL; observed retention after
  the wrap and during HOLD dwells (§4.4). If reset is asserted before any ADDI, the 4-state LED stays X.

### 4.3 Results table

Inputs are driven on `SW[7:0]`; negative values are two's-complement bytes (e.g. −128 = `0x80`,
−100 = `0x9C`). "Observed" is from `sim/sim_log.txt`; both `LED` and `gpr[2]` were checked and equal
at readout. LED is 8-bit: shown as **unsigned (signed two's-complement)**. "Ideal" is the real-valued
formula `x2 = 0.75·x1 + 0.5·y1 + 20`, `y2 = −0.5·x1 + 0.75·y1 − 20`. "Δ" = observed signed byte − ideal
wrapped into [−128, 127] (to separate truncation from 8-bit wrap).

| # | x1 | y1 | x2 observed (unsigned / signed) | y2 observed (unsigned / signed) | ideal x2 | ideal y2 | Δ x2 | Δ y2 |
|---:|---:|---:|---|---|---:|---:|---:|---:|
| 1 | 40 | 40 | **70** / 70 (`0x46`) | **246** / −10 (`0xF6`) | 70.00 | −10.00 | 0 | 0 |
| 2 | 48 | 48 | **80** / 80 (`0x50`) | **248** / −8 (`0xF8`) | 80.00 | −8.00 | 0 | 0 |
| 3 | 41 | 41 | **70** / 70 (`0x46`) | **245** / −11 (`0xF5`) | 71.25 | −9.75 | **−1.25** | **−1.25** |
| 4 | 1 | 1 | **20** / 20 (`0x14`) | **235** / −21 (`0xEB`) | 21.25 | −19.75 | **−1.25** | **−1.25** |
| 5 | 127 | 127 | **178** / −78 (`0xB2`) | **11** / 11 (`0x0B`) | 178.75 | 11.75 | **−0.75** | **−0.75** |
| 6 | −128 | −128 | **116** / 116 (`0x74`) | **204** / −52 (`0xCC`) | −140.00 | −52.00 | 0 (wrapped) | 0 |
| 7 | −128 | 127 | **243** / −13 (`0xF3`) | **139** / 139 (`0x8B`) | −12.50 | 139.25 | **−0.50** | **−0.25** |
| 8 | 100 | −100 | **45** / 45 (`0x2D`) | **111** / 111 (`0x6F`) | 45.00 | −145.00 | 0 | 0 (wrapped) |
| 9 | 0 | 0 | **20** / 20 (`0x14`) | **236** / −20 (`0xEC`) | 20.00 | −20.00 | 0 | 0 |
| 10 | 40 | 40 | **70** / 70 (`0x46`) | **246** / −10 (`0xF6`) | 70.00 | −10.00 | 0 | 0 |
| 11 | −128 | 127 | **243** / −13 (`0xF3`) | **139** / 139 (`0x8B`) | −12.50 | 139.25 | **−0.50** | **−0.25** |

- Rows 1–9: SW8 was low when reset was released (normal start, wait at PC=1).
- **Rows 10–11: SW8 was held high through reset release** with x1 already on SW[7:0]. PC runs
  0→1→2→3 without pausing at PC=1 (`HOLD 0` passes because SW8=1); the trace confirms `gpr[0]=x1`
  at PC=3, and both runs produce the same outputs as the normal handshake. Log lines:
  `[high-release] SW8 held high: PC=3 reached, gpr[0]=... (x1=...) sampled without pause at PC=1`.
- `SIMULATION PASS ... Total errors: 0` at the end of `sim/sim_log.txt`. The self-check compares LED and
  `gpr[2]` against the floor-truncation model (see below), not against the ideal formula.

### 4.4 LED retention, HOLD and wrap observations

- At PC=11 (HOLD 0, SW8=0) the testbench dwells 3 extra clock edges with LED = x2, and reads LED after
  the dwell: it still equals x2 (and `gpr[2]`). It then raises SW8=1, moves through 12–15 (MULI/ADD/ADDI)
  and at PC=16 reads LED = y2. So the x2 value on LED survives PC 11→12→…→15 while no ADDI is present
  (it is overwritten only when the PC=15 ADDI executes).
- At PC=16 (HOLD 1, SW8=1) it dwells 2 extra edges with LED = y2; after dropping SW8=0, at PC=17 and
  after the wrap to PC=0→1, LED still equals y2. The trace prints `LED retained <y2> (y2) after wrap`.
- This is exactly schedule-dependent, consistent with a level-sensitive latch: it is not a registered
  output updated at a clock edge.
- Every trial verifies `LED == gpr[2]` at the x2 and y2 readout points and the testbench reports 0 errors.

### 4.5 Why the observed values differ from the ideal formula

The RTL's arithmetic model (derived from `alu.sv`/`prog1.sv`, and confirmed by all 11 trials) is:

- `MULI`: full 16-bit signed product, then `result = mulResult[14:7]`. This is **arithmetic shift right
  by 7 = floor(product / 128)**. The 8-bit immediates are 96 (0.75×128), 64 (0.5×128), −64 (−0.5×128),
  and they are sign-extended to 8 bits as signed operands.
- `ADD`/`ADDI`: 8-bit two's-complement wrap-around.
- So `x2 = floor(96·x1/128) + floor(64·y1/128) + 20` mod 256; `y2 = floor(−64·x1/128) + floor(96·y1/128) − 20` mod 256.
  The Python model in `sim/model_expected.py` reproduces the table exactly (`sim/model_expected.txt`).

Consequences (vs `0.75x + 0.5y + 20` / `−0.5x + 0.75y − 20` as real numbers):

1. **Fractional truncation, always downward.** (41,41), (1,1), (127,127), (−128,127) have fractional
   products; each MULI drops the fractional bits, so x2 is 0.5–1.25 lower and y2 0.25–1.25 lower than
   the ideal real value. Example: (41,41): `floor(30.75)+floor(20.5)+20 = 30+20+20 = 70`, ideal 71.25.
   This is not a simulator mismatch; it is the RTL's defined truncation.
2. **8-bit wrap on out-of-range ideal results.** (−128,−128): ideal x2 = −140, LED = 116 (`0x74`, i.e.
   −140 mod 256). (100,−100): ideal y2 = −145, LED = 111 (`0x6F`). The 8-bit signed LED can only show
   the wrapped byte. The table's Δ is 0 for these after wrapping.
3. **Round-to-nearest is not implemented**; the hardware truncates toward −∞ per product. If the
   report/spec expects exact or correctly-rounded 0.75x/0.5y, rows 3,4,5,7,10,11 are discrepancies to
   disclose (with the causes above).

The high-SW8 rows (10, 11) match the corresponding normal rows exactly, so the handshake bypass does not
change the datapath result.

---

## 5. Artifact index

| Path | Contents |
|---|---|
| `sim/tb_picoMIPS.sv` | Self-checking testbench: handshake driver, HOLD dwell checks, X probes, 9 vectors + 2 high-SW8 runs, model comparison. |
| `sim/sim_log.txt` | Icarus simulation transcript (probes, holds, trials, table, PASS, 0 errors). |
| `sim/iverilog_compile_log.txt` | Icarus `-g2012 -Wall` compile warnings. |
| `sim/verilator_lint_log.txt` | Verilator 5.050 lint warnings for the elaborated design. |
| `sim/verilator_lint_counter_log.txt` | Verilator lint of the unused `counter.sv`. |
| `sim/yosys_check.ys` | Yosys script for unmodified sources; stops at the `always_comb` latch error. |
| `sim/yosys_log.txt` | Clean log of that run (exit 1; exact latch error). |
| `sim/yosys_check_analysis.ys` | Yosys script for the analysis copy (proc/check/stat/synth). |
| `sim/yosys_analysis_log.txt` | Full log: latch warning, stats, RTLIL/synth output, check results. |
| `sim/picoMIPS_analysis.sv` | Analysis-only copy: `always_comb` → `always @*` (2-line header added). Not a proposed fix. |
| `sim/picoMIPS_postproc.il` | Post-`proc` RTLIL; contains the 8-bit `$dlatch` on `LED` with `EN` = ADDI compare. |
| `sim/picoMIPS_synth.v` | Yosys generic-mapped gate-level netlist. |
| `sim/model_expected.py`, `sim/model_expected.txt` | Independent Python arithmetic **model** (not RTL simulation) and its output. |
| `sim/tool_versions.txt` | Captured tool version strings. |
| `sim/run_all.ps1` | Re-runs versions, Icarus compile+sim, Verilator lint, both Yosys scripts (`powershell -ExecutionPolicy Bypass -File sim\run_all.ps1`). |
| `tools/` | Yosys YoWASP wheels + `tools/py`, `tools/yowasp-yosys.py`; MSYS2 packages + `tools/msys`; downloaded Node helper scripts; unused bleyer installer. |

### Scope / caveats

- Verification is RTL-level simulation + synthesis/elaboration + lint only. No timing, no gate-level
  simulation, no post-place-and-route, no physical FPGA test. The 634-cell figure is a Yosys generic
  mapping for the analysis copy, not an FPGA resource report.
- The only RTL change used for Yosys stats is the analysis copy (`always_comb`→`always @*`); Icarus and
  Verilator both ran on the untouched sources. The latch conclusion is from the unmodified sources in
  all three tools.
- Hardware power-up behavior of uninitialized registers/latch (X in simulation) depends on the FPGA's
  initialization; X in 4-state simulation is a simulation observation, not a guaranteed silicon value.
- `progMem` is unused and `counter.sv` is not instantiated by `picoMIPS`; both are dead code for this
  build. `prog1.sv` declares `progMem` 16 bits wide (`[Isize:0]`) although `I` is 15 bits (`Isize`).
- The top-level comment says "10Hz clock"; the testbench uses a 10 ns clock for speed. No timing-dependent
  RTL behavior was observed (the only clocked elements are PC and the GPR write).
