# 流水化改造：每拍一个结果的流式仿射引擎

> 对应源码：[`rtl/pipe/picoMIPS_pipe.sv`](../rtl/pipe/picoMIPS_pipe.sv)（核心）、[`rtl/pipe/picoMIPS_pipe4test.sv`](../rtl/pipe/picoMIPS_pipe4test.sv)（DE0 顶层）
> 自检 TB：[`tb/tb_picoMIPS_pipe.sv`](../tb/tb_picoMIPS_pipe.sv)
> 复现脚本：[`sim/run_pipe_verification.ps1`](../sim/run_pipe_verification.ps1)；日志：[`docs/logs/pipe_*`](logs/)
> 原标量 picoMIPS CPU（指令集、汇编器、ISS、HOLD 握手）保留不变，见 [`README.md`](../README.md) 与 [`VERIFICATION.md`](VERIFICATION.md)。

---

## 1. 目标与接口

**目标：稳态下每个时钟输出一个 8-bit 结果，每拍处理一个 8-bit 输入。** 这是一条完全前馈（feed-forward）的流式流水线：没有多周期指令、没有 HOLD/握手停顿、没有反馈与旁路；流水线填满后 `out_valid` 每拍为高。

| 端口 | 方向 | 位宽 | 说明 |
|---|---|---:|---|
| `clk` | in | 1 | 系统时钟（DE0 上为 50 MHz） |
| `reset_n` | in | 1 | 同步、低有效复位 |
| `in_valid` | in | 1 | 输入有效；可连续为高，也可有间隙 |
| `in_data` | in | 8 (signed) | 输入标量流，**按 x0, y0, x1, y1, … 交替** |
| `out_valid` | out | 1 | 输出有效；连续输入时填满后每拍为高 |
| `out_data` | out | 8 (signed) | 输出标量流，**按 x2_0, y2_0, x2_1, y2_1, … 交替** |
| `out_sel` | out | 1 | 0 = x2，1 = y2（与 `out_data` 对齐） |

运算与标量核完全一致：

```
x2 =  0.75*x + 0.5*y + 20
y2 = -0.5*x  + 0.75*y - 20
```

输出为**有符号 8 位、四舍五入（half-up）、饱和到 [−128,127]**，与 [`docs/VERIFICATION.md`](VERIFICATION.md) §2 的舍入/饱和语义相同。输入为有符号 8 位整数（`in_data[7]` 为符号位）。

> 为什么是"输入/输出各一个标量、交替 x/y"？DE0 只有 8 位拨码与 8 位 LED，这样 1 个 8-bit 输入端口 + 1 个 8-bit 输出端口就能每拍吞吐一个值；每两拍完成一对 (x,y) 并输出 x2、y2 两个结果，平均正好 **1 result/clock**。若需要同时输入 x,y 或同时输出 x2,y2 的宽接口，可在本核心外层做 2 倍位宽封装（见 §7）。

---

## 2. 为什么要重构成专用流水线

原标量 picoMIPS CPU 的吞吐受三重限制，无法达到"每拍一个结果"：

1. **指令串行**：每个 x2/y2 需要 `MULI→MULI→ADD→ADDI` 四条指令，x、y 还要各一条 `INPUT`；单发射顺序执行天然 >1 拍/结果。
2. **迭代乘法器**：`mul_unit` 每次乘法占 8 个快时钟周期（为了缩短原单周期关键路径）。
3. **人机握手**：`HOLD` 逐边沿等待拨码开关，实际节奏是 10 Hz 节拍 + 人手操作，一对数据约 1.6 s+。

"每拍出一个结果"要求的是吞吐型数据通路（适合像素流/信号流），因此本次把数据通路**重构为 5 级流式流水线**，把原程序中固定不变的仿射变换直接映射为硬件级联；原标量指令核、汇编器与逐指令 ISS 保留作参考实现与回归基线（`rtl/`、`prog/`、`tools/`、`tb/tb_picoMIPS.sv`、`tb/iss.py` 原样保留）。这不是一个保留通用 ISA 的经典五级 CPU 流水线（IF/ID/EX/WB）；如果目标是"每拍退休一条指令、仍可运行任意程序"的通用流水 CPU，需要另做转发/冒险与流水化乘法器，见 §7 的说明。

---

## 3. 流水线结构

```
                      x stream: x0,y0,x1,y1,...
                                │
             ┌──────────────────▼──────────────────┐
             │ S0  CAPTURE / PAIR ALIGN            │
             │  in_phase, x_hold                    │
             │  x_q = sext(x)<<2  (Q9.2)            │
             │  y_q = sext(y)<<2  (Q9.2)            │
             │  y 到达时锁存 (x_q,y_q)，s0_valid=1  │
             └──────────────────┬──────────────────┘
                                │ s0_valid, s0_x_q, s0_y_q
             ┌──────────────────▼──────────────────┐
             │ S1  TERMS  (only shifts/adds)        │
             │  tx = 0.75x = 3x  = (3*x_q)>>>2      │
             │  ux = -0.5x = -2x = -(x_q>>>1)       │
             │  ty = 0.5y  = 2y  = y_q>>>1          │
             │  uy = 0.75y = 3y  = (3*y_q)>>>2      │
             └──────────────────┬──────────────────┘
                                │ s1_valid, s1_{tx,ux,ty,uy}
             ┌──────────────────▼──────────────────┐
             │ S2  ACCUMULATE (+/-20 = +/-80 raw)   │
             │  x2_raw = tx + ty + 80               │
             │  y2_raw = ux + uy - 80               │
             └──────────────────┬──────────────────┘
                                │ s2_valid, s2_x2_raw, s2_y2_raw (Q9.2)
             ┌──────────────────▼──────────────────┐
             │ S3  ROUND + SATURATE                 │
             │  x2 = sat8((x2_raw + 2) >>> 2)       │
             │  y2 = sat8((y2_raw + 2) >>> 2)       │
             └──────────────────┬──────────────────┘
                                │ s3_valid, s3_x2, s3_y2
             ┌──────────────────▼──────────────────┐
             │ S4  SERIALIZE                        │
             │  y2_pending, y2_hold                  │
             │  s3_valid -> emit x2 (sel=0), park y2 │
             │  next clk -> emit y2 (sel=1)          │
             └──────────────────┬──────────────────┘
                                │
                    out_valid/out_data/out_sel: x2_0,y2_0,x2_1,y2_1,...
```

| 级 | 功能 | 主要寄存器 | 位宽 |
|---|---|---|---|
| **S0** | 输入捕获、x 暂存、y 到达时对齐成对；输入整数转 Q9.2 | `in_phase`(1)、`x_hold`(11)、`s0_valid`(1)、`s0_x_q`(11)、`s0_y_q`(11) | — |
| **S1** | 常量系数项：`0.75x`、`−0.5x`、`0.5y`、`0.75y`，全部移位加，无乘法器 | `s1_valid`(1)、`s1_x075/xm05/y05/y075`(4×11) | — |
| **S2** | 累加两项并加/减 20（Q9.2 raw ±80），得到 Q9.2 的 x2/y2 原始值 | `s2_valid`(1)、`s2_x2_raw`(11)、`s2_y2_raw`(11) | — |
| **S3** | 四舍五入（`+2 >>> 2`，half-up）并饱和到 int8 | `s3_valid`(1)、`s3_x2`(8)、`s3_y2`(8) | — |
| **S4** | 串行化：先出 x2 再出 y2，每拍一个；输出寄存器 | `out_valid`(1)、`out_data`(8)、`out_sel`(1)、`y2_pending`(1)、`y2_hold`(8) | — |

全部寄存器在 `clk` 上升沿同步更新，低有效同步复位清零；各级 `valid` 随数据一起传递，`in_valid` 有间隙时输出自然出现对应间隙（不会错位）。

### 3.1 定点与精确性

- 内部 **Q9.2**（11 位有符号，raw = 值 × 4）：输入 `x_q = 4x`、`y_q = 4y`。
- `0.75x = 3x`、`−0.5x = −2x`、`0.5y = 2y`、`0.75y = 3y`：对整数 x、y 全部是整数，Q9.2 无中间舍入；`20 → 80`、`−20 → −80` 也是精确的。
- 只有 S3 做一次 `(raw + 2) >>> 2`，即"四舍五入、.5 向 +∞ 进位"，再饱和到 int8。
- 中间和范围：`x2_raw = 3x+2y+80 ∈ [−560, 715]`，`y2_raw = −2x+3y−80 ∈ [−718, 557]`，各中间部分和也在 signed 11 位 `[−1024, 1023]` 内，因此 S1/S2 不需要饱和；只有最终输出到 int8 才饱和。与标量核的 `q_to_led` 数学完全一致。
- 全程没有 `*` 运算符：只有移位/取负/加法，Yosys 综合结果 `$mul = 0`。

### 3.2 时序（连续输入，按采样沿编号）

| 沿 | 输入 | S0 输出 | S1 输出 | S2 输出 | S3 输出 | 输出寄存器（采样到的 out_*） |
|---:|---|---|---|---|---|---|
| 1 | x0 | — | — | — | — | — |
| 2 | y0 | pair0 | — | — | — | — |
| 3 | x1 | — | pair0 | — | — | — |
| 4 | y1 | pair1 | — | pair0 | — | — |
| 5 | x2 | — | pair1 | — | pair0 | — |
| 6 | y2 | pair2 | — | pair1 | — | **x2_0 (sel=0)** |
| 7 | x3 | — | pair2 | — | pair1 | **y2_0 (sel=1)** |
| 8 | y3 | pair3 | — | pair2 | — | **x2_1 (sel=0)** |
| 9 | x4 | — | pair3 | — | pair2 | **y2_1 (sel=1)** |
| … | … | … | … | … | … | 此后每拍一个结果，无气泡 |

- **延迟**：第一个输入 x0 在沿 1 被采样，x2_0 在沿 6 有效 → **5 个时钟**；y0 沿 2 → y2_0 沿 7，同样 5 拍。50 MHz 下延迟 100 ns。
- **吞吐**：连续交替输入时，每 2 拍消耗一对 (x,y)、输出两个结果 → **1 result/clock**（稳态）；x2/y2 交替、`out_sel` 0/1 交替。
- 仿真实测（下方 §5）：第一个结果在采样 cycle 6，最后一个在 cycle 131077，**跨度 131072 拍 = 131072 个结果**，中间无气泡。

---

## 4. DE0 顶层与板级演示

DE0 的拨码无法每 20 ns 提供新数据，所以 [`picoMIPS_pipe4test.sv`](../rtl/pipe/picoMIPS_pipe4test.sv) 内置了一个**穷举流式激励源**：

- 17 位计数器 `cnt`：`cnt[0]` 选 x/y 相位，`cnt[16:1]` 为 pair 索引；`in_data = cnt[0] ? cnt[16:9] : cnt[8:1]`（x=低字节、y=高字节），`in_valid` 恒为 1。这样 50 MHz 下持续扫过全部 65,536 个有符号 (x,y) 组合，输出流连续不断。
- 复位：`SW_RESET_N`（DE0 SW[9]，低有效）经 `reset_sync` 同步释放。
- `tick_gen`（`TICK_DIV=5,000,000`）产生 10 Hz 采样脉冲，把某个输出拍锁存到 LED 供人眼观察：
  - `LED[7:0]`：采样到的结果（x2 或 y2，二进制补码）；
  - `LED[8]`：对应 `out_sel`（0=x2，1=y2）；
  - `LED[9]`：粘滞位，看到第一个有效输出后置 1。
- **注意**：LED 只是 10 Hz 的"慢监控"，不代表吞吐；真正"每拍一个结果"需要在仿真（`tb/tb_picoMIPS_pipe.sv`）或用 SignalTap/逻辑分析仪观察 `out_valid/out_data` 来确认。

---

## 5. 验证结果（Icarus 13.0 / Verilator 5.050 / Yosys 0.72）

复现：在仓库根目录运行

```powershell
powershell -ExecutionPolicy Bypass -File sim/run_pipe_verification.ps1
```

日志在 [`docs/logs/pipe_*`](logs/)。

### 5.1 穷举流式自检 `tb/tb_picoMIPS_pipe.sv`：**65,536 对 → 131,072 个结果，0 errors**

- 激励：对所有 `(x,y) ∈ [−128,127]²` 按 x 外层/y 内层枚举，连续 131,072 拍送入 `x0,y0,x1,y1,…`；`in_valid` 全程为 1。
- 检查：每个 `out_valid` 拍的 `out_data` 与独立整数黄金模型（`x2=clamp8(round_half_up((3x+2y+80)/4))`、`y2=clamp8(round_half_up((−2x+3y−80)/4))`）逐位比较；`out_sel` 必须 0/1 交替；首个有效输出之后 `out_valid` 必须每拍为高，不能提前掉低；数据流结束后不能有多余输出。
- 实测输出（[`docs/logs/pipe_sim.log`](logs/pipe_sim.log)）：

```
======================================================================
picoMIPS_pipe exhaustive streaming simulation
  input : x0,y0,x1,y1,... all 65,536 signed 8-bit pairs (131072 beats)
  output: x2_0,y2_0,x2_1,y2_1,... (131072 results), expect 1 result/clock
======================================================================
----------------------------------------------------------------------
First result (x2_0) at sampled cycle 6; last result at cycle 131077
Output span = 131072 clocks for 131072 results (latency from x0 capture = 5 clocks)
======================================================================
PIPE SIMULATION PASS: 65536 pairs -> 131072 results, 1 result/clock, 0 errors.
======================================================================
```

这一条运行同时证明了三件事：**算术全对**（穷举整个 8-bit 输入空间，含所有饱和与舍入边界）、**吞吐 1 result/clock**（131,072 拍连续 131,072 个有效结果）、**延迟 5 拍**。仿真时钟周期 10 ns，仿真总时长约 131 万拍（1.31 ms 仿真时间）。

### 5.2 Lint（Verilator 5.050 `--lint-only -Wall`）

| 对象 | 结果 |
|---|---|
| 核心 `picoMIPS_pipe` | **0 warnings / 0 errors**（`docs/logs/pipe_verilator_lint_core.txt`） |
| DE0 顶层 `picoMIPS_pipe4test` | **0 warnings / 0 errors**（`docs/logs/pipe_verilator_lint_top.txt`） |

Icarus `-g2012 -Wall` 编译：exit 0、无 error；仅有与旧设计相同的工具提示（缺 `timescale`、`sorry: constant selects in always_*`），不影响仿真（`docs/logs/pipe_iverilog_compile.txt`）。

### 5.3 综合（Yosys 0.72，`synth -top ...` 通用门统计）

| 指标 | 标量核 `picoMIPS`（对照） | **流水核 `picoMIPS_pipe`** | **DE0 顶层 `picoMIPS_pipe4test`** |
|---|---:|---:|---:|
| 通用门 cell 总数 | 707 | **406** | **561** |
| 触发器总数 | 105 | **118** | **170** |
| `$mul` / 组合乘法器 | 0（8 拍移位加） | **0**（纯移位加） | 0 |
| `$_DLATCH_*` 锁存器 | 0 | **0** | 0 |
| `check` 问题 | 0 | **0** | **0** |

- 流水核的触发器：RTL 中各级数据/valid/相位寄存器共声明 139 位（S0 35 + S1 45 + S2 23 + S3 17 + S4 19）；Yosys 常量传播等优化后保留 **118 个触发器 cell**（41 个 `SDFFE_PN0P` + 1 个 `SDFFE_PP0P` + 74 个 `SDFF_PN0` + 2 个 `SDFF_PP0`），无锁存器。流水核的 `$mul` 为 0（全部移位/加减）。
- 顶层 170 个触发器 = 核心 118 + `tick_gen` 23（分频计数）+ 流式激励计数器 17 + LED 慢监控 10 + `reset_sync` 2。
- 与标量核相比：通用门 **707 → 406（−43%）**、触发器 105 → 118（+13，流水线寄存器换来的）；没有乘法器/大 ALU 组合阵列，关键路径仅"级间寄存器 + 少量加减/移位"（每级都很短）。这些是 Yosys 通用门数，**不是 Quartus LE/Fmax**；Quartus 未在本机运行，50 MHz 时序收敛需以 Quartus TimeQuest 为准（见 §6）。

---

## 6. 局限与未做事项（如实说明）

1. **这是专用流式仿射流水线，不是通用 ISA 的流水 CPU**。原程序的指令流（含 HOLD、INPUT、MULI 等）没有在这里逐条流水执行；原标量核与工具链保留在 `rtl/`、`prog/`、`tools/`、`tb/tb_picoMIPS.sv`、`tb/iss.py` 中作为参考/legacy 回归。若需求是"保留 ISA 的五级通用流水线、每拍退休一条指令"，需要另做 IF/ID/EX/WB、数据转发/冒险处理以及流水化通用乘法器；当前交付的是满足"每拍一个结果"吞吐目标的流式数据通路。
2. **接口协议**：输入必须按 x,y 交替有效；`in_valid` 可有间隙（valid 随数据传递），但同一对 x,y 之间若插入无效拍，流水线会保持 x 并等待 y，语义正确；不提供反压（`out_ready` 恒为 1，结果每拍输出；下游不可暂停）。输出每对给出连续两拍：`out_sel=0` 的 x2 与 `out_sel=1` 的 y2；下游按 `out_valid/out_sel` 解复用。
3. **没有 Quartus / TimeQuest / 门级时序仿真 / 上板**：未测 Fmax、未做布局布线后仿真；顶层 LED 慢监控只做了 lint 与综合，未单独写顶层 TB（核心已穷举验证，顶层 = 核心 + 已回归的 `reset_sync`/`tick_gen` + 简单计数器/LED 寄存器）。上板演示时 LED 只是慢监控，真实吞吐建议用 SignalTap 观察 `out_valid/out_data`。
4. **未做输入间隙的专门随机回归**：valid 移位与 S4 pending 状态机的间隙行为由结构保证（每对至少间隔 2 拍），但当前 TB 只跑了连续满流穷举；如需严格形式保证可加 SVA/随机间隙测试。
5. **资源对照口径**：Yosys 通用门数用于结构比较；原报告的 Cyclone III 126 LE/Fmax 无法在此复核。按 50 MHz 每拍一结果计算，理论吞吐为 **50 M results/s（25 M 对 (x,y)/s）**；是否能在 Cyclone III 上以 50 MHz 收敛需 Quartus 实测。

---

## 7. 可选扩展

- **宽接口模式**：同时输入 x,y（16 位）并同时输出 x2,y2（16 位）——每拍一对结果；只需把 S0 改为并行捕获、S4 去掉串行化并把两个结果同时输出，吞吐仍为 1 对/拍（2 个 8-bit 结果/拍）。
- **反压**：增加 `out_ready` 与 skid buffer，可在下游停顿时保持结果。
- **通用五级流水 CPU**：若要在保留 ISA/程序的前提下实现"每拍退休一条指令"，需新增 IF/ID/EX/MEM/WB 寄存器、转发与 load-use 冒险处理、把 `mul_unit` 换成每拍可接收新操作的流水乘法器，并重新调度程序（或做软件流水）以填充延迟槽；这项工作量显著大于本流式引擎，且 HOLD 型人机程序本身不需要该吞吐，故未在此实现。
- **像素帧同步**：可增加 `in_sof/out_sof` 或 `out_last` 标记以对齐帧边界。

---

## 8. 文件与日志索引

| 路径 | 说明 |
|---|---|
| [`rtl/pipe/picoMIPS_pipe.sv`](../rtl/pipe/picoMIPS_pipe.sv) | 5 级流式流水线核心（406 cells / 118 FFs） |
| [`rtl/pipe/picoMIPS_pipe4test.sv`](../rtl/pipe/picoMIPS_pipe4test.sv) | DE0 顶层：流式激励源 + 10 Hz LED 慢监控 |
| [`tb/tb_picoMIPS_pipe.sv`](../tb/tb_picoMIPS_pipe.sv) | 穷举自检：65,536 对 → 131,072 结果，1 result/clock |
| [`sim/run_pipe_verification.ps1`](../sim/run_pipe_verification.ps1) | 一键跑 TB + lint + 综合 + 汇总 |
| [`sim/yosys_pipe_core.ys`](../sim/yosys_pipe_core.ys)、[`sim/yosys_pipe_top.ys`](../sim/yosys_pipe_top.ys) | Yosys 综合脚本 |
| [`docs/logs/pipe_sim.log`](logs/pipe_sim.log) | 穷举仿真日志 |
| [`docs/logs/pipe_verilator_lint_core.txt`](logs/pipe_verilator_lint_core.txt)、[`pipe_verilator_lint_top.txt`](logs/pipe_verilator_lint_top.txt) | Verilator lint 日志 |
| [`docs/logs/pipe_yosys_core.log`](logs/pipe_yosys_core.log)、[`pipe_yosys_top.log`](logs/pipe_yosys_top.log) | Yosys 综合日志 |
| [`docs/logs/pipe_tool_versions.txt`](logs/pipe_tool_versions.txt) | 工具版本 |
