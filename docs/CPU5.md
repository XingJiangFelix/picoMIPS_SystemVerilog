# 通用指令集 CPU 的五级流水化：`picoMIPS5`

> 源码：[`rtl/picoMIPS5.sv`](../rtl/picoMIPS5.sv)（核心）、[`rtl/picoMIPS5_4test.sv`](../rtl/picoMIPS5_4test.sv)（DE0 顶层）；共享模块：[`rtl/opcodes.sv`](../rtl/opcodes.sv)、[`rtl/alu.sv`](../rtl/alu.sv)、[`rtl/decoder.sv`](../rtl/decoder.sv)、[`rtl/prog1.sv`](../rtl/prog1.sv)（由 `prog/affine.asm` 生成）、[`rtl/reset_sync.sv`](../rtl/reset_sync.sv)、[`rtl/sync_inputs.sv`](../rtl/sync_inputs.sv)。
> 自检 TB：[`tb/tb_picoMIPS5.sv`](../tb/tb_picoMIPS5.sv)
> 复现脚本：[`sim/run_cpu5_verification.ps1`](../sim/run_cpu5_verification.ps1)；日志：[`docs/logs/cpu5_*`](logs/)
> **目录说明**：`rtl/` 现在只包含这一套五级流水 CPU 实现（原标量核与流式引擎 `pipe/` 已从工作树移除，仅保留在 git 历史中，见 commit `dfbc700`…`f13cc24`）。

本文件记录按 **IF / ID / EX / MEM / WB 五级流水线 + 数据转发 + 冒险停顿 + 每拍可发起新乘法（II=1）** 实现的通用指令集 CPU。它保留原 picoMIPS 的全部 5 条指令（`INPUT/ADD/ADDI/MULI/HOLD`）、15 位编码、Q9.2 舍入/饱和数学和 `ADDI = OUT` 约定；现有 16 条人工演示程序（`prog/affine.asm` → `rtl/prog1.sv`）原样即可运行，并额外通过吞吐基准与定向冒险程序验证。

---

## 1. 微架构

```
          ┌───────────── IF ─────────────┐   ┌──── ID ────┐   ┌──── EX ────┐   ┌──── MEM ────┐   ┌─── WB ───┐
pc ──────►│ imem_addr / imem_instr      │──►│ decode     │──►│ forwarding │──►│ mul final   │──►│ regfile  │
          │ (external ROM / TB memory)  │   │ reg read   │   │ ALU / sat  │   │ add partials│   │ LED      │
          └──────────────┬──────────────┘   │ WB→ID bypass│  │ mul stage 1│   │ round/sat   │   │          │
                         │ IF/ID            │ HOLD branch │  │ partial sum│   │             │   │          │
                         └─────────────────►│ hazard det. │──►│             │──►│             │──►│          │
                                              └─────┬──────┘   └────────────┘   └─────────────┘   └──────────┘
                                                    │ stall / HOLD redirect → PC/IF-ID control
```

| 级 | 做什么 | 主要寄存器（`picoMIPS5.sv`） |
|---|---|---|
| **IF** | `pc` 输出到 `imem_addr`，外部组合 ROM 返回 `imem_instr`；正常每拍取一条，`pc <= pc+1` | `pc[Psize-1:0]`（默认 4 位 = 16 条 ROM） |
| **ID** | 译码（复用 `decoder`）；读寄存器堆；**WB→ID bypass**；解析 HOLD；**冒险检测**；把操作数/控制写入 ID/EX | `if_id_valid/instr`、`id_ex_*`（rs/rd 值、imm8、sw_q、控制） |
| **EX** | 操作数转发（EX/MEM、MEM/WB）；ALU 饱和加（ADD/ADDI）；INPUT 选择采样值；**乘法器第 1 级**：按系数低/高半字节计算两个 19 位部分和 | `ex_mem_*`（结果、部分和、控制、rd） |
| **MEM** | 非 MULI 直通；**乘法器第 2 级**：`p_lo+p_hi`，`(prod+64)>>>7` 四舍五入并饱和到 11 位 | `mem_wb_*`（最终结果、rd、reg_we、led_we） |
| **WB** | 写寄存器堆（`regfile[wb_rd] <= wb_result`）；`led_we` 时按 Q9.2→int8 更新 `LED`；同一结果供 EX 转发 | `regfile[0:3]`、`LED[7:0]` |

### 1.1 保留的 ISA 语义

- 编码不变：`[14:12]` opcode、`[11:10]` Rd、`[9:8]` Rs、`[7:0]` imm8。
- `INPUT`：在 **ID** 拍采样已同步的 `sw_data` 并转为 Q9.2（`sw_data <<< 2`），随流水线写回 Rd。
- `ADD`：`sat(Rs + Rd)`；`ADDI`：`sat(Rs + imm8<<2)`；`MULI`：`sat(round(Rs * imm8 / 128))`，`imm8` 为 Q0.7 系数。
- `HOLD`：在 **ID** 级作为条件分支处理——当 `a == sw8`（`decoder.pc_inc == 0`）时 `PC <= target`，冲刷 IF/ID 并注入气泡；当 `a != sw8` 时作为 no-op 继续顺序执行。`target` 取指令低 `Psize` 位（现有程序目标 0..15）。
- `ADDI = OUT`：`led_we` 仅在 ADDI 时有效；LED 在 WB 写入 `sat8((raw+2)>>>2)`。与标量核/流式引擎数学一致。

### 1.2 数据转发（forwarding）

| 生产者位置 | 消费者位置 | 机制 |
|---|---|---|
| 在 EX（ALU 结果本拍末进入 EX/MEM） | 下一拍进入 EX 的消费者 | **EX/MEM → EX** 转发（`!ex_mem_is_mul` 时） |
| 在 MEM（ALU 结果在 EX/MEM；MULI 结果本拍末进入 MEM/WB） | 下一拍进入 EX 的消费者 | **MEM/WB → EX** 转发 |
| 在 WB（结果本拍写回） | 同拍处于 ID 的消费者 | **WB → ID bypass**（`mem_wb_*` 直接替换 regfile 读出值） |
| 在 EX/MEM 的 MULI | 更晚的消费者 | 不转发（结果未就绪），由下面的停顿处理 |

优先级：EX/MEM（更新）> MEM/WB > ID 读出值。ADD 的两个源（Rs 和 Rd）都走同一套转发；ADDI/MULI 只需 Rs。

### 1.3 冒险检测与停顿

五级顺序流水线只有一类需要停顿的数据冒险：**MULI 结果在 MEM 末尾才最终有效**，所以紧跟在 MULI 后面、且在 ID 就读取其目的寄存器的指令必须等一拍。

```
mul_use_hazard = if_id_valid && id_ex_valid && id_ex_is_mul &&
                 ( (id_uses_rs && id_rs_no == id_ex_rd_no) ||
                   (id_uses_rd && id_rd_no == id_ex_rd_no) )
stall = mul_use_hazard
```

停顿动作：保持 `pc` 与 `if_id_*` 不变；向 ID/EX 注入气泡（`id_ex_valid<=0`）；EX/MEM、MEM/WB 继续前进。下一拍 MULI 已到 MEM 末尾、结果进入 MEM/WB；消费者进入 EX 时由 **MEM/WB → EX** 转发拿到正确值。因此：

- **MULI → 直接消费者：恰好 1 个气泡**（停顿 1 拍），之后恢复；
- **MULI → 间隔 ≥2 条指令的消费者：0 停顿**（WB→ID bypass 或 MEM/WB 转发覆盖）；
- **连续独立 MULI：0 停顿**，每个时钟可发起一条新乘法（II=1）；
- **连续依赖 MULI 链**：每环 1 个气泡（实测 2 条依赖链 = 2 次 stall）。

HOLD 控制冒险：在 ID 解决；taken 时冲刷取指并注入气泡。自保持（target==PC）每 2 拍重新判定一次（取指气泡），对人手拨码足够；非 self target 的 taken 分支也支持（见测试 F）。

### 1.4 两级流水乘法器（II = 1，无 `*`）

系数 Q0.7 有 8 位，`a` 是 11 位有符号 Q9.2。把有符号系数按位展开：

```
coeff = sum_{i=0..6} b_i * 2^i  -  b_7 * 128
product = a*coeff = sum_{i=0..6} b_i*(a<<i) - b_7*(a<<7)      (19-bit signed)
```

- **EX 级（stage 1）**：用 8 个被系数位屏蔽的移位项 `t0..t7`，低半字节求和 `p_lo = t0+t1+t2+t3`，高半字节求和 `p_hi = t4+t5+t6+t7`，随流水线写入 EX/MEM 的 `ex_mem_mul_lo/hi`。每个时钟可接受一组新的 `(a, coeff)`，所以 **每拍可发起一条新 MULI**；没有 `*` 运算符，Yosys `$mul = 0`。
- **MEM 级（stage 2）**：`prod = p_lo + p_hi`，再 `(prod + 64) >>> 7`（四舍五入 half-up）并饱和到 11 位 Q9.2（`mul_round_sat`），写入 MEM/WB。
- 两级可同时工作：MEM 在算第 N 条 MULI 的最终结果时，EX 可发起第 N+1 条 MULI。

正确性覆盖：正/负 a、正/负系数（`0.75`/`0.5`/`-0.5`）、向 +∞ 的 half-up 舍入、Q9.2 饱和；人工演示程序（含 `(41,41)`、`(127,127)`、`(-128,-128)`、`(-127,-105)` 等）与基准/冒险程序全部通过。

---

## 2. DE0 顶层与使用

[`rtl/picoMIPS5_4test.sv`](../rtl/picoMIPS5_4test.sv) 沿用原 DE0 演示的开关语义与接线：

| DE0 资源 | 顶层端口 | 功能 |
|---|---|---|
| 50 MHz | `fastclk` | 全流水线时钟（无 10 Hz tick；HOLD 由人工拨码自然限速） |
| SW[9] | `SW_RESET_N` | 低有效复位，经 `reset_sync` 异步置位/同步释放 |
| SW[8] | `SW_HANDSHAKE` | 经 2-FF 同步 + ~10.5 ms 去抖的握手信号（HOLD 比较对象） |
| SW[7:0] | `SW_DATA` | 经 2-FF 同步的有符号数据开关（INPUT 在 ID 拍采样） |
| LED[7:0] | `LED` | 寄存器输出；ADDI（OUTPUT_X / OUTPUT_Y）提交时更新 |

板上操作步骤与之前完全相同：SW9 置高运行；SW8 上升装入 x1、下降；SW8 上升装入 y1、下降 → 计算 x2 并保持；SW8 上升 → 计算 y2 并保持；SW8 下降 → PC15 回绕 15→0，回到等待下一对。由于计算段在 50 MHz 下逐拍流过，一旦离开 HOLD，x2 在几拍内即可显示；人工操作速度由拨码开关和去抖决定，而不是数据通路。

---

## 3. 验证结果（实际运行）

复现命令（仓库根目录）：

```powershell
powershell -ExecutionPolicy Bypass -File sim/run_cpu5_verification.ps1
```

日志在 [`docs/logs/cpu5_*`](logs/)。TB 直接实例化 `picoMIPS5 #(.Psize(4))`，用 TB 内指令存储器（`imem[0:15]`）加载不同程序；对 WB 事件的采样在时钟下降沿进行（此时 `mem_wb` 保存下一上升沿将提交的指令），因此可同时核对结果与相邻提交周期。

### 3.1 人工演示程序（现有 `prog/affine.hex`，16 条）——6 个向量全部通过

`$readmemh("prog/affine.hex", imem)` 加载与标量核相同的 ROM；验证 LED、GPR 原始 Q2 值、HOLD 保持、PC 回绕 15→0、MULI→ADD/ADDI 的冒险停顿与转发、复位释放时 SW8 已为高：

| x1 | y1 | 期望/实测 x2 | 期望/实测 y2 | 备注 |
|---:|---:|---:|---:|---|
| 40 | 40 | 70 | −10 | 基础 |
| 41 | 41 | 71 | −10 | 小数 half-up |
| 127 | 127 | 127 | 12 | x2 饱和 +127 |
| −128 | −128 | −128 | −52 | x2 饱和 −128 |
| −127 | −105 | −128 | −35 | 旧 RTL 的 floor 翻转边界 |
| 48 | 48 | 80 | −8 | 复位释放时 SW8 已为高 |

每个向量还检查：`gpr[0]=4·x`、`gpr[1]=4·y`、x2 阶段 `gpr[2]=raw_x2`、`gpr[3]=2y`，y2 阶段 `gpr[2]=raw_y2`、`gpr[3]=3y`，以及 HOLD 停留期间 LED 保持稳定。

### 3.2 定向流水线/冒险测试

| 测试 | 程序（16 条 ROM 内） | 实测结果 |
|---|---|---|
| **B. 吞吐基准** | `ADDI %0,%0,40`；14 条独立 `MULI`（`%2/%3` 交替，源 `%0`，系数 `0.75/0.5/−0.5` 循环）；`HOLD 0,15` | **15 个 WB 事件连续发生在 15 个时钟**（IPC=1，一拍一结果）；`stall_count=0`；`mul_issue_count=14` 且 `mul_gap_count=0` → **14 条 MULI 在 14 个连续时钟发射（II=1）**；15 条结果（160,120,80,−80,120,80,−80,120,80,−80,120,80,−80,120,80）逐条正确；LED=40 |
| **C. RAW 冒险** | `ADDI %0,%0,40` → `MULI %2,%0,0.75` → `ADD %2,%2` → `MULI %2,%2,0.5` → `ADDI %2,%2,20` → `HOLD` | **`stall_count=2`**（MULI→ADD、MULI→ADDI 各 1 拍）；WB 结果 `rd0=160, rd2=120, rd2=240, rd2=120, rd2=200` 全对；LED=50；覆盖 EX/MEM→EX（ADDI→MULI、ADD→MULI 经转发进入乘法器）与 MEM/WB→EX（MULI→ADD、MULI→ADDI） |
| **D. 依赖 MULI 链** | `ADDI %0,%0,40` → `MULI %2,%0,0.75` → `MULI %2,%2,0.5` → `ADDI %2,%2,0` → `HOLD` | **`stall_count=2`**；`mul_gap_count=1`（依赖链第 2 条乘法被停顿 1 拍）；WB 结果 `160,120,60,60` 全对；LED=15 → MULI 结果可转发回乘法器输入 |
| **E. WB→ID bypass** | `ADDI %0,%0,5`；`ADDI %1,%1,1`；`ADDI %1,%1,1`；`ADD %1,%0`；`HOLD` | **`stall_count=0`**；WB `rd0=20, rd1=4, rd1=8, rd1=28` 全对；`gpr0=20`（三拍前的结果经 WB→ID bypass 读出）、`gpr1=28`（EX/MEM 转发）；LED=2 |
| **F. HOLD 非 self 目标分支** | `HOLD 0,2`（PC0，目标 PC2，非 self）；PC1 `ADDI %1,%1,1`（应被冲刷）；PC2 `ADDI %0,%0,7`；PC3 `HOLD 0,3` | SW8=0 时 PC0 taken → 跳到 PC2；**只有 1 个 WB 事件**（PC2，`rd0=28`）；`gpr1=0` 证明 PC1 被正确冲刷；LED=7 |

`docs/logs/cpu5_sim.log` 末尾：

```
PICO-MIPS5 SIMULATION PASS: all human-program trials and directed pipeline tests, 0 errors.
```

### 3.3 Lint

| 对象 | 结果 |
|---|---|
| Verilator 5.050 `--lint-only -Wall` 核心 `picoMIPS5` | **0 warnings / 0 errors**（`docs/logs/cpu5_verilator_lint_core.txt`） |
| Verilator 5.050 `--lint-only -Wall` DE0 顶层 `picoMIPS5_4test` | **0 warnings / 0 errors**（`docs/logs/cpu5_verilator_lint_top.txt`） |
| Icarus `-g2012 -Wall` 编译 | exit 0，无 error（仅缺 `timescale` 的提示与 `sorry: constant selects` 工具提示） |

### 3.4 综合（Yosys 0.72，通用门；非 Quartus）

| 指标 | **五级流水核 `picoMIPS5`** | **DE0 顶层 `picoMIPS5_4test`** |
|---|---:|---:|
| 通用门 cell 总数 | **1147** | **1308** |
| 触发器总数 | **179** | **219** |
| `$mul` | **0** | 0 |
| `$_DLATCH_*` | **0** | 0 |
| `check` 问题 | **0** | **0** |

- 五级核的 179 个触发器主要来自：IF/ID、ID/EX、EX/MEM、MEM/WB 四组流水寄存器（含 19 位乘法部分和）、寄存器堆 4×11、LED 8、PC 4、旁路/控制等。相比早期标量核（707 cells / 105 FFs，历史实现已不在 `rtl/`）多出的触发器是流水化与两级乘法器的固有代价；关键路径被切短（EX 只有 ALU/移位加部分和；MEM 只做一次 19 位加、舍入与饱和）。
- 顶层 219 = 核 179 + `sync_inputs` 38 + `reset_sync` 2。
- 通用门数比早期标量核/流式核（707 / 406 cells，均为历史对照）高，主要来自转发多路器、流水寄存器与两级乘法部分和逻辑；这是"可编程 + 五级流水 + II=1 乘法"的合理代价。**这些不是 Quartus LE/Fmax**；本机无 Quartus，未测时序收敛和上板（见 §4）。

---

## 4. 局限与未做事项（如实说明）

1. **未运行 Quartus / TimeQuest / 门级时序仿真**：没有 LE、Fmax 和布局布线后的时序数据；179 个触发器在 EP3C16（15,408 LE）上仍很小，但 50 MHz 是否收敛需 Quartus 报告确认。`mul` 两级部分和与转发路径是主要待测路径。
2. **未对任意程序做穷举/形式验证**：TB 覆盖了现有 16 条人工程序 6 个向量、吞吐基准、RAW 冒险链、依赖 MULI 链、WB→ID bypass、非 self HOLD 分支；没有对"任意指令序列"做随机差分/形式证明。已知冒险与转发路径均有定向测试，但未使用 SVA/形式工具。
3. **HOLD 在 ID 解决的开销**：taken HOLD（含 self-poll）会冲刷取指并注入气泡，自保持每 2 拍重新判定一次；非 taken HOLD 也作为 no-op 注入 1 个气泡（不进入 EX）。对人手拨码演示无影响；若程序频繁使用 taken HOLD 作为分支，吞吐会下降，可改为在 ID 保持 HOLD 指令并每拍轮询以省去取指气泡。
4. **仅支持现有 5 条指令/无中断异常/无 cache**：这是 picoMIPS 课程 ISA 的流水实现，不是带 CSR、异常、分支预测的通用 RISC。`Psize` 默认 4（16 条 ROM），可通过参数扩展，但 HOLD target 字段为 5 位（最多 32 条）；超过 16 条时需改 `prog1`/ROM 与 `Psize`。
5. **DE0 顶层只做 lint + 综合**：未单独写 `picoMIPS5_4test` 的板级 TB；其组成（`reset_sync`、`sync_inputs`、核心、`prog1`）均已分别验证/综合。人工程序 TB 直接驱动已调理的 `sw8/sw_data`，与之前板级 TB 的输入调理口径一致。
6. **MULI→消费者恰为 1 个停顿**：这是"两级流水乘法器 + 五级顺序流水线"的直接结果；如果希望连依赖链也零停顿，需要把乘积做成单周期组合逻辑（无法同时保持两级流水/较短路径）或增加结果旁路/乱序发射，代价更高。连续独立乘法与间隔 ≥2 的消费者均无停顿。
7. **`INPUT` 在 ID 拍采样 `sw_data`**：与标量核在 INPUT 提交拍采样的时序不同；对已同步并保持稳定的拨码数据无影响。若外设数据每拍变化，需按 ID 采样时刻对齐。

---

## 5. 文件与日志索引

| 路径 | 说明 |
|---|---|
| [`rtl/picoMIPS5.sv`](../rtl/picoMIPS5.sv) | 五级流水通用 CPU 核（179 FFs / 1147 generic cells） |
| [`rtl/picoMIPS5_4test.sv`](../rtl/picoMIPS5_4test.sv) | DE0 顶层：reset_sync + sync_inputs + prog1 ROM + 核心 |
| [`rtl/opcodes.sv`](../rtl/opcodes.sv)、[`rtl/alu.sv`](../rtl/alu.sv)、[`rtl/decoder.sv`](../rtl/decoder.sv) | 共享：编码常量、11 位饱和加法器、译码器 |
| [`rtl/prog1.sv`](../rtl/prog1.sv)、[`prog/affine.asm`](../prog/affine.asm)、[`prog/affine.hex`](../prog/affine.hex) | 演示程序 ROM（生成物）及其汇编源/hex；[`tools/asm.py`](../tools/asm.py) 为汇编器 |
| [`rtl/reset_sync.sv`](../rtl/reset_sync.sv)、[`rtl/sync_inputs.sv`](../rtl/sync_inputs.sv) | 复位同步释放、SW 输入同步与去抖 |
| [`tb/tb_picoMIPS5.sv`](../tb/tb_picoMIPS5.sv)、[`tb/golden_model.py`](../tb/golden_model.py) | 测试平台与穷举黄金算术模型 |
| [`sim/run_cpu5_verification.ps1`](../sim/run_cpu5_verification.ps1) | 一键复现汇编检查 + TB + golden + lint + 综合 |
| [`sim/yosys_cpu5_core.ys`](../sim/yosys_cpu5_core.ys)、[`sim/yosys_cpu5_top.ys`](../sim/yosys_cpu5_top.ys) | Yosys 综合脚本 |
| [`docs/logs/cpu5_sim.log`](logs/cpu5_sim.log) | 仿真完整输出 |
| [`docs/logs/cpu5_asm_selftest.txt`](logs/cpu5_asm_selftest.txt)、[`cpu5_asm_check.txt`](logs/cpu5_asm_check.txt)、[`cpu5_golden_model.txt`](logs/cpu5_golden_model.txt) | 汇编器自检/生成物一致性、黄金模型穷举统计 |
| [`docs/logs/cpu5_verilator_lint_core.txt`](logs/cpu5_verilator_lint_core.txt)、[`cpu5_verilator_lint_top.txt`](logs/cpu5_verilator_lint_top.txt) | Verilator lint 日志 |
| [`docs/logs/cpu5_yosys_core.log`](logs/cpu5_yosys_core.log)、[`cpu5_yosys_top.log`](logs/cpu5_yosys_top.log) | Yosys 综合日志 |
| [`docs/logs/cpu5_tool_versions.txt`](logs/cpu5_tool_versions.txt) | 工具版本 |
| [`docs/REVIEW.md`](REVIEW.md)、[`docs/ALT_REVIEW.md`](ALT_REVIEW.md)、[`docs/verification/original_rtl/`](verification/original_rtl/) | 原上游 RTL 的历史审查与基线验证档案（历史记录，不参与当前构建） |
