# 验证报告：优化版 picoMIPS（Q9.2、单时钟 CE、移位加乘法）

> 本文件记录**标量 picoMIPS 核（参考/legacy 实现）** 的实测结果。另有两套新数据通路：面向"每拍一个结果"的流式仿射流水线见 [`PIPELINE.md`](PIPELINE.md)，保留通用 ISA 的五级流水 CPU（IF/ID/EX/MEM/WB + 转发/停顿 + II=1 乘法）见 [`CPU5.md`](CPU5.md)；三者共享同一舍入/饱和数学语义，标量核保持原样并作为参考实现继续通过全部回归。
>
> 在首轮优化（Q9.2、单时钟 CE、移位加乘法、去锁存/复位/去抖）之上，程序部分进一步从 17 条压缩为 **16 条、4 位 PC**（§2.4），并补齐了程序工具链与逐指令验证：`prog/affine.asm` → `tools/asm.py` → `rtl/prog1.sv` / `prog/affine.hex`，`tb/iss.py` 按生成 ROM 解码并逐条比对 RTL `TRACE`（§2.5）；`ADDI = OUT` 的约定在 decoder/README 中明确并以 `led_we` 命名（§2.6）。原始 `main` @ `262493c` 的基线验证记录（锁存器、floor 误差、回绕、X 态等）完整归档在 [`verification/original_rtl/`](verification/original_rtl/)，原始审查见 [`REVIEW.md`](REVIEW.md) 与 [`ALT_REVIEW.md`](ALT_REVIEW.md)。
> 所有结果均由本机实际运行开源 EDA 工具得到；原始日志在 [`logs/`](logs/)，一键复现脚本为 [`../sim/run_verification.ps1`](../sim/run_verification.ps1)。**没有运行 Quartus / ModelSim**（本机没有），因此原报告的 126 LE 与 Fmax 未重新测量，见 §6。

---

## 1. 工具与环境

| 工具 | 版本 | 获取方式 |
|---|---|---|
| Icarus Verilog | 13.0 (stable) | MSYS2 `mingw-w64-x86_64-iverilog` 包（清华镜像），解压到工作区 `../tools/msys/` |
| Verilator | 5.050 | MSYS2 `mingw-w64-x86_64-verilator` 包（同上） |
| Yosys | 0.72（YoWASP/WASM） | PyPI 清华镜像 `yowasp-yosys` + `wasmtime`，装到 `../tools/py/` |
| Python | 3.12.14 | 黄金模型 `tb/golden_model.py`、汇编器 `tools/asm.py`、逐指令 ISS `tb/iss.py`（均只用标准库，无第三方依赖） |

> 工具放在仓库之外的工作区 `../tools/`（约 470 MB，未提交）。在装有 `iverilog`、`vvp`、`verilator`、`yosys`、`python` 的普通环境里，脚本可直接运行；仓库不包含二进制工具。

---

## 2. 仿真结果（Icarus Verilog 13.0，4 态，真实 RTL）

### 2.1 核心自检 `tb/tb_picoMIPS.sv`：**24 trials, 0 errors**

直接实例化 `picoMIPS`（`ce=1`，已调理的 `sw8/sw_data`）。每个 trial 走完整握手（SW8 上升采 x1 → 下降 → 上升采 y1 → 下降算 x2 并停在 PC10 → 上升算 y2 停在 PC15 → 下降回 PC0），检查 LED、内部 GPR 原始 Q2 值、HOLD 期间 PC/LED 保持、回绕后 LED 保持、乘法器 busy 清零。

覆盖场景：

- 精确值：`(40,40)`、`(48,48)`、`(0,0)`、`(85,85)`、`(86,86)`
- 小数舍入：`(41,41)`、`(1,1)`、`(10,20)`、`(20,10)`、`(3,5)`、`(7,9)`、`(-1,-1)`
- 溢出饱和：`(127,127)`、`(100,100)`、`(127,-128)`、`(-128,127)`、`(-128,-128)`、`(100,-100)`、`(-100,100)`
- 旧 RTL 的 floor 边界翻转：`(-127,-105)`、`(-126,-107)`
- 复位释放时 SW8 已为高：`(40,40)`、`(-128,127)`
- **乘法进行中复位**：在第二个 MULI 的 busy 期间拉低 `reset_n`，验证 PC=0、LED=0、busy=0、GPR 全 0，随后完整跑 `(41,41)` 恢复正确

关键向量新旧对比（完整表见 `docs/logs/golden_model.txt` 与 `docs/logs/sim_core.log`）：

| x1 | y1 | 精确值 (x2, y2) | 旧 RTL（floor + 回绕） | **新 RTL（Q9.2 舍入 + 饱和）** |
|---:|---:|---|---|---|
| 40 | 40 | (70.00, −10.00) | (70, −10) | **(70, −10)** |
| 41 | 41 | (71.25, −9.75) | (70, −11) | **(71, −10)** |
| 1 | 1 | (21.25, −19.75) | (20, −21) | **(21, −20)** |
| 10 | 20 | (37.50, −10.00) | (37, −10) | **(38, −10)** |
| 20 | 10 | (40.00, −22.50) | (40, −23) | **(40, −22)** |
| 127 | 127 | (178.75, 11.75) | (−78, 11) | **(127, 12)** 饱和 |
| 100 | 100 | (145.00, 5.00) | (−111, 5) | **(127, 5)** 饱和 |
| 127 | −128 | (51.25, −179.50) | (51, 76) | **(51, −128)** 饱和 |
| −128 | 127 | (−12.50, 139.25) | (−13, −117) | **(−12, 127)** 饱和 |
| −128 | −128 | (−140.00, −52.00) | (116, −52) | **(−128, −52)** 饱和 |
| 100 | −100 | (45.00, −145.00) | (45, 111) | **(45, −128)** 饱和 |
| −127 | −105 | (−127.75, −35.25) | **(127**, −36) 符号翻转 | **(−128, −35)** 正确舍入/饱和 |
| −126 | −107 | (−128.00, −37.25) | **(127**, −38) 符号翻转 | **(−128, −37)** |

`docs/logs/sim_core.log` 末尾：`SIMULATION PASS: 24 trials, 0 errors (rounded+saturated Q9.2 model).`

该 TB 同时输出逐提交 `TRACE` / `TRACE_RESET` 行（`pc / op / rd / we / wdata / led_we / led / sw8 / data`），由 [`tb/iss.py`](iss.py) 独立复核，结果见 §2.5。

### 2.2 板级顶层自检 `tb/tb_picoMIPS4test.sv`：**6 trials + 毛刺测试, 0 errors**

实例化 `picoMIPS4test`，走**完整真实路径**：`reset_sync` → `sync_inputs`（2-FF 同步 + 去抖）→ `tick_gen` → 核心 → LED。为缩短仿真，参数缩小为 `TICK_DIV=8`、`DEBOUNCE_LOG2=3`（结构/连线与综合默认值 5,000,000 / 19 完全一致）。

- **毛刺测试**：SW8 高电平仅持续 4 个快时钟（< 8 拍去抖窗口）后拉低 → 60 拍后 PC 仍为 0、内部 `sw8` 仍为 0。`GLITCH TEST PASS: 4-clock SW8 pulse ignored`。
- **正常 trial**：`(40,40)`、`(41,41)`、`(127,127)`、`(−128,−128)` 全部通过，包含 x2/y2 的 LED 保持检查。
- **复位释放时 SW8 已为高**：`(48,48)`、`(−128,127)` 通过（去抖完成后在 PC0 正确放行并采样 x1）。
- 日志：`docs/logs/sim_top.log`；末尾 `TOP-LEVEL SIMULATION PASS: 6 trials, 0 errors.`

### 2.3 黄金模型穷举 `tb/golden_model.py`（65,536 组有符号输入）

```
input pairs                              : 65536
in-range output values checked           : 123402 / 131072 (rest saturate)
new RTL max |error|, in-range outputs    : 0.50 LSB (spec <= 0.5)
new RTL mean |error|, in-range outputs   : 0.250 LSB
new RTL rounding-error histogram (LSB)   : -0.25:30839, +0.00:30883, +0.25:30840, +0.50:30840
old RTL max |error|, in-range outputs    : 255.00 LSB
old RTL mean |error|, in-range outputs   : 0.713 LSB
old RTL sign flips (exact<0 -> RTL>0)    : 43 in-range outputs
pairs where old RTL != new RTL           : 61870 (94.4%)
exact x2 outside int8 -> clamped to 127  : 3848 (5.87%)
exact y2 outside int8 -> clamped to -128 : 3822 (5.83%)
at least one output clamped              : 7670 (11.70%)
non-negative x,y in [0,127]: exact x2>127 -> clamped to 127: 3640/16384 (22.2%)
```

- 范围内输出误差 ∈ {−0.25, 0, +0.25, +0.50} LSB，均值 0.250，最大 0.50（旧的 floor 偏差最大 1.25 且 43 个范围内输出翻成 +127）。
- 全部 7,670 个真值越界的输入对都钳位到正确符号的边界（模型断言校验），不再有符号翻转。
- 与旧 RTL 相比，94.4% 的输入对输出发生了变化（主要是舍入/饱和修正）。

### 2.4 程序压缩：16 条指令 / 4 位 PC（方案 A）

在首轮优化之后，程序再做了一次纯程序/PC 位宽层面的压缩：

- 删除原 PC16 的 `HOLD a=0 -> 0` 重启指令；最后一个 `HOLD a=1 -> 15` 等待 SW8 拉低，放行时 `pc_inc=1`，**4 位 PC 从 15 自然回绕到 0**；
- `picoMIPS`/`pc`/`prog1` 的 `Psize` 由 5 改为 4；HOLD 目标 0/2/3/5/10/15 都在 4 位内；指令编码、寄存器行为、LED 结果和按键操作顺序完全不变；
- 16 条指令恰好用满 4 位 PC 的 16 个地址，`prog1` 的 `case` 覆盖全部 16 个地址，`default` 仅作防御。

**实测结果**（同一套 TB 未改动，全部通过）：

| 指标 | 首轮优化（17 条，5 位 PC） | 方案 A 后（16 条，4 位 PC） | **最终（+写总线门控/`led_we` 命名）** |
|---|---:|---:|---:|
| 指令条数 / PC 位宽 | 17 / 5 | 16 / 4 | **16 / 4** |
| ROM 地址利用率 | 17/32 | 16/16 | **16/16** |
| 每对数据执行的指令提交拍数（不含 HOLD 停留等待） | 17 拍 | 16 拍 | **16 拍**（每对省 1 拍 ≈ 100 ms） |
| 核心 `picoMIPS` 通用门 | 726 | 709 | **707** |
| 其中 `prog1` ROM | 58 | 45 | **45** |
| 其中 `pc` | 18 | 14 | **14** |
| 核心触发器 | 106 | 105 | **105** |
| 顶层 `picoMIPS4test` 通用门 | 927 | 910 | **908** |
| 核心 TB / 顶层 TB / Verilator | 24 / 6 PASS / 0 warnings | 24 / 6 PASS / 0 warnings | **24 / 6 PASS（TB 逻辑未改）/ 0 warnings** |

说明：每对数据 16 拍是纯指令节拍数（不含人按键/思考时间）；x2 在 y1 释放后第 5 拍显示、y2 再 5 拍，与压缩前相同——省下的是末尾重启的 1 拍（旧流程在 PC15 放行后还要经过 PC16 再回 PC0，新流程 PC15 放行后直接回绕到 PC0）。方案 A 本身省 17 个通用门（726→709）；随后把 `reg_wdata` 改为仅在 `reg_we=1` 时驱动（HOLD/不写寄存器时写总线保持 0，避免无意义翻转），并把 decoder 的 ADDI 输出选通重命名为 `led_we`，再省 2 个门（709→707），行为完全不变。Yosys 日志见 `docs/logs/yosys_core.log`、`yosys_top.log`；当前顶层触发器为 **168**（核心 105 + `tick_gen` 23 + `sync_inputs` 38 + `reset_sync` 2）。

### 2.5 程序工具链与逐指令 ISS 验证（方案 C）

**汇编器 `tools/asm.py` + 源文件 `prog/affine.asm`**

- `rtl/prog1.sv` 与 `prog/affine.hex` 现在都是**生成物**，唯一真源是 `prog/affine.asm`；手改机器码/重排地址成为过去式。所有指令带 label（`WAIT_X`/`LOAD_X`/`RELEASE_X`/`WAIT_Y`/`LOAD_Y`/`RELEASE_Y`/`COMPUTE_X`/`X_TERM`/`ADD_X`/`OUTPUT_X`/`SHOW_X`/`COMPUTE_Y`/`Y_TERM`/`ADD_Y`/`OUTPUT_Y`/`SHOW_Y`），HOLD 目标全部用符号引用。
- 支持 label（可单独成行或与指令同行）、`.word` 原始 15 位字、`INPUT/ADD/ADDI/MULI/HOLD`、`%0..%3`/`r0..r3`、十六进制/二进制/十进制、Q0.7 小数系数（`0.75`/`0.5`/`-0.5`）或原始 `0xNN`；拒绝未定义/重复 label、未知助记符、非法寄存器、越界立即数、超过 16 条、HOLD 目标超出 4 位 PC。
- 生成了 16 个命名 `localparam`（`I_WAIT_X`…`I_SHOW_Y`）和地址 `case`；`prog/affine.hex` 为同样 16 个 15 位字（一行一个）。
- 验证脚本运行 `--selftest`（含 `.word`、前/后向 label、负数立即数、错误用例）与 `--check`（生成物必须与源一致，否则回归失败）。

实测输出（`docs/logs/asm_selftest.txt`、`asm_check.txt`）：

```
ASM SELFTEST PASS: selftest words match; affine.asm assembles to 16 words; error cases rejected.
ASM CHECK OK: rtl\prog1.sv matches prog/affine.asm
ASM CHECK OK: prog\affine.hex matches prog/affine.asm
ASM CHECK PASS: 16 words, 16 addresses, pc_bits=4
```

**逐指令 ISS `tb/iss.py`**

- ISS 直接解析**生成的 `rtl/prog1.sv`**（`localparam` 字 + `case` 地址表）得到 ROM，而不是读汇编源；因此生成 ROM 时任何 opcode/Rd/Rs/imm/target 抄错都会被抓到。可选 `--hex prog/affine.hex` 同时逐字核对 hex 与 SV ROM 一致。
- `tb/tb_picoMIPS.sv` 在每个提交拍捕捉提交前的 `PC/opcode/Rd/we/wdata/led_we/sw8/data`，并在下降沿（状态与 LED 稳定后）打印 `TRACE`；复位打印 `TRACE_RESET`。ISS 只看 ROM + 观测到的 `sw8/data` 独立推导期望值，逐条比较：`PC`、`opcode`、`Rd`、`we`、`wdata`、`led_we`、提交后的 `LED`；HOLD 方向由 `sw8` 判断，INPUT 写回由原始 8 位 `data` 推导。遇到不一致立即报出 trace 行号、commit 序号、PC、字段名、RTL/ISS 值与反汇编。
- 实测：`ISS PASS: matched 582 RTL commits across 78 reset(s); op histogram: INPUT=50, ADD=48, ADDI=48, MULI=97, HOLD=339`（`docs/logs/iss_check.txt`）。582 次提交覆盖 24 个 trial 的全部指令（含重复停留在 HOLD 的拍、乘法完成后提交、两次复位中途恢复）。
- **负向测试**（负向验证检查器本身有效）：把 `rtl/prog1.sv` 中 `I_OUTPUT_X` 的立即数由 20（`0x14`）改成 21（`0x15`）后重跑 ISS，立刻在第一次 x2 输出处报错并定位到 PC=9：
  ```
  ISS ERROR: trace line 20 (commit #11, ISS PC 9): wdata mismatch: RTL=280, ISS=284 [ADDI %2, %2, 21]
  ISS ERROR: trace line 20 (commit #11, ISS PC 9): led mismatch: RTL=70, ISS=71 [ADDI %2, %2, 21]
  ...
  ISS FAIL: 204 mismatch(es) over 582 commits (showing first 20)
  negative-test exit code: 1 (expected 1)
  ```
  完整记录在 `docs/logs/iss_negative_test.txt`；说明程序编码/目标地址写错时能直接定位到指令与 PC。

### 2.6 `ADDI = OUT` 约定与 `led_we` 命名

核心没有独立的 `OUT` 指令：`ADDI` 兼任输出指令。decoder 仅在 `OP_ADDI` 时置 `led_we=1`（原 `is_addi`，已改名以明确语义），核心在该指令提交时把 `sat8(round(result))` 写入 LED 寄存器。程序因此把每个输出的最后一步写成 `ADDI`（`OUTPUT_X: ADDI %2,%2,20`、`OUTPUT_Y: ADDI %2,%2,-20`）。该约定已写入 `README.md` 的 "Output convention"、`rtl/decoder.sv` 头注释和 `rtl/picoMIPS.sv` 的 LED 段；`tb/iss.py` 每次提交都比对 `led_we` 与 `led`，`prog/affine.asm` 中也有注释提醒"中间插入 ADDI 会刷新 LED / 最后一步换成 ADD 不会更新 LED"。没有新增 `OUT` 指令（那会使 16→18 条并增加 decoder/验证改动）；这是有意的低风险取舍。

---

## 3. Lint（Verilator 5.050 `--lint-only -Wall`）

对 `picoMIPS4test` 全层次（11 个 RTL 文件）运行：**0 warnings / 0 errors**（`docs/logs/verilator_lint.txt`）。

对比优化前（`docs/verification/original_rtl/verilator_lint_log.txt`）：8 条告警，其中 `LATCH LED`、`SYNCASYNCNET SW`、`UNUSEDSIGNAL progMem`、`UNUSEDSIGNAL mulResult`、`VARHIDDEN gpr`、`EOFNEWLINE ×3`。新设计全部消除：
- `LED` 改为 `always_ff` 寄存器 → 无 LATCH；
- 顶层端口拆为 `SW_DATA[7:0] / SW_HANDSHAKE / SW_RESET_N`，各自路径清晰 → 无 SYNCASYNCNET；
- 无未用数组/位段；
- 寄存器堆内部数组改名 `regfile`，实例名 `u_regs` → 无 VARHIDDEN；
- 所有文件末尾有换行。

Icarus `-g2012 -Wall` 编译：**exit 0、无 error**。仅有 Icarus 自身实现限制的提示（`sorry: constant selects in always_*`，来自 `alu.sv`、`mul_unit.sv` 的位选；以及 RTL 未写 `` `timescale`` 的提示），不影响仿真结果（`docs/logs/iverilog_core_compile.txt`、`iverilog_top_compile.txt`）。

---

## 4. 综合（Yosys 0.72，`synth -top ...`，通用门级统计）

> 说明：Yosys 通用门计数不是 Cyclone III 的 LE 数，只用于对比结构与确认无锁存器/无组合乘法器。原始设计用 `sim/picoMIPS_analysis.sv` 把 `always_comb` 改成 `always @*` 才绕过 Yosys 的 latch 硬错误；新设计直接 `read_verilog -sv; hierarchy; proc; check; synth` 通过。

| 指标 | 原始 RTL（核心，analysis copy） | **优化版核心 `picoMIPS`** | 优化版顶层 `picoMIPS4test`（默认分频/去抖） |
|---|---|---|---|
| 通用门 cell 总数 | 634 | **707** | **908** |
| 其中 `prog1` / `pc` 子模块 | 58 / 18 | **45 / 14** | 45 / 14 |
| `$mul` / 组合乘法器 | 1 个 `$mul`（ALU 内） | **0** | **0** |
| ALU 子模块 cells | 433 | **73**（饱和加法器） | 73 |
| 乘法器子模块 | —（在 ALU 内） | **322**（8 拍移位加 + 寄存器） | 322 |
| `$_DLATCH_*` 锁存器 | **8**（LED） | **0** | **0** |
| 触发器总数 | 37（32 GPR + 5 PC） | **105**（见下） | **168**（含 tick/去抖/复位同步） |
| `check` 结果 | — | 0 problems | 0 problems |
| ABC 警告 | — | 仅 "network is combinational" 噪声，无设计告警 | 同左 |

优化版核心的 105 个触发器构成：GPR 4×11 = 44、LED 8、PC 4、`mul_unit` 49（acc 18 + mcand 18 + mplier 8 + cnt 3 + sign 1 + busy 1）。顶层额外 63 个触发器来自 `tick_gen`（23 位计数）、`sync_inputs`（2×9 同步 + 19 位去抖 + 1 状态）、`reset_sync`（2 位）。

**如何解读**：
- 组合乘法器消失、ALU 从 433→73 cells，单周期关键路径从"取指→译码→8×8 乘法→写回"缩短为"取指→译码→11 位饱和加→写回"；乘法改为 8 个快时钟周期（50 MHz 下 160 ns，相比 10 Hz 节拍 100 ms 可忽略）。
- 通用门总数与触发器数增加（707 vs 634，105 vs 37），主要来自：更宽的 11 位数据通路（+12 FF）、Q9.2 所需的 11 位加法与饱和比较、移位加寄存器（49 FF）以及为消除门控/异步问题新增的同步/去抖/复位逻辑；16 条程序/4 位 PC 的压缩省回 17 个通用门与 1 个触发器，写总线门控/`led_we` 重命名再省 2 个门。对 EP3C16（15,408 LE）仍是极小设计；本优化目标是正确性、数值质量、时序与可靠/可维护性，而不是最小门数。
- 程序工具链（汇编器、`iss.py`、`.asm/.hex`）是纯软件/文档资产，不参与综合，不增加硬件开销。
- 原报告 126 LE、<1% 资源为 Quartus 结果，**未重新测量**；若需要对比 LE/Fmax，请在 Quartus 中综合 `rtl/picoMIPS4test.sv`（默认参数）或单独综合 `rtl/picoMIPS.sv` 核心。

原始与新版完整日志：`docs/logs/yosys_core.log`、`docs/logs/yosys_top.log`；原始 `docs/verification/original_rtl/yosys_latch_error.log`。

---

## 5. 复现

```powershell
# 在仓库根目录（本机工具位于工作区 ../tools，脚本会自动探测）
powershell -ExecutionPolicy Bypass -File sim/run_verification.ps1
```

脚本依次运行：汇编器 `--selftest` 与 `--check`、核心 TB（产生 `TRACE`）、`tb/iss.py` 逐指令比对、ISS 负向测试（篡改 ROM 必须被拒绝）、顶层 TB、Verilator lint、Yosys 核心/顶层综合、黄金模型，并把输出写到 `docs/logs/`。本机实测结果（摘要）：

```
ASM SELFTEST PASS: selftest words match; affine.asm assembles to 16 words; error cases rejected.
ASM CHECK PASS: 16 words, 16 addresses, pc_bits=4
SIMULATION PASS: 24 trials, 0 errors (rounded+saturated Q9.2 model).
ISS PASS: matched 582 RTL commits across 78 reset(s); op histogram: INPUT=50, ADD=48, ADDI=48, MULI=97, HOLD=339
TOP-LEVEL SIMULATION PASS: 6 trials, 0 errors.
verilator: 0 warnings / 0 errors
new RTL max |error|, in-range outputs    : 0.50 LSB (spec <= 0.5)
```

（负向测试的 `ISS ERROR` 属预期，单独记在 `docs/logs/iss_negative_test.txt`，末尾为 `negative-test exit code: 1 (expected 1)`。）

单独运行：

```powershell
# assembler: regenerate / check generated ROM + hex
python tools/asm.py --selftest
python tools/asm.py prog/affine.asm --sv rtl/prog1.sv --hex prog/affine.hex --check

# simulate the core (24 trials + TRACE), then replay every commit in the ISS
$src = Get-ChildItem rtl -Filter *.sv | ForEach-Object { $_.FullName }
iverilog -g2012 -Wall -I rtl -o sim/tb_core.vvp $src tb/tb_picoMIPS.sv
vvp -n sim/tb_core.vvp > docs/logs/sim_core.log
python tb/iss.py rtl/prog1.sv docs/logs/sim_core.log --hex prog/affine.hex

# board-level sim, golden model, lint / synthesis
iverilog -g2012 -Wall -I rtl -o sim/tb_top.vvp $src tb/tb_picoMIPS4test.sv
vvp -n sim/tb_top.vvp
python tb/golden_model.py
```

---

## 6. 局限与未做事项（如实声明）

1. **未运行 Quartus / TimeQuest / ModelSim**：本机没有 Altera 工具。原报告的 126 LE、<1% 资源、上板结果均无法复测；Yosys 通用门数不能换算为 Cyclone LE，也没有 Fmax/时序余量数据。`mul_unit` 的收益（组合深度缩短）来自结构分析，最终 Fmax 需 Quartus 时序报告确认。
2. **顶层 TB 的 `TICK_DIV=8`、`DEBOUNCE_LOG2=3` 是缩小参数**：验证的是同一套 RTL 结构与交互；默认 5,000,000/19 的完整时序长度（约 10 Hz、10.5 ms 去抖）未在仿真中跑完（需要数千万拍），但 `tick_gen`/`sync_inputs` 的计数宽度、比较常量由参数直接决定，且 Yosys 已按默认参数综合通过。
3. **未做门级仿真 / 形式验证 / 时序仿真**：没有综合后网表仿真，也没有对乘法器/握手状态机做形式证明；验证手段是自检定向 + 边界向量 + 黄金模型穷举。
4. **未生成 Quartus 工程（.qsf/.sdc/.qpf）**：仓库只含 RTL、TB、验证脚本与文档。DE0 引脚分配需按实际板卡补充；若使用 Quartus，顶层模块为 `picoMIPS4test`，`fastclk` 接 50 MHz 时钟，`SW_DATA[7:0]`、`SW_HANDSHAKE`(SW8)、`SW_RESET_N`(SW9) 接拨码开关，`LED[7:0]` 接 LED。
5. **`mul_unit` 的 8 拍迭代在 50 MHz 下是固定的 8 个快时钟周期**：若未来把指令节拍提高到与快时钟同量级，需要重新评估吞吐率（每个 MULI 至少 9 拍）；在当前 10 Hz 人机交互场景无影响。
6. **Q9.2 的可表示范围**：寄存器原始值范围 ±1024（即 ±256.0），本程序中间值最大约 ±179.5，安全；若修改程序使系数/输入组合超出该范围，`mul_unit` 与 `alu` 会饱和到 Q9.2 边界。该格式与原始 Q0.7 立即数编码保持兼容（`0x60=0.75`、`0x40=0.5`、`0xC0=-0.5`）。

---

## 7. 结论

| 项目 | 结果 |
|---|---|
| 功能正确性（新舍入/饱和语义） | 核心 24 trials + 顶层 6 trials + 毛刺测试全部 PASS，0 errors |
| 数值精度 | 范围内最大误差 0.50 LSB、均值 0.250 LSB；旧设计最大 1.25 LSB 偏差 + 43 个符号翻转 |
| 溢出 | 7,670 个越界输入对全部正确钳位（旧设计回绕/翻符号） |
| LED 锁存器 | 已消除：Verilator 0 告警，Yosys 0 个 `$_DLATCH_*` |
| 组合乘法器 | 已消除：Yosys 0 个 `$mul`；ALU 通用门 433→73 |
| 时钟/复位/IO | 单时钟域 + `ce`、同步复位释放、SW8 同步+去抖（毛刺拒绝实测通过） |
| 验证资产 | 自检 TB ×2、黄金模型、逐指令 ISS、迷你汇编器、脚本、日志、报告齐备；可一键复现；负向测试证明 ISS 能定位错误 ROM |
| 程序压缩（方案 A） | 17→16 条、5→4 位 PC、ROM 17/32→16/16；TB 原样通过；方案 A 后核心 709 cells、顶层 910、FF 106→105（顶层 169→168）；最终 707/908 cells |
| 程序工具链（方案 C） | `prog/affine.asm` 为唯一真源 → `tools/asm.py` 生成并校验 `rtl/prog1.sv` + `prog/affine.hex`；`tb/iss.py` 按生成 ROM 逐条比对 582 次 RTL 提交（0 mismatch），篡改 ROM 负向测试被立即定位；`ADDI = OUT` 约定在 decoder/README 明确并重命名为 `led_we` |
| 未验证项 | Quartus LE/Fmax/上板、门级/时序仿真（本机无工具，见 §6） |
