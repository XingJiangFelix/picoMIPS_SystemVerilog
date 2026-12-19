# picoMIPS_SystemVerilog 代码审查与优化建议（历史记录 + 处理结果）

> **归档说明**：本文是优化前对 upstream `main` @ `262493c` 的原始审查报告，作为审查记录保留。文中指向 `picoMIPS_SystemVerilog/...` 的旧 RTL 链接在本次提交后已不存在，旧文件可从 git 提交 `262493c` 查看。审查中提出的全部改进（F1–F10）均已在本次提交中实现，对照表见下；当前工作树的实现与验证见 [`CPU5.md`](CPU5.md)，未删改的原始验证记录见 [`verification/original_rtl/`](verification/original_rtl/)。以下“改进落地对照”是标量核阶段的历史记录，相关文件（`picoMIPS.sv`、`mul_unit.sv`、`pc.sv`、`regs.sv` 等）现已从工作树移除，可在 git 历史 `dfbc700`…`0e7c671` 查看。
>
> ## 改进落地对照（本 commit 实现）
>
> | 发现 | 优先级 | 落地情况 | 新位置 |
> |---|---|---|---|
> | F1 LED 锁存器 | P0 | 已改为带同步复位的 `always_ff` 输出寄存器，只在 `ADDI` 提交拍更新；Quartus/Verilator/Yosys 均不再推断锁存器 | [`rtl/picoMIPS.sv`](../rtl/picoMIPS.sv) `q_to_led` / LED 寄存器 |
> | F2 counter.sv 坏桩 / 无顶层 | P0 | 删除 `counter.sv`，新增 `tick_gen.sv`（50 MHz / 5,000,000 = 10 Hz 单周期 `ce`）；恢复 DE0 顶层 `picoMIPS4test.sv`，内含 `reset_sync`、`sync_inputs`、`tick_gen`、`picoMIPS` | [`rtl/tick_gen.sv`](../rtl/tick_gen.sv)、[`rtl/picoMIPS4test.sv`](../rtl/picoMIPS4test.sv)、[`rtl/reset_sync.sv`](../rtl/reset_sync.sv) |
> | F3 截断偏差 + 回绕 | P0 | 数据通路加宽为有符号 11 位 Q9.2；示范程序中所有中间值都是 0.25 的整数倍，Q9.2 可精确表示，不再有中间舍入；仅 LED 输出时做一次"四舍五入（half-up）+ 饱和到 int8"。穷举 65,536 组：范围内输出最大误差 0.50 LSB（旧 255 LSB 符号翻转 / 1.25 偏小）；11.7% 越界输入现在正确钳位到 +127/−128 而不是回绕 | [`rtl/picoMIPS.sv`](../rtl/picoMIPS.sv)、[`rtl/alu.sv`](../rtl/alu.sv)、[`tb/golden_model.py`](../tb/golden_model.py) |
> | F4 无复位 / 清零无效 | P1 | `regs.sv`、LED、PC、乘加器、分频/去抖全部同步复位；删除冗余的第 0 条 `MULI %0,%0,0`（首轮 18→17 条）；后续进一步把重启 HOLD 合并进 4 位 PC 回绕，最终 **16 条指令 / 4 位 PC**（见 `VERIFICATION.md` §2.4）。`reset_sync` 异步置位、同步释放 | [`rtl/regs.sv`](../rtl/regs.sv)、[`rtl/prog1.sv`](../rtl/prog1.sv)、[`rtl/reset_sync.sv`](../rtl/reset_sync.sv) |
> | F5 异步开关无同步去抖 | P1 | 新增 `sync_inputs.sv`：SW[8]/SW[7:0] 两级触发器同步；SW[8] 再做 2^19 拍（约 10.5 ms @50 MHz）去抖；顶层 TB 验证 4 拍毛刺被忽略 | [`rtl/sync_inputs.sv`](../rtl/sync_inputs.sv) |
> | F6 单周期乘法关键路径 | P1 | 组合乘法器替换为 8 拍移位加迭代乘法器 `mul_unit.sv`（50 MHz 下 160 ns，10 Hz 节拍下不可见）；关键路径只剩 11 位饱和加法；MULI 编码/语义不变，原程序二进制兼容（除删除的第 0 条外） | [`rtl/mul_unit.sv`](../rtl/mul_unit.sv)、[`rtl/picoMIPS.sv`](../rtl/picoMIPS.sv) |
> | F7 验证/工程缺失 | P1 | 新增自检 TB（核心 24 组向量 + 顶层 6 组 + 毛刺测试 + 乘法中途复位）、黄金模型穷举、Verilator/Yosys 一键脚本、日志；README 重写；清理 `progMem` 与死文件 | [`tb/`](../tb/)、[`sim/run_verification.ps1`](../sim/run_verification.ps1)、[`docs/logs/`](logs/)、[`README.md`](../README.md) |
> | F8 ALU 冗余 / 假参数化 | P2 | `alu.sv` 精简为单 always_comb 饱和加法器；`mul_unit.sv` 真正按 `W` 参数化；删除 `alucodes.sv` 与无用的 `Fsize`/`SUB` 宏 | [`rtl/alu.sv`](../rtl/alu.sv)、[`rtl/mul_unit.sv`](../rtl/mul_unit.sv)、[`rtl/opcodes.sv`](../rtl/opcodes.sv) |
> | F9 prog1 魔数 / 未用数组 | P2 | 用 localparam 拼接 `{opcode,Rd,Rs,imm}` 编码并逐条注释；删除未用 `progMem`；修正文件头；单一数据源（不再有手写 hex） | [`rtl/prog1.sv`](../rtl/prog1.sv) |
> | F10 注释 / 报告不一致 | P2 | 所有命名与注释重写；`decoder`/`pc`/`MULI` 注释错误已消除；README 明确记录原报告 `(40,40)→X2=80` 应为 `(70,−10)` 并解释 80 的来源 | [`README.md`](../README.md)、各 RTL 文件头 |
>
> **未改变 / 诚实说明**：Quartus 不在本机，故未重新跑 Quartus 的 126 LE 数字或 Fmax；Yosys 通用门统计见 `VERIFICATION.md`（相对原始 RTL：核心 634→**707**，其中首轮优化后为 726、程序压缩 17→16 条/PC 5→4 位后为 709、写总线门控/`led_we` 命名后为 707；ALU 从 433→73，`$mul` 消失，触发器 37→**105**，无锁存器）。面积已 <1%，本工作优先正确性、时序、可靠性与程序可维护性，而非追求最小门数。
>
> **后续工程化（方案 C，已落地）**：程序唯一真源改为 `prog/affine.asm`（符号 label + HOLD 符号目标），由 `tools/asm.py` 生成并校验 `rtl/prog1.sv` 与 `prog/affine.hex`；`tb/iss.py` 解析生成的 ROM 并与 RTL 的每提交 `TRACE` 逐指令比对（PC/opcode/Rd/we/wdata/led_we/LED/sw8/data），负向测试可定位被篡改的 ROM 指令；`ADDI = OUT` 的显示约定写入 README/decoder 注释，decoder 的 `is_addi` 重命名为 `led_we`。HOLD 目标现在是 `WAIT_Y`、`SHOW_X` 这类符号名，不再手写地址数字；PC16 重启指令已由方案 A 的 4 位 PC 回绕消除。详见 `VERIFICATION.md` §2.4–2.6。
>
> **流水化改造（历史，已从工作树移除）**：曾新增面向"每拍一个结果"吞吐目标的 5 级流式仿射引擎 `rtl/pipe/picoMIPS_pipe.sv`（输入 x/y 交替、输出 x2/y2 交替、1 result/clock、延迟 5 拍、纯移位加无 `$mul`）；全 65,536 对输入穷举仿真 131,072 个结果 0 错；Yosys 核心 406 cells / 118 FFs，顶层 561 cells / 170 FFs；Verilator 0 warnings。该实现及 `PIPELINE.md` 现仅存于 git 历史 `f13cc24`。
>
> **通用 ISA 五级流水 CPU（最终工作树保留）**：`rtl/picoMIPS5.sv` 保留全部 5 条指令/编码/数学语义，实现 IF/ID/EX/MEM/WB 五级流水、EX/MEM→EX、MEM/WB→EX、WB→ID 转发、MULI 后紧跟消费者的 1 拍停顿，以及两级流水乘法器（每拍可发起新乘法，II=1，无 `$mul`）。现有 16 条人工程序 6 个向量全部通过；基准程序 15 个 WB 连续 15 拍（IPC=1）、14 条 MULI 连续 14 拍发射（II=1）；定向冒险测试精确命中 2 次停顿，WB bypass/HOLD 分支均通过。Yosys 核 1147 cells / 179 FFs；顶层 1308 cells / 219 FFs；Verilator 双 0 告警。详见 `CPU5.md`。
>
> **工作树整理（最终）**：`rtl/` 现在只保留五级流水 CPU 实现（`rtl/picoMIPS5*.sv` + 共享的 `opcodes.sv`/`alu.sv`/`decoder.sv`/`prog1.sv`/`reset_sync.sv`/`sync_inputs.sv`）；原标量核文件与 `rtl/pipe/` 流式引擎已删除，仅可通过 git 历史查看；对应旧测试脚本、旧日志与 `PIPELINE.md`/`VERIFICATION.md` 也已从工作树移除。当前验证入口为 `sim/run_cpu5_verification.ps1`。


> 审查对象：<https://github.com/XingJiangFelix/picoMIPS_SystemVerilog>（默认分支 `main`，commit `262493c`，2022-05-05，Unlicense）
> 审查方式：通读全部 RTL + 报告 PDF；用周期精确的 Python 行为模型复算全部 65,536 组输入；用开源 EDA 工具做 lint / 综合 / 仿真交叉验证（见 §5）。
> 配套文件：[`rtl_model.py`](rtl_model.py)（RTL 语义模型与统计脚本）、[`alt_review.md`](alt_review.md)（另一份独立评审，侧重数值边界与替换代码，可与本文互相印证）、[`../sim/tb_picoMIPS.sv`](../sim/tb_picoMIPS.sv)（自检测试平台）、[`../sim/verification_notes.md`](../sim/verification_notes.md)（工具验证记录与原始日志索引）。

---

## 0. 结论摘要

这是一个结构清楚、规模很小的教学级 8 位 CPU（9 个 `.sv` 文件、有效 RTL 约 250 行，另有一份 7 页课程报告）。PC → 组合 ROM → 译码 → 4×8 寄存器堆 → 8 位 ALU（加/乘）→ 写回，用 `HOLD` 指令轮询拨码开关 `SW[8]` 实现"人肉握手"，在 DE0 上演示仿射变换
`x2 = 0.75·x1 + 0.5·y1 + 20`，`y2 = −0.5·x1 + 0.75·y1 − 20`。
基本功能是通的（多位队友的仿真与我的模型都确认 `(40,40) → (70,−10)`），但代码里有 **1 个真实的综合隐患（LED 锁存器）、1 个坏掉且没接进顶层的模块（counter.sv）、1 套有偏且会回绕的定点算术**，以及缺失的复位/同步/验证工程。下面按影响排序。

| 优先级 | 编号 | 位置 | 问题一句话 | 建议 |
|---|---|---|---|---|
| **P0** | F1 | [picoMIPS.sv:56-65](../picoMIPS_SystemVerilog/picoMIPS.sv#L56-L65) | `LED` 在 `always_comb` 里只在 `opcode==ADDI` 时赋值，其余路径保持 → **综合出锁存器**，无复位，上电值未知 | 改成带复位的 `always_ff` 输出寄存器；或补全组合默认值 |
| **P0** | F2 | [counter.sv:1-20](../picoMIPS_SystemVerilog/counter.sv#L1-L20) | 分频器被注释成 `clk = fastclk` 的空壳；`count` 只有 1 位；**顶层没有实例化**；`n=24` 也不是注释说的 10 Hz | 用单时钟 + 时钟使能 `tick`（50 MHz → 10 Hz），恢复 `picoMIPS4test` 顶层封装；删除死代码 |
| **P0** | F3 | [alu.sv:9-37](../picoMIPS_SystemVerilog/alu.sv#L9-L37) | `mulResult[14:7]` 是**向 −∞ 截断**（无舍入），误差最大 −1.25 LSB 且系统性偏小；8 位结果**回绕**：`x2` 在非负输入中有 **22.2%** 溢出变负 | 乘积改为四舍五入（`+64` 后取位），并在更宽位宽上累加后一次舍入；输出饱和到 int8 或加宽数据通路 |
| **P1** | F4 | [regs.sv:7-14](../picoMIPS_SystemVerilog/regs.sv#L7-L14)、[picoMIPS.sv:45-46](../picoMIPS_SystemVerilog/picoMIPS.sv#L45-L46) | 寄存器堆与 LED 无复位；4 态仿真上电为 X；`MULI %0,%0,0` 在 4 态下 `X*0=X`，清不掉 X（只是恰好被后面的 INPUT 覆盖） | `gpr`/`LED` 加复位；复位释放同步化；删掉无用的第 0 条"清零"指令 |
| **P1** | F5 | [decoder.sv:8,59](../picoMIPS_SystemVerilog/decoder.sv#L8-L60)、[picoMIPS.sv:26,38,58](../picoMIPS_SystemVerilog/picoMIPS.sv#L26-L58) | 机械开关 `SW[8]`（状态机握手）、`SW[7:0]`（数据）、`SW[9]`（异步复位）**直接进逻辑**，无同步、无去抖 | 2 级触发器同步 + ~10 ms 去抖；复位用"异步置位、同步释放" |
| **P1** | F6 | [picoMIPS.sv:52-59](../picoMIPS_SystemVerilog/picoMIPS.sv#L52-L59)、[alu.sv:11-22](../picoMIPS_SystemVerilog/alu.sv#L11-L22) | 单周期路径 `PC→ROM→译码→MUX→8×8 乘法器→MUX→写回/LED` 全组合；乘法器每拍都翻转 | 多周期乘法（或常量系数移位加）；操作数隔离；`HOLD` 期间用 CE 停拍 |
| **P1** | F7 | 全仓库 | 默认分支**没有任何 testbench**；master 分支的旧 TB 不自检、注释过期、时钟时序与 10 Hz 意图不符；无 `.qsf/.sdc`、无 CI；README 只有一行 | 把自检 TB 合入 main；加 lint/仿真/synthesis 脚本；补 README 与 Quartus 工程 |
| **P2** | F8 | [alu.sv:1-40](../picoMIPS_SystemVerilog/alu.sv#L1-L40) | 两个 `always_comb` 重复译码同一 `func`；`result = a` 是死默认；`addResult/mulResult` 在 else 里清零又立刻被 mux 丢弃；`n` 参数化是假的（硬编码 16、`[14:7]`） | 合并为一个组合块/`assign`；用 `[2*n-1:0]`、`[2*n-2:n-1]`；去掉死分支 |
| **P2** | F9 | [prog1.sv:1-40](../picoMIPS_SystemVerilog/prog1.sv#L1-L40) | 15 位魔数手写二进制；`progMem`（32×16）声明后从未使用；文件头还是 2012 年模板（"reads from file prog.hex"）；master 的旧 `prog.hex` 与 `prog1.sv` 编码不一致 | 写一个小汇编器/编码函数生成 `{op,rd,rs,imm}`；删未用数组；单一数据源；修正文件头 |
| **P2** | F10 | 多处注释/报告 | `decoder.sv:7` "top 2 bits" 实为 3 位；`pc.sv:9` 写 "sync reset" 实为异步；报告写 `(40,40)→X2=80,Y2=−10`，RTL 实际 `(70,−10)`；`HOLDen/PCup/w/func` 命名含糊 | 统一命名与注释；用黄金模型生成报告数字；补 README 的开关映射/操作步骤/预期结果 |

下面逐项给出证据、影响、修改方案与参考代码。

---

## 1. 仓库获取与源码盘点

- 直连 `git clone` 不可用（本机没有 git），改用 Node `fetch` 下载 `codeload.github.com/.../zip/refs/heads/main`（452,319 字节），解压为 `picoMIPS_SystemVerilog/`。**未修改任何原始文件**。
- `main` 共 12 个文件：`picoMIPS.sv`（顶层，67 行）、`decoder.sv`（68）、`alu.sv`（40）、`regs.sv`（23）、`pc.sv`（19）、`prog1.sv`（40）、`counter.sv`（20）、`opcodes.sv`、`alucodes.sv`、`README.md`、`LICENSE`、`6234Report_xj.pdf`（7 页）。
- **`master` 分支（`f9ae77d`）还有一套更早的开发目录** `test_picoMIPStest5.4/`：含 `test_picoMIPStest.sv`（testbench）、`picoMIPS4test.sv`（DE0 顶层，实例化 `counter`+`picoMIPS`）、`prog.hex`、`picoMIPS2.0.zip`，以及一个与 `main` 完全相同的 `picoMIPS/` 子目录。`main` 是整理后的最终提交，但把验证资产和顶层封装都留在了 `master`。审查以 `main` 为准，`master` 的旧文件作为佐证/反例引用。
- 报告信息：ELEC6234（南安普顿大学）课程项目，Altera DE0（Cyclone III EP3C16F484），综合成本 126 LE（<1%），示例输入 `X1=40, Y1=40`。

### 1.1 数据通路

```
 SW[9] ──reset──► pc(5b) ──PCout──► prog1 (组合 ROM 18×15b) ──I[14:0]──► decoder
                    ▲  PCup / BranchAddress=I[4:0]                              │ func,imm,writeSelect,w
                    └──────────────────────────────────────────────────────────┤
 regs: 4×8b, 双读口 Rd/Rs ──► ALU(a=Rs, b=imm? I[7:0] : Rd) ──result──► Wdata mux ──► gpr[Rd]
 SW[7:0] ───────────────────────────────────────────────────────────────►┘ (INPUT 时)
 result ──(opcode==ADDI 时直通)──► LED[7:0]   ← ★ 锁存器
```

### 1.2 指令格式（已逐条解码核对）

`I[14:12]` opcode，`I[11:10]` Rd，`I[9:8]` Rs，`I[7:0]` imm。`HOLD` 特殊：`I[7]` 为条件极性 `a`，`I[4:0]` 为跳转目标，`I[6:5]` 未用；当 `a == SW[8]` 时 `PCup=0`，`PC ← target`；否则 `PC ← PC+1`。

| opcode | 助记符 | 行为（RTL 实际语义） | 使用的立即数 |
|---|---|---|---|
| `000` | `INPUT` | `gpr[Rd] ← SW[7:0]`（`writeSelect=1, w=1`） | — |
| `001` | `ADD` | `gpr[Rd] ← Rs + Rd`（`a=Rs`, `b=Rd`，8 位回绕） | — |
| `010` | `ADDI` | `gpr[Rd] ← Rs + imm8`（`a=Rs`, `b=I[7:0]`，8 位回绕）；同时 `LED ← result` | int8 |
| `011` | `MULI` | `gpr[Rd] ← (Rs × imm8) >>> 7`（取乘积 bits[14:7]） | Q0.7：`0x60=0.75`、`0x40=0.5`、`0xC0=−0.5` |
| `100` | `HOLD` | 见上；`w=0`，不写寄存器 | `a=I[7]`, target=`I[4:0]` |
| `101/110/111` | — | `default: ;` → 当 NOP（PC+1，不写） | — |

### 1.3 `prog1.sv` 的 18 条程序（全部注释与字段一致）

| PC | 编码 `op Rd Rs imm` | 含义 | 备注 |
|---|---|---|---|
| 0 | `011 00 00 00000000` | `MULI %0,%0,0` | 注释"clear %0"；**实际冗余**（见 F4） |
| 1 | `100 ... 0000001` | `HOLD a=0, →1` | SW8=1 才放行（等 x1） |
| 2 | `000 00 00 00000000` | `INPUT %0` | 采 `SW[7:0]` 为 x1 |
| 3 | `100 ... 10000011` | `HOLD a=1, →3` | SW8=0 才放行（x1 锁存） |
| 4 | `100 ... 00000100` | `HOLD a=0, →4` | 等 y1 |
| 5 | `000 01 00 00000000` | `INPUT %1` | 采 y1 |
| 6 | `100 ... 10000110` | `HOLD a=1, →6` | 等 SW8 回落 |
| 7 | `011 10 00 01100000` | `MULI %2,%0,0.75` | `%2 = 0.75·x1` |
| 8 | `011 11 01 01000000` | `MULI %3,%1,0.5` | `%3 = 0.5·y1` |
| 9 | `001 10 11 00000000` | `ADD %2,%3` | `%2 = %2+%3` |
| 10 | `010 10 10 00010100` | `ADDI %2,%2,20` | `LED ← x2`，PC=11 处停住显示 |
| 11 | `100 ... 00001011` | `HOLD a=0, →11` | SW8=1 才放行（进入 y2 计算） |
| 12 | `011 10 00 11000000` | `MULI %2,%0,−0.5` | |
| 13 | `011 11 01 01100000` | `MULI %3,%1,0.75` | |
| 14 | `001 10 11 00000000` | `ADD %2,%3` | |
| 15 | `010 10 10 11101100` | `ADDI %2,%2,−20` | `LED ← y2`，PC=16 处停住显示 |
| 16 | `100 ... 10010000` | `HOLD a=1, →16` | 等 SW8 回落 |
| 17 | `100 ... 00000000` | `HOLD a=0, →0` | SW8=0 时回到 0 重新开始 |

**握手序列**：`SW9=0` 复位 → 放开 SW9（PC 0→1 停）→ 置 `SW[7:0]=x1`、拨高 `SW8` → 采 x1 → 拉低 SW8 → 置 `y1`、拨高 SW8 → 采 y1 → 拉低 SW8 → 自动算完 x2 并停在 PC=11 显示 → 拨高 SW8 → 算完 y2 停在 PC=16 显示 → 拉低 SW8 → 回 PC=0 重新开始。`SW8` 每拨动一次 1→0→1，等价于推进状态机一步。

---

## 2. 详细发现与修改方案

### F1（P0）`LED` 被综合成锁存器

**证据** [picoMIPS.sv:56-65](../picoMIPS_SystemVerilog/picoMIPS.sv#L56-L65)：

```systemverilog
always_comb
    begin
        Wdata = (writeSelect ? SW[7:0] : result);
        alub  = (imm ? I[7:0] : Rd);
        BranchAddress = I[Psize-1:0];
        if (I[Isize-1:Isize-3] == 3'b010 )   // ADDI display
            LED [7:0] = result;              // ← 其他分支没有给 LED 赋值
    end
```

`LED` 在 `always_comb` 中只在 `opcode==ADDI` 时被赋值，其余时间不赋值 → 按 SystemVerilog 语义必须保持旧值，综合工具推断出 **电平敏感锁存器**（enable = `opcode==ADDI`，D = `result`）。后果：

- 上电/复位后、第一次执行到 `ADDI`（PC=10）之前 `LED` 是未知值（4 态仿真为 X，硬件上依赖上电初值）；
- 锁存器在 `opcode==ADDI` 期间透明，`result` 由乘法/加法组合逻辑产生，翻转过程中的毛刺会直接出现在 LED 上；
- 锁存器不在同步时序路径上，静态时序分析只能按普通组合路径约束，不利于收敛；综合/verilator lint 会报 latch 警告（见 §5）；
- 这是"用组合逻辑模拟显示保持"的写法，在可综合 RTL 里属于典型的 bad practice。

**修改**：把 LED 当作输出寄存器，只在需要显示的那一拍（或带 CE 时的那一拍）更新：

```systemverilog
// picoMIPS.sv
always_ff @(posedge clk or negedge reset_n) begin
    if (!reset_n)                       LED <= '0;
    else if (led_update)                LED <= result;   // led_update = (opcode == `ADDI)（若有 tick：&& tick）
end
// 其余组合逻辑只保留 Wdata / alub / BranchAddress 的赋值
```

若必须保持纯组合，则两个分支都要赋值，例如 `LED = (opcode == `ADDI) ? result : 8'h00;`（无锁存器，但非 ADDI 期间会熄灭，不是原行为）。**推荐前者**。加上复位后，显示值在复位期间为 0，仿真不再有 X。

---

### F2（P0）`counter.sv` 是坏掉的空壳，且顶层根本没接它

**证据** [counter.sv:1-20](../picoMIPS_SystemVerilog/counter.sv#L1-L20)：

```systemverilog
module counter #(parameter n = 24) //clock divides by 2^n, adjust n if necessary
  (input logic fastclk, output logic clk);
//logic [n-1:0] count;
logic count;                     // ← 只有 1 位
/*always_ff @(posedge fastclk) ... count <= count + 1'b1;
//assign clk = count[n-1];
       clk <= count;
    end*/
always_comb begin
  clk = fastclk;                 // ← 现在是直通线
end
endmodule
```

问题叠加：

1. 实际有效的 RTL 只剩 `clk = fastclk`，分频功能整体被注释；`count` 还被改成 1 位（注释里却用 `count[n-1]`，原样取消注释都无法通过编译）。
2. `picoMIPS.sv` 里**没有任何 `counter` 实例**，顶层直接拿 `clk` 当"10 Hz 时钟"；而 `main` 也没有实例化 counter 的顶层。`master` 的 `picoMIPS4test.sv` 才有 `counter count (.fastclk,.clk)` 和 `picoMIPS myDesign (...)`。仓库把报告 Fig.9 的测试顶层漏掉了。
3. 分频比自相矛盾：注释说 10 Hz、`n=24`，DE0 的 50 MHz 经 2^24 分频是 **2.98 Hz**，不是 10 Hz（要 10 Hz 得除 5,000,000；2^22≈11.9 Hz、2^23≈5.96 Hz）。
4. 即使恢复，用"计数器输出当新时钟"驱动 PC/寄存器属于**门控/衍生时钟**：需要额外时钟约束，且时钟偏斜/毛刺直接进时序单元。正确做法是**单时钟域 + 时钟使能**。
5. `counter.sv` 在 `main` 中不被任何模块引用，等于死文件；综合顶层 `picoMIPS` 时会被直接忽略，所以报告里"counter 输出接入 picoMIPS"的说法与交付代码不符。

**修改**：改为参数化的单周期 tick 发生器，并把它作为 CE 传进数据通路；同时补回顶层封装（DE0 50 MHz → 10 Hz 节拍）：

```systemverilog
// tick_gen.sv —— 单时钟域，50 MHz → 10 Hz 单周期 tick
module tick_gen #(parameter int unsigned CLK_HZ = 50_000_000, TICK_HZ = 10)
  (input  logic clk, reset_n, output logic tick);
    localparam int unsigned DIV = CLK_HZ / TICK_HZ;        // 5_000_000
    localparam int unsigned CW  = $clog2(DIV);
    logic [CW-1:0] cnt;
    always_ff @(posedge clk or negedge reset_n)
        if (!reset_n)                cnt <= '0;
        else if (cnt == CW'(DIV-1))  cnt <= '0;
        else                         cnt <= cnt + 1'b1;
    assign tick = (cnt == CW'(DIV-1));
endmodule

// picoMIPS4test.sv（DE0 顶层）
module picoMIPS4test (input logic fastclk, input logic [9:0] SW, output logic [7:0] LED);
    logic tick;
    tick_gen #(.CLK_HZ(50_000_000), .TICK_HZ(10)) u_tick (.clk(fastclk), .reset_n(SW[9]), .tick(tick));
    picoMIPS u_cpu (.clk(fastclk), .ce(tick), .reset_n(SW[9]), .SW(SW), .LED(LED));
endmodule
```

`pc`、`regs`、LED 全部改用 `if (ce)` 更新（PC 的复位仍可异步，见 F5）。这样只用一个全局时钟，没有衍生时钟；`HOLD` 停顿时寄存器可以真正停拍，功耗也更低。若不想加 CE，也可保留原始 10 Hz 方波方案，但至少要把 `count[n-1]` 修对、`n` 取对、并在 `.sdc` 里 `create_generated_clock`。**不推荐**后者。

---

### F3（P0）定点算术：系统性向下截断 + 8 位回绕溢出

**编码约定**：立即数是 Q0.7 小数（`imm/128`）。`0.75 → 0x60 (96)`、`0.5 → 0x40 (64)`、`−0.5 → 0xC0 (−64)` 都是精确表示；`0.75·x` 用 `x·96`，`0.5·y` 用 `y·64`。RTL 中 `mulResult = a*b` 是 16 位有符号积，`result = mulResult[14:7]` 等价于 `floor(product/128)`（算术右移 7 位后取低 8 位），对负数向 −∞ 取整。

**两个独立问题**：

**(a) 无舍入 → 系统性负偏差。** 每个乘积都向下取整，两个乘积的误差同向叠加：单乘积误差 ∈ (−1, 0]，两个乘积之和误差 ∈ (−2, 0]，但受精确值网格限制，实测整数输入下总误差落在 **[−1.25, 0]**，且绝大多数非 4 的倍数输入都有 −0.25～−1.25 的误差。表格（`review/rtl_model.py` 输出，已与仿真对照，见 §5）：

| x1 | y1 | 精确值 (x2, y2) | RTL 输出 (x2, y2) | 误差 (x2, y2) | 说明 |
|---:|---:|---|---|---|---|
| 40 | 40 | (70.00, −10.00) | **(70, −10)** | (0, 0) | 报告写 (80,−10) 有误；4 的倍数恰好无误差 |
| 48 | 48 | (80.00, −8.00) | (80, −8) | (0, 0) | 若报告想写 80，输入应对应 48/48 |
| 41 | 41 | (71.25, −9.75) | (70, −11) | **−1.25, −1.25** | 非 4 倍数即偏 |
| 1 | 1 | (21.25, −19.75) | (20, −21) | −1.25, −1.25 | |
| 10 | 20 | (37.50, −10.00) | (37, −10) | −0.50, 0 | `0.75·10=7.5→7` |
| 20 | 10 | (40.00, −22.50) | (40, −23) | 0, −0.50 | `0.75·10=7.5→7`，`−0.5·20=−10`，`7−10−20=−23` |
| 3 | 5 | (24.75, −17.75) | (24, −19) | −0.75, −1.25 | |
| −1 | −1 | (18.75, −20.25) | (18, −21) | −0.75, −0.75 | 负数同样向下偏 |
| 127 | 127 | (178.75, 11.75) | **(−78, 11)** | −256.75, −0.75 | x2 溢出回绕 |
| 100 | 100 | (145.00, 5.00) | **(−111, 5)** | −256, 0 | x2 溢出回绕 |
| 127 | −128 | (51.25, −179.50) | (51, **76**) | −0.25, +255.5 | y2 溢出回绕 |
| −128 | −128 | (−140.00, −52.00) | (**116**, −52) | +256, 0 | x2 溢出回绕 |

穷举 65,536 组有符号输入（模型输出）：

- `x2` 误差分布：`−1.25`(7737)、`−1.0`(7724)、`−0.75`(15448)、`−0.5`(15461)、`−0.25`(7711)、`0`(7737) —— 即 **61,818 组（94.3%）**有 (−1.25,0] 内的向下偏差；其余 3,718 组（5.67%）出现 ±256 量级的回绕误差。`y2` 类似：61,712 组（94.2%）有偏，3,824 组（5.84%）回绕。
- **非负输入 x1,y1 ∈ [0,127]**（最常用的像素/坐标场景）：`y2 ∈ [−83.5, 75.25]` 恒在 int8 内（0% 溢出）；但 `x2 ∈ [20, 178.75]` 有 **3,640/16,384 = 22.2%** 的输入超过 127，LED 会显示成负数（如 (100,100)→−111）。这在实际演示中很危险：输入稍大，符号位直接翻掉。
- **更隐蔽的边界翻转**：即使精确结果明明在 int8 内，floor 也可能把它推到 −128 以下再回绕成 +127。穷举发现这样的 in-range 翻转共 **43 个输出**（x2 8 个、y2 35 个）：例如 `(−127,−105)`：精确 x2 = −127.75（合法），RTL 算 `floor(−95.25)+floor(−52.5)+20 = −96−53+20 = −129 → +127`；`(−126,−107)` 精确 x2 = −128.0（合法下界），RTL 同样得 +127。这类"输入不大却突然变 +127"的符号翻转靠限制输入范围都很难完全避免，只有加宽/舍入才能根治。
- 精确真值超出 int8 的输入对：x2 3,848 个、y2 3,822 个、并集 **7,670/65,536 = 11.7%**（两个输出不会同时越界）。粗略说，`|x1|,|y1| ≲ 85` 时两个精确结果都落在 int8 内（85 时 x2 最大 126.25；86 时 127.5 已越界）。
- 上面的统计由我的模型穷举得出；另一份独立评审 [`alt_review.md`](alt_review.md) 用独立编写的模型得到同样的 7,670 / 43 两个数字，可互相印证。

**(b) 8 位回绕溢出。** 中间和与最终结果都在 8 位里做模 256 加法。由于补码加法模运算的结合性，最终只取决于精确结果是否超出 [−128,127]；超过就回绕成符号相反的"错误量级"数，而不是饱和到边界。

**修改方案（由浅入深）**：

1. **一行级舍入（最小改动）**：在移位前加半个 LSB。
   ```systemverilog
   localparam logic signed [15:0] HALF = 16'sd64; // 2^(7-1)
   logic signed [15:0] mulRounded;
   always_comb mulRounded = mulResult + HALF;
   // result = mulRounded[14:7];
   ```
   这样每个乘积误差 ≤0.5，但两乘积独立舍入后误差仍可达 ~1 LSB（同向时）。`(41,41)` 会得到 (72,−9)（精确 71.25,−9.75），方向从"总向下偏"变为"四舍五入"；不算最优但已消除 −1.25 的系统偏差。
2. **推荐：更宽累加 + 最后只舍入一次。** 数学上 `x2 = round((3x+2y)/4) + 20`、`y2 = round((−2x+3y)/4) − 20`。用 11～12 位有符号中间量一次算完再舍入：
   ```systemverilog
   logic signed [10:0] ax, ay;   // 3x+2y ∈ [−640, 635]，11 位足够
   // 在 ALU/数据通路中保留 Q7 小数：
   // x2_q7 = 96*x + 64*y + (20 << 7);  y2_q7 = -64*x + 96*y - (20 << 7);
   // 最后统一 (acc + 64) >>> 7，再做饱和
   ```
   模型验证：单次舍入后与精确值误差 ≤0.5 LSB（相对精确值 −0.25～+0.5，舍入半值向上），max |误差| 从 1.25 降到 0.5。代价是 GPR/累加器位宽从 8 位增到 11～12 位（4 个寄存器多 12～16 个 FF，几乎无成本）。
3. **溢出处理**：把最后写回/显示的结果做有符号饱和（`>127→127`、`<−128→−128`），或把数据通路加宽到 10～12 位并在 LED 上钳位。对"坐标变换"语义，饱和/加宽比模回绕合理得多。若课程要求严格保持 8 位 ISA，则至少加饱和并在 README 说明可表示输入范围。
4. **针对常量系数特化**（可选，见 F6）：系数只有 `0.75/0.5/−0.5/0.75`，根本不需要通用乘法器：`0.75x = (3x)>>>2`、`0.5y = y>>>1`、`−0.5x = (−x)>>>1`，用移位加即可得到与 `round((3x+2y)/4)` 等价的精确结果，同时去掉乘法器面积/关键路径。

> 注意：若只做 `+64` 舍入但仍在 8 位里累加，溢出回绕问题依旧；两项要一起改。

---

### F4（P1）缺少复位 / 上电 X / 第 0 条清零指令是无效的

**证据**：

- [regs.sv:7-14](../picoMIPS_SystemVerilog/regs.sv#L7-L14)：`gpr[3:0]` 无复位，`always_ff @(posedge clk) if (w) gpr[Rdno] <= Wdata;`；模块端口里的 `reset` 被注释（`//reset`），顶层 [picoMIPS.sv:46](../picoMIPS_SystemVerilog/picoMIPS.sv#L46) 也把 `.reset(SW[9])` 注释掉了。显然作者想过接复位但最终没启用。
- LED 是锁存器且无复位（F1）。
- [prog1.sv:17](../picoMIPS_SystemVerilog/prog1.sv#L17) 第 0 条 `MULI %0,%0,0` 注释为 "clear %0"：在 4 态仿真里 `X × 0 = X`，**它清不掉未知态**；硬件上只是恰好把 `%0` 写成 0。更关键的是：`%0` 和 `%1` 在第一次被读之前一定会先后被 PC=2、PC=5 的 `INPUT` 覆盖，所以这条指令对功能**完全冗余**，只多占 1 条 ROM 和 1 个周期。

**实际影响（要客观）**：我用 `regs = X` 的 4 态模型跑完整流程，`(40,40)` 仍得到 `LED x2=70, y2=−10`，因为 `%0/%1` 先被 INPUT 写入了确定值；真正会看到 X 的是**第一次 ADDI 之前的 LED 输出**，以及复位后尚未用到的 `%2/%3`。Cyclone III 的寄存器有 GSR 上电清零，板子上大概率"看起来正常"，但这是依赖器件特性的侥幸，换器件/换流程/做形式验证就会暴露。

**修改**：

```systemverilog
// regs.sv
always_ff @(posedge clk or negedge reset_n)
    if (!reset_n) begin
        for (int i = 0; i < 4; i++) gpr[i] <= '0;
    end else if (w) gpr[Rdno] <= Wdata;
```

顶层恢复 `reset_n = SW[9]` 到 `pc`、`regs`、LED（以及 `tick_gen`）；`prog1.sv` 删除第 0 条指令并相应重定位/重编码（或至少注释说明它并非可靠清零）。`SW[9]` 的复位释放要同步化（F5）。

---

### F5（P1）异步机械开关直接进状态机/数据/复位，无同步无去抖

**证据**：

- [decoder.sv:8,59](../picoMIPS_SystemVerilog/decoder.sv#L59)：`if (HOLDen == Switch8) PCup = 1'b0;`，`Switch8` 直接接 `SW[8]`；`HOLDen` 接 `I[7]`。`SW[8]` 是状态机的推进条件，等同 `enable/valid`。
- [picoMIPS.sv:58-59](../picoMIPS_SystemVerilog/picoMIPS.sv#L58-L59)：`Wdata = writeSelect ? SW[7:0] : result`，`SW[7:0]` 直接进寄存器 D 端；`SW[9]` 直接进 `pc` 的异步复位端（[pc.sv:7](../picoMIPS_SystemVerilog/pc.sv#L7)）。

**风险**：

- DE0 的拨码开关是机械触点，切换时有毫秒级抖动。`SW[8]` 的毛刺可能被采样成多次有效跳变；在 50 MHz 下几乎必然采到抖动，在作者的 10 Hz 方案下也只是"大概率躲过"。一旦在 `PC=16 (HOLD a=1)` 附近抖回高电平，PC 可能错位到 17 之后并意外重启流程；在 `PC=1/4` 处抖动则可能把错误的 `SW[7:0]` 采进寄存器。
- `SW[7:0]` 与时钟异步，直接进 `gpr` 的 D 端没有建立/保持保证，可能采到亚稳态；虽然人手速度慢，但形式上不干净。
- `SW[9]` 作为异步复位，释放沿若落在时钟沿附近会违反 recovery/removal；应"异步置位、同步释放"，或直接做同步复位。

**修改**：

```systemverilog
// 2-FF 同步 + 简单去抖（每个开关一份；或至少给 SW8/SW9）
logic [1:0] sw8_sync;  logic [7:0] sw8_cnt;
always_ff @(posedge clk or negedge reset_n) ...
// 当同步后的电平连续稳定 ~2^N 拍（50MHz 下 N=20 ≈ 21ms）才更新 debounced 值
```

最少也应加 2 级同步器（`(* ASYNC_REG = "TRUE" *)`）并去抖 `SW[8]`、`SW[9]`；`SW[7:0]` 在 `SW[8]` 稳定且被确认后再采样。若保持原 10 Hz 时钟，100 ms 的采样间隔天然滤掉抖动，但同步器仍应保留，且 **不应** 在 README 里把"能用"当作"可靠"。

---

### F6（P1）单周期组合乘法器压在关键路径上；乘法器每拍翻转

**证据** [picoMIPS.sv:52-59](../picoMIPS_SystemVerilog/picoMIPS.sv#L52-L59)、[alu.sv:11-22](../picoMIPS_SystemVerilog/alu.sv#L11-L22)：`result` 完全由组合逻辑从 `PCout` 一路算到 `Wdata` 和 `gpr` 的 D 端，中间没有任何寄存器。最长路径：`PC → prog1 case mux → 译码 → imm/Rd mux → 8×8 有符号乘法器 → 16→8 截位 → result mux → Wdata mux → gpr setup`（另一分支到 LED 锁存器使能/D）。`always_comb` 里 `mulResult = a*b` 不依赖 `func` 是否真的需要乘法——加法指令期间乘法器照常跟随操作数翻转，动态功耗白花。

**判断**：在 DE0 的 50 MHz（20 ns 周期）下，8×8 组合乘法 + 这些 mux 大概率能收敛，但报告只给了 126 LE**面积**，没有给 Fmax/时序余量，属于未验证项；在教学项目中这不是"错误"，但确实是最值得做的微架构优化点。由于本设计是人手拨开关的速度，**增加多周期延迟零代价**。

**可选优化（按性价比）**：

1. **多周期乘法（最小改动，保留通用 MULI）**：`MULI` 拆成 2 拍（拍 1 锁存操作数/或只做部分积，拍 2 写回），或让 `func==RMUL` 时拉低 `PCup` 并置 `busy`，用 2～8 拍移位加完成。关键路径缩短为"加法器 + 移位"，乘法不再与取指/译码/写回同拍。`HOLD` 已有停拍机制，加一个 `busy` 复用即可。
2. **常量系数移位加（去掉乘法器）**：程序只需 `0.75x、0.5y、−0.5x、0.75y`。在 ALU 里按 `func`/系数特判：
   - `0.75·v = (v + (v<<1)) >>> 2`（3v/4，精确向下取整，再统一舍入）
   - `0.5·v = v >>> 1`；`−0.5·v = (64-bit) (−v) >>> 1`
   通用 `MULI` 可保留给其他立即数，或把 ISA 收窄为"系数乘"（2 bit 编码四种系数），面积/时序/功耗都会明显好于 8×8 乘法器。代价是 ISA 通用性下降——需要按课程要求取舍。
3. **操作数隔离**：`mul_a = func==`RMUL ? a : '0; mul_b = ...`，避免加法指令时乘法器内部翻转。
4. **流水化**：IF/ID 寄存指令，EX 写回；对这个只有 18 条指令、人手交互的 CPU 属于过度设计，不建议。
5. **停拍省电**：`HOLD` 停顿的几十毫秒里 PC/寄存器保持，但组合逻辑仍随 SW 输入翻转；有了 CE 后可进一步门控。功耗在 10 Hz 人机交互下微不足道，优先级低。

**关于面积**：报告称 126 LE、<1% 资源。这个量级下面积已经不是瓶颈，**不建议**为了再省几十个 LE 而牺牲可读性；移位加的主要收益在时序与功耗，以及去掉"通用乘法器"这一与算法不匹配的重装备。若课程评分含"资源优化"，可用 Quartus 综合报告（LE/寄存器/Fmax）对比改前改后，用数据说话。

---

### F7（P1）验证与工程化缺失

**现状**：

- `main` 分支**没有 testbench、没有波形脚本、没有 Quartus 工程文件（.qsf/.sdc/.qpf）、没有 Makefile/CI、没有 prog.hex**。git clone 下来无法直接复现报告里的仿真或上板。
- `master` 的旧开发目录里才有 `test_picoMIPStest.sv` + `picoMIPS4test.sv` + `prog.hex`。该 TB 的问题：
  - `initial begin fastclk=0; forever #1ns fastclk=~fastclk; end` → 周期 2 ns（500 MHz），与注释"50 MHz Altera DE0 clock"不符；`SW` 每 10 ns 变一次，而设计意图是 10 Hz 慢时钟（100 ms/拍）。配上被掏空的 `counter`（`clk=fastclk`）只是让 CPU 跑在 500 MHz 上碰巧能握手，**并不是真实硬件时序**；若恢复真正的 2^24 分频，10 ns 的激励根本等不到一个慢时钟沿。
  - 没有 `$display/$monitor/$fatal/$finish`、没有期望值比对——不是自检测试，只能肉眼看波形。报告 Fig.2/4 的"验证"是靠 ModelSim 波形人工判读。
  - 注释与激励不符：`//X1=5 Y1 = -5, expect X2 = 20, Y2 = -27`，实际驱动的是 `SW=10'b1100101000`（SW[7:0]=0x28=40，即 x1=y1=40），40/40 的期望是 (70,−10)。注释里的 (20,−27) 恰好是 (5,−5) 在 RTL floor 语义下的结果（理想公式为 21.25, −26.25），说明这段注释是旧版激励留下的、没随激励更新。
  - 只测了 (40,40) 两组相同输入，没有负数、非 4 倍数、溢出边界、复位中途、SW8 上电为高等用例。
- `master` 的 `prog.hex` 已过期：文件头写"n = 8 bits, Isize = 16+n = 24 bits / 6b opcode, 5b %d, 5b %s"（与 15 位格式不符）；且 ADDI 两行写成 `2814 // 010_10_00_...`、`28EC // 010_10_00_...`（Rs=00），注释却写 `ADDI %2,20`。`prog1.sv` 里已修正为 `010 10 10 ...`（Rs=%2）——两处编码不一致，留作陷阱。
- `README.md` 只有 107 字节一句话，没交代：怎么拨开关、SW9 低有效复位、SW8 握手方向、输入范围、期望输出、如何综合/上板。

**建议**：

1. 把本次产出的自检 TB（[`sim/tb_picoMIPS.sv`](../sim/tb_picoMIPS.sv)）合入仓库 `tb/`，覆盖：`(40,40)`、`(48,48)`、`(41,41)`、`(1,1)`、`(0,0)`、`(127,127)`、`(100,100)`、`(127,−128)`、`(−128,−128)`、`(100,−100)`；复位中途断言；SW8 在复位释放时已为高；两次连续运算背靠背。每个用例同时打印"RTL 期望（floor 模型）"和"理想实数公式"，避免再出现报告里的手算错误。
2. 写一个黄金参考模型（Python 或 SV function），CI 里跑 `iverilog/verilator + 模型对比`；另加 `verilator --lint-only -Wall` 和 `yosys` 综合门禁。
3. 补 Quartus `.qsf`（器件 EP3C16F484、引脚分配、SDC 约束）或至少把 `.qsf/.sdc` 放 `fpga/`；README 写明"顶层模块是 `picoMIPS4test`，`picoMIPS` 只是核心"（或者把 `counter` 真正接进 `picoMIPS`）。
4. 清理/合并 `master` 的旧文件：删除过期 `prog.hex` 与重复的 `picoMIPS/` 副本，或者把 `prog.hex` 用脚本从汇编源重新生成并校验。旧 `picoMIPS2.0.zip` 是二进制归档，不应作为源码来源留在仓库里。

---

### F8（P2）`alu.sv` 写法冗余、参数化名不副实

**证据** [alu.sv:3-39](../picoMIPS_SystemVerilog/alu.sv#L3-L39)：

```systemverilog
logic signed [n-1:0] addResult;
logic signed [15:0]  mulResult;      // ← 硬编码 16，与 n 无关
always_comb begin
    if (func == `RMUL) mulResult = a*b; else mulResult = 0;
    if (func == `RADD) addResult = a+b; else addResult = 0;
end
always_comb begin
    result = a;                       // ← func 只有 0/1，case 已全覆盖，这行是死默认
    case (func)
      `RADD: result = addResult;
      `RMUL: result = mulResult[14:7]; // ← 硬编码 n=8 的 7 位小数
    endcase
end
```

- 两个 `always_comb` 对同一个 1 位 `func` 做了两遍选择；`else` 里把 `addResult/mulResult` 清 0，紧接着又被 `case` 丢掉，多出无意义逻辑（综合器多半会优化，但代码意图混乱）。
- `result = a` 默认值不可达（`func` 是 1 位，`RADD/RMUL` 恰好覆盖 0/1）；若将来 `func` 变宽（如加 SUB），默认值会让非法编码静默变成"直通 a"，应显式 `default: result = '0;` 或加 `unique case` + 断言。
- `parameter n` 是假参数化：`mulResult` 固定 16 位、截位固定 `[14:7]`，改成 `n=16` 立刻错。要么删掉参数固定 8 位，要么真正参数化：`logic signed [2*n-1:0] mulResult; ... mulResult[2*n-2:n-1]`（对 n=8 即 `[14:7]`）。

**精简参考**（若坚持单周期 + 通用乘法；带 F3 的舍入）：

```systemverilog
module alu #(parameter int n = 8) (
    input  logic signed [n-1:0] a, b,
    input  logic                func,
    output logic signed [n-1:0] result
);
    localparam int PW = 2*n;
    logic signed [PW-1:0] prod, prod_r;
    logic signed [n:0]    sum;
    always_comb begin
        prod   = a * b;                              // 仅当 RMUL 有效
        prod_r = (prod + (PW'(1) << (n-2))) >>> (n-1); // Q(n-1) 四舍五入
        sum    = {a[n-1], a} + {b[n-1], b};          // n+1 位防回绕（可选饱和）
        unique case (func)
            `RADD: result = sum[n-1:0];
            `RMUL: result = prod_r[n-1:0];
            default: result = '0;
        endcase
    end
endmodule
```

（是否需要饱和见 F3；`sum[n-1:0]` 仍是回绕，仅做了位宽透明化。）

---

### F9（P2）`prog1.sv`：魔数、未用数组、过期文件头

**证据** [prog1.sv:1-40](../picoMIPS_SystemVerilog/prog1.sv#L1-L40)：

- L1-L8 文件头写 "reads from file prog.hex / Author: tjk / Last rev. 24 Oct 2012"——是课程模板遗留，实际实现是硬编码 `case`，不读文件，作者也对不上。
- L10-L11：`logic [Isize:0] progMem[(1<<Psize)-1:0];` 声明了一块 **32×16 位** 的数组，从未被读或写；宽度还比指令多 1 位（`[Isize:0]` = 16 位 vs `Isize`=15）。综合会优化掉，但 lint 报 unused，读者也会误以为 ROM 是数组。
- L17-L38：18 条 15 位二进制字面量靠人肉拼装，容易抄错（`master` 的旧 `prog.hex` 已经出现过 Rs 字段抄错）；注释虽都对，但维护成本高。
- 只有 18/32 个地址有定义；`default` 返回 `HOLD a=0, target=0`，对越界 PC 是安全的（会回到 0），这点是好的；但 opcode `101/110/111` 在译码器里被静默当 NOP，没有非法指令处理，建议至少注释说明或加 `default: $error`（不可综合部分放 `ifndef SYNTHESIS`）。

**建议**：

```systemverilog
// 方案 A：保留 case，但用函数/宏做字段拼接，去掉魔数
function automatic logic [14:0] enc(input logic [2:0] op, input logic [1:0] rd, rs,
                                    input logic [7:0] imm);
    return {op, rd, rs, imm};
endfunction
// 0: MULI %0,%0,0  -> 已删除；从 INPUT %0 开始
localparam logic [14:0] P_INPUT0 = enc(`INPUT, 2'd0, 2'd0, 8'h00);

// 方案 B：真正用 ROM 数组 + $readmemh，与汇编/脚本生成的文件分离
logic [14:0] rom [0:31];
initial $readmemh("prog.hex", rom);
assign I = rom[address];
```

并把 `prog.hex`（正确版本）交给仓库，由一个 `asm.py` 生成；这样指令编码只有一处真源。`master` 里那份过期 `prog.hex` 应删除或重新生成。删掉 `progMem` 未用声明，修正文件头。

---

### F10（P2）注释、命名、报告数字等一致性问题

| 位置 | 现状 | 应为 |
|---|---|---|
| [decoder.sv:7](../picoMIPS_SystemVerilog/decoder.sv#L7) | `input logic [2:0] opcode, // top 2 bits of instruction` | 3 位（bits 14:12） |
| [pc.sv:9](../picoMIPS_SystemVerilog/pc.sv#L9) | `if (!reset) // sync reset`，但敏感表是 `posedge clk or negedge reset` | 异步复位；建议注释改 async，并做同步释放 |
| [picoMIPS.sv:1](../picoMIPS_SystemVerilog/picoMIPS.sv#L1) | `// 10Hz clock`，实际没有分频，`counter` 未接 | 顶层是核心，时钟由外部决定；或接 CE tick |
| [picoMIPS.sv:2](../picoMIPS_SystemVerilog/picoMIPS.sv#L2) | `// master reset (active low push button)` 已注释；实际复位接 `SW[9]` 拨码 | 写明 SW9=0 复位；按键还是拨码说清楚 |
| [decoder.sv:8](../picoMIPS_SystemVerilog/decoder.sv#L8) | `HOLDen`、`Switch8` | `holdPolarity`(=`I[7]`)、`sw8`(同步后) 更达意；`HOLDen` 并不是 enable |
| [pc.sv:2,15](../picoMIPS_SystemVerilog/pc.sv#L15) | `PCup`、`else if (!PCup)` 冗余（`PCup` 为 0 就是 branch） | `pc_inc`；`else PCout <= BranchAddress;` |
| [alu.sv:1-2,27,34](../picoMIPS_SystemVerilog/alu.sv#L27) | `func` 1 位、`RADD/RMUL`；`addResult` 命名尚可 | 可保留；若扩展指令建议用 `typedef enum logic [1:0]` |
| [opcodes.sv:14](../picoMIPS_SystemVerilog/opcodes.sv#L14) | `// MUL %d  %d imm;  %d = %d*imm` | 实际是 `%d = %s * imm`（Rd 只是目的寄存器，源是 Rs；`alu` 的 `a=Rs`、`b=imm`）。`prog1.sv` 的逐条注释写的是正确的 `MULI %d,%s,imm`，只有这里写错，容易误导 |
| `alucodes.sv:3` / `opcodes.sv:13` | 被注释的 `` `define Fsize ``、`SUB` 残留 | 删除死宏 |
| 报告 §3（PDF 第 6 页） | "input X1=40, Y1=40, LED output X2=80 and Y2=−10" | 按 RTL/公式应为 **(70, −10)**；若想演示 80 请用 (48,48) 但 y2 会是 −8。**报告里 80 的来源很可能是 PC=11 那条 `HOLD` 期间的 ALU 组合输出**：HOLD 时译码器走默认值 `func=RADD, imm=0`，而该指令 `Rd=Rs=00`，于是 `a=Rs=%0=40, b=Rd=%0=40 → result=80`；但 LED 是锁存器，只在 ADDI 时更新，所以 LED 实际保持 70。报告若观察的是 ALU `result`/内部总线而非 LED，就会记成 80。建议统一以 LED 显示为准并更正报告 |
| 报告 §4 / README | 说 counter 输出接入 picoMIPS，但 `main` 的 `picoMIPS.sv` 无 counter 实例；README 仅一行 | 与代码同步；README 写架构图、ISA、开关映射、操作步骤、预期输出、综合/仿真方法 |

另外，报告结论里"把 INPUT 合并进 ADD""用逆运算代替直接乘法"等想法方向是对的（对应 F6/F8 的 ISA/ALU 特化），但报告没有给出对应实现或数据；若要作为"优化"写进报告，建议补上改前/改后的综合与时序对比。

---

## 3. 建议的实施顺序（按投入产出）

| 阶段 | 改动 | 预计工作量 | 收益 |
|---|---|---|---|
| **第 1 步：正确性/可综合性** | LED 改带复位寄存器（F1）；`gpr`/LED 加复位、删第 0 条无效清零（F4）；`progMem` 未用声明/文件头/注释（F9/F10）；报告数字更正 | 1～2 小时 | 消除 latch、消除 X/上电未知；lint/综合干净 |
| **第 2 步：数值质量** | 乘积四舍五入（+64）；宽累加 + 单次舍入；输出饱和或加宽数据通路（F3） | 半天 | 误差从最大 1.25 LSB 降到 ≤0.5 LSB；消除 22.2% 的非负输入回绕 |
| **第 3 步：时钟/复位/IO 可靠性** | `tick_gen` + CE 替代衍生时钟，恢复 `picoMIPS4test` 顶层（F2）；SW8/SW9 同步去抖（F5） | 半天 | 单时钟域、可加 SDC、上板行为确定 |
| **第 4 步：PPA 优化（可选）** | 多周期乘法或常量系数移位加；操作数隔离；简化 ALU 编码（F6/F8）；用 Quartus 报告对比 LE/Fmax/功耗 | 1 天 | 缩短关键路径、去掉通用乘法器；有数据支撑 |
| **第 5 步：验证工程** | 合入自检 TB 与黄金模型；加 lint/sim/synth 脚本或 CI；补 `.qsf/.sdc`、README 操作说明；清理 `master` 旧文件（F7） | 半天～1 天 | 可复现、可回归；后续任何优化都有安全网 |

> 如果只能做三件事：**F1（LED 寄存器化）**、**F3（舍入 + 溢出处理）**、**F2（把 counter 换成 tick/CE 或至少修正并接入）**。

---

## 4. 参考：优化后的核心代码骨架

> 以下为评审建议稿，不替代原始仓库；`review/` 内未改动任何原始 RTL。若需要，我可以把完整可编译的"优化版 RTL"整理成独立目录并配自检 TB 跑通。

### 4.1 `tick_gen.sv`（替代 `counter.sv`）

见 F2 的 `tick_gen` 代码：单时钟、占空比 1 拍的 `tick`，`DIV = CLK_HZ/TICK_HZ`，50 MHz/10 Hz = 5,000,000。

### 4.2 `pc.sv`

```systemverilog
module pc #(parameter int Psize = 5) (
    input  logic clk, reset_n, ce, pc_inc,
    input  logic [Psize-1:0] branch_addr,
    output logic [Psize-1:0] pc_out);
    always_ff @(posedge clk or negedge reset_n)
        if (!reset_n)      pc_out <= '0;
        else if (ce)       pc_out <= pc_inc ? pc_out + 1'b1 : branch_addr;
endmodule
```

### 4.3 `regs.sv`

```systemverilog
module regs #(parameter int n = 8) (
    input  logic clk, reset_n, we, ce,
    input  logic [n-1:0] wdata,
    input  logic [1:0] rd_no, rs_no,
    output logic [n-1:0] rd, rs);
    logic [n-1:0] gpr [0:3];
    always_ff @(posedge clk or negedge reset_n)
        if (!reset_n) begin
            for (int i = 0; i < 4; i++) gpr[i] <= '0;
        end else if (ce && we) gpr[rd_no] <= wdata;
    assign rd = gpr[rd_no];
    assign rs = gpr[rs_no];
endmodule
```

### 4.4 `picoMIPS.sv` 的组合控制与 LED 输出

```systemverilog
// 控制（保持原有 ISA 语义）
assign alu_b = imm ? I[7:0] : Rd;
assign Wdata = writeSelect ? SW[7:0] : result;
assign BranchAddress = I[Psize-1:0];

// 仅 ADDI 这一拍更新显示；带复位，无锁存器
always_ff @(posedge clk or negedge reset_n)
    if (!reset_n)                          LED <= '0;
    else if (ce && (I[Isize-1:Isize-3] == `ADDI)) LED <= result;
```

（若保留 `HOLD` 轮询，`SW[8]` 需先用 F5 的同步去抖版本替换。）

### 4.5 算术：宽累加 + 单次舍入 + 饱和（针对本程序的推荐形式）

如果允许把数据通路从 8 位加宽到 12 位（寄存器仍是 4 个，每寄存器 +4 FF，总计多 16 FF）：

```systemverilog
// 11~12 位有符号：Q7 定点，低 7 位为小数
localparam int AW = 12;
logic signed [AW-1:0] acc;         // 由微操作/控制选择
// x2: acc = 96*x + 64*y + (20 << 7)
// y2: acc = -64*x + 96*y - (20 << 7)
// 统一舍入（四舍五入到整数）并饱和到 8 位有符号输出：
function automatic logic signed [7:0] round_sat8(input logic signed [AW-1:0] a);
    logic signed [AW-1:0] r;
    r = (a + 64) >>> 7;            // 半 LSB 进位，算术右移
    if (r > 127)       round_sat8 = 8'sd127;
    else if (r < -128) round_sat8 = -8'sd128;
    else               round_sat8 = r[7:0];
endfunction
```

若坚持单周期 8 位 ALU + 通用 `MULI`，则用 F8 的 `alu`（`+64` 舍入），并在写回/显示处加 8 位饱和。两种方案都能把误差从最大 1.25 LSB 降到 ≤0.5 LSB，并让溢出变成"钳到边界"而不是符号翻转。

---

## 5. 工具验证记录（实测，非推断）

> 本节只记录真正跑出来的结果；工具安装与原始日志见 [`../sim/verification_notes.md`](../sim/verification_notes.md) 与 [`../sim/`](../sim/)。

### 5.1 周期精确模型（`python review/rtl_model.py`，由本次审查编写）

- 逐条按 RTL 语义建模：`HOLD` 条件、`mulResult[14:7]`、8 位回绕、`SW8` 握手、`INPUT` 写 `SW[7:0]`。
- `(40,40) → LED x2=70, y2=−10`；`regs=[%0=40, %1=40, %2=−10, %3=30]`。与 `sim/tb_picoMIPS.sv` 在 Icarus 下的实测一致（见 5.2）。
- 误差/溢出统计见 F3 的表格与数字。

### 5.2 EDA 工具：lint / 综合 / 仿真（实测）

工具全部装在 `tools/` 下，未动系统环境：Yosys 0.72（`yowasp-yosys`，PyPI 清华镜像装到 `tools/py`）、Icarus Verilog 13.0 与 Verilator 5.050（MSYS2 包解到 `tools/msys`）。版本全文见 `sim/tool_versions.txt`。

**(1) Icarus Verilog 13.0 真实 RTL 仿真——通过，且与模型逐位一致**

`sim/tb_picoMIPS.sv` 是自检 TB（reset/握手/期望值比对，`$display` 每个 trial）；`sim/run_all.ps1` 是一键脚本。11 个 trial 全部 PASS，`Total errors: 0`。摘录（有符号十进制；`0xf6` 即 −10）：

| 输入 (x1,y1) | 仿真 LED x2 | 仿真 LED y2 | 说明 |
|---|---|---|---|
| (40,40) | **70** (0x46) | **−10** (0xf6) | 报告写 X2=80 不成立 |
| (48,48) | 80 (0x50) | −8 (0xf8) | |
| (41,41) | 70 (0x46) | −11 (0xf5) | 精确 71.25, −9.75 → 误差 −1.25 |
| (1,1) | 20 (0x14) | −21 (0xeb) | 精确 21.25, −19.75 |
| (127,127) | −78 (0xb2) | 11 (0x0b) | x2 精确 178.75 → 回绕 |
| (−128,−128) | 116 (0x74) | −52 (0xcc) | x2 精确 −140 → 回绕 |
| (−128,127) | −13 (0xf3) | −117 (0x8b) | y2 精确 139.25 → 回绕 |
| (100,−100) | 45 (0x2d) | 111 (0x6f) | y2 精确 −145 → 回绕 |
| (0,0) | 20 (0x14) | −20 (0xec) | |
| (40,40)，复位释放时 SW8 已为高 | 70 | −10 | 不经过 PC=1 停顿也能正确采 x1 |
| (−128,127)，复位释放时 SW8 已为高 | −13 | −117 | 同上 |

- `PROBE` 证实：第一个时钟沿之前 `PCout=0, LED=xxxxxxxx, gpr[*]=xxxxxxxx`；复位保持、执行完 PC=0 的 `MULI %0,%0,0` 之后 **`gpr[0]` 仍是 `xxxxxxxx`**、`LED` 仍为 X——直接证明 F4 的"清零无效 + 无复位"。
- `[hold]` 日志证实 `HOLD` 在条件成立时 PC 确实停住（例如 PC=11 在 SW8=0 时多停 3 拍），条件变化后才推进；`LED` 在 PC=17→0→1 回绕后仍保持上一次的 y2 值。
- 结论：**原 RTL 的功能行为与 floor 模型 100% 吻合**。我的 Python 模型对上述 11 个向量逐一给出相同输出，两套独立实现互相验证，所以 §2 的误差/溢出统计可信。
- Icarus 编译提示（非致命）：模块缺 `timescale`/time unit（`alu.sv`、`decoder.sv`、`pc.sv`、`picoMIPS.sv`、`prog1.sv`、`regs.sv`）；`always_comb` 里对向量做常量位选（`mulResult[14:7]`、`SW[7:0]`、`I[7:0]` 等）Icarus 只能退化为"敏感于整个向量"（5 处 `sorry:` 提示）。不影响功能，但说明代码对不同工具的友好度一般；建议补 `` `timescale`` 或统一 package。

**(2) Verilator 5.050 `--lint-only -Wall`——8 条告警（非 0 退出）**（原文见 `sim/verilator_lint_log.txt`）

| 类别 | 位置 | 告警 |
|---|---|---|
| **LATCH** | `picoMIPS.sv:56` | `Latch inferred for signal 'LED' (not all control paths of combinational always assign a value)` → **F1 实锤** |
| SYNCASYNCNET | `picoMIPS.sv:3` | `SW` 同时被同步使用（`SW[8]`、`SW[7:0]`）和异步使用（`SW[9]` 做复位）→ F5 |
| UNUSEDSIGNAL | `alu.sv:9` | `mulResult` 的 bit15 与 bit6:0 未使用（即做了 16 位乘法却只取 8 位）→ F3/F8 |
| UNUSEDSIGNAL | `prog1.sv:12` | `progMem` 未驱动也未使用 → F9 |
| VARHIDDEN | `regs.sv:7` | 内部数组 `gpr` 与顶层实例名 `gpr` 同名遮蔽（纯命名问题，可改名 `u_regs` 或 `regfile`） |
| EOFNEWLINE | `decoder.sv:68`、`pc.sv:19`、`regs.sv:23`（`counter.sv:20`） | 文件末尾缺换行（纯风格） |

`counter.sv` 单独 lint 另有 3 条（`UNUSEDPARAM n`、`UNUSEDSIGNAL count`、EOFNEWLINE），见 `sim/verilator_lint_counter_log.txt`——进一步证明它是坏桩。

**(3) Yosys 0.72——确认综合出 8 位锁存器 + 通用门级构成**

- 直接对原始源码 `read_verilog -sv; hierarchy -check -top picoMIPS; proc -latches warn`：**报错退出**：`ERROR: Latch inferred for signal '\picoMIPS.\LED' from always_comb process '\picoMIPS.$picoMIPS_SystemVerilog/picoMIPS.sv:56$proc$25'.`（日志 `sim/yosys_log.txt`）——Yosys 对 `always_comb` 推断锁存直接视为错误。
- 为了继续拿到面积数据，`sim/picoMIPS_analysis.sv` 是**仅把 `always_comb` 改成 `always @*`** 的分析副本（其余逐字相同，diff 见 `sim/`）；Yosys 随后给出 `proc_dlatch` 推断结果：
  - `select -count t:$dlatch t:$adlatch ...` → `$dlatch` 计 1 个 cell（位宽 8）。
  - `synth -top picoMIPS` 后共 **634** 个通用门级 cell：其中 `$_DLATCH_P_` **8 个**（正好是 8 位 LED 锁存器）、`$_DFFE_PP_` 32 个（4×8 寄存器堆）、`$_DFF_PN0_` 5 个（PC 的 5 位异步复位触发器）、`$_DFF_P_` 0 个（LED 没有触发器）。→ **F1 实锤；F4 的"无复位"体现为 regfile 只有 DFFE 没有复位端**。
  - 按子模块拆：**ALU 433 cells（占 68%）**、regs 89、prog1 58、pc 18、顶层 26（外加层次统计的 634 总数）。ALU 的 433 里包含 `$mul` 综合出的组合乘法阵列，说明乘法器确实是面积/组合深度的大头，移位加/多周期方案（F6）有实际依据。
  - 局限：这些是 Yosys 通用门计数，不是 Cyclone III 的 LE 数，不能拿来复核报告的 126 LE；Quartus 不在本机，报告的 LE/时序数字仍属未复核。

**(4) 小结**

| 结论 | 证据类型 | 结果 |
|---|---|---|
| 基本功能正确（floor 语义下） | **真实 RTL 仿真**（11 trial） | PASS，与黄金模型一致 |
| `(40,40)→(70,−10)`，报告 80 有误 | RTL 仿真 + 模型 | 实测 70 / −10；80 是 PC11 HOLD 期间 ALU 默认加法结果 |
| LED 是锁存器 | Verilator LATCH + Yosys 报错/8×DLATCH | **确认** |
| regfile/LED 无复位、清零指令无效 | 仿真 X 探针 + Yosys DFF 类型 | **确认** |
| floor 偏差与回绕 | 仿真 + 穷举模型 | 误差 [−1.25,0]；22.2% 非负输入 x2 回绕；43 个 in-range 翻转 |
| counter 坏桩、未实例化 | 源码 + lint + 层次 | **确认**（top 只有 5 个子模块，无 counter） |
| 面积/时序优化空间 | Yosys 通用门统计 | ALU 占 68%，乘法器为大头；Quartus 数据未复核 |

> 复现：在 workspace 根目录运行 `sim/run_all.ps1`（或查看 `sim/run_all.ps1` 里的单条命令）即可重跑 iverilog/verilator/yosys；`tools/` 可整体删除重装。`review/` 与 `sim/` 均未改动 `picoMIPS_SystemVerilog/` 下任何文件。

---

## 附录 A：数据来源与参考

- 仓库：<https://github.com/XingJiangFelix/picoMIPS_SystemVerilog>（`main` @ `262493c`；`master` @ `f9ae77d`）
- 报告：`picoMIPS_SystemVerilog/6234Report_xj.pdf`（7 页，ELEC6234，Xing Jiang）
- 参考实现来源（报告引用）：<https://github.com/tangyeqiu/picoMIPS>
- 本地复现：`node` 下载 zip（codeload），`Expand-Archive` 解压；`python review/rtl_model.py`；工具/仿真产物在 `sim/`、`tools/`。
