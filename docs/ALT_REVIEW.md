# picoMIPS_SystemVerilog 独立评审：正确性风险与可优化点（历史记录）

> **归档说明**：本文是优化前对 upstream `main` @ `262493c` 的独立评审记录，作为验证/审查档案保留；文中的旧文件路径与行号均指优化前的 RTL，旧文件可从提交 `262493c` 查看。所有改进落地情况见 [`REVIEW.md`](REVIEW.md) 顶部对照表；当前工作树（五级流水 CPU）的验证结果见 [`CPU5.md`](CPU5.md)，早期标量/流式实现及对应文档仅存于 git 历史。


> **评审对象**：`picoMIPS_SystemVerilog/`（从 https://github.com/XingJiangFelix/picoMIPS_SystemVerilog 下载的 ELEC6234 课程设计；`picoMIPS.zip` 与目录内容一致）。  
> **评审范围**：`picoMIPS.sv`、`decoder.sv`、`alu.sv`、`regs.sv`、`pc.sv`、`prog1.sv`、`counter.sv`、`opcodes.sv`、`alucodes.sv`、`README.md`、`6234Report_xj.pdf`（7 页，pypdf 提取）。  
> **约束**：未修改任何原始 RTL；未写 `sim/`、`tools/` 或其他人的文件；本文件只写入 `review/alt_review.md`。  
> **方法与限制**：本机 `iverilog` / `verilator` / `vsim` / `quartus_sh` / `yosys` 均不可用，因此**没有运行任何 HDL 仿真或综合**。所有数值结果来自我自写的 Python 行为模型（逐条复制 RTL 的 8-bit 有符号运算、`>>>7` 切片、HOLD/PC 语义；4-state 的寄存器初值用 `X` 表示），用于验证而不是替代 HDL 仿真；所有 PPA 结论是静态结构分析，未经 Quartus/TimeQuest 测量。报告 PDF 用 pypdf 6.21.4 提取。  
>
> 证据标签：`[静态]` 直接读 RTL 得出；`[模型]` 我的 Python 行为模型结果（**不是 HDL 仿真**）；`[报告]` PDF 文字。  
> 下文文件路径均相对于 `picoMIPS_SystemVerilog/`。

---

## 0. 结论摘要与优先级

1. **报告里的 X2=80 与 RTL 不符**：按 RTL 和公式，`X1=40, Y1=40` 得到 `X2=70, Y2=-10`，不是 `(80,-10)`。`80` 恰好是 PC=11（HOLD 0）时组合 ALU 的 `result = Rs + Rd = %0 + %0 = 40 + 40 = 80`；在 RTL 里 LED 只在 `opcode==ADDI` 时更新，所以 LED 仍保持 70。如果观察的是 ALU `result` 而不是 LED，就会看到 80。见 §5.1。
2. **算术不是“只丢小数”这么简单**：`mulResult[14:7]` 是向 -∞ 取整（floor）加 8-bit 回绕。对完整 s8 输入域 `x,y∈[-128,127]`，**7670/65536 对输入（11.7%）至少有一个输出真值超出 [-128,127] 并被回绕**；另有 **43 个“真值仍在范围内”的输出被 floor 推到 -128 以下后回绕成 +127（符号翻转）**，例如 `(-127,-105)` 的 X2 真值 -127.75，RTL 输出 +127。见 §2.2。
3. **LED 是推断锁存器且无复位**：`picoMIPS.sv:56-65` 的 `always_comb` 对 `LED` 只在 `opcode==3'b010` 时赋值，其余路径未赋值 → latch；上电/复位后到第一次 ADDI 前是 X（仿真）或未定义；ADDI 透明期组合毛刺会传出去。见 §1.1。
4. **复位只复位 PC，寄存器/LED 没有复位**；`MULI %0,%0,0` 在 4-state 中 `X*0 = X`，不能清零 X。虽然本程序的 PC2 `INPUT %0` 会在使用前覆盖 `%0`，因此“碰巧”不影响 40,40 的结果，但这是真实的 X/初始化问题。见 §1.2、§1.3。
5. **`counter.sv` 是未实例化的坏桩**：1-bit `count`、有效代码是 `always_comb clk = fastclk`（直通）；n=24 在 50 MHz 下是 2.98 Hz 而非 10 Hz；报告 p.6 却称“把 counter 输出接进 picoMIPS 使时钟能 enable PC/Register”，与仓库 RTL 不符。`picoMIPS.sv` 里 PC/regs 直接用 `clk`，没有 CE。见 §1.5。
6. **SW[8] 握手是裸异步输入**：直接进 `decoder.sv:57-61` 的 `HOLDen == Switch8`，没有同步器/消抖；SW[9] 作为低有效复位也是异步释放。板级可能跳过 HOLD 或把 x1 当 y1 采样。见 §1.4、§1.3。
7. **可优化点**（按收益/风险）：常量系数乘法改移位加（去掉通用乘法器）→ 单时钟 + 时钟使能（不要分频时钟）→ LED 改为寄存器/专用输出 → ROM 符号化并删死数组 → decoder 布尔化/`unique case` → regs 复位 → 其他清理。报告说 126 LE、<1% 资源，设计本身已很小；**没有 Quartus 工程/约束/测试平台，所有面积和时序结论不可复现**。见 §3、§4。

### 0.1 优先级表

| ID | 级别 | 位置（file:line） | 发现（证据） | 影响 / 建议 |
|---|---|---|---|---|
| **P0-1** | **P0** | `alu.sv:18-21,36`；`picoMIPS.sv:58-59`；`prog1.sv:29,34` | 8-bit 加法/乘法结果无饱和/无加宽，中间和与最终结果回绕；`(127,127)` X2 RTL=-78（真值 178.75），`(127,-128)` Y2 RTL=76（真值 -179.5），`(-127,-105)` X2 RTL=127（真值 -127.75，符号翻转） `[模型]` | 数学结果错误；加宽内部 datapath（≥9–11 bit）并在 LED/写回处饱和，或限制并文档化输入范围；见 §2.2 |
| **P0-2** | **P0** | `picoMIPS.sv:56-65` | `always_comb` 中 `LED` 只在 `opcode==ADDI` 时赋值，无 default → 推断锁存器；无复位；首次 ADDI 前 X；透明期毛刺 `[静态]` | 用 `always_ff` 在 ADDI/专用 `out_we` 时打入结果并复位为 0；不要简单改成 `LED=result`（HOLD 会显示 80）；见 §1.1 |
| **P0-3** | **P0** | `regs.sv:10-14`；`pc.sv:7-17`；`picoMIPS.sv:26,45-50`；`prog1.sv:19` | regs/LED 无复位；4-state 下 `%0` 初值 X；`MULI %0,%0,0` 的 `X*0=X`，不能清 X；PC0 的“清零”在 PC2 INPUT 前被执行且本来就会被覆盖 `[静态+模型]` | 给 `gpr`/`LED` 加复位；删除 PC0 的 MULI（重排 HOLD target）或换成真正的复位/清除；见 §1.2 |
| **P0-4** | **P0** | `picoMIPS.sv:26,38`；`decoder.sv:57-61`；`pc.sv:7` | `SW[8]` 直接作 FSM 握手；无 2FF 同步、无消抖；`SW[9]` 直接接异步低有效 PC 复位，释放无同步；`regs` 复位被注释 `[静态]` | 50 MHz 域 2FF + ~10 ms 消抖；复位用异步置位/同步释放；SW[7:0] 数据总线也需稳定/同步；见 §1.3、§1.4 |
| **P1-1** | **P1** | `alu.sv:36` | `mulResult[14:7]` 是 `floor(P/128)` 而非 round；正常范围内误差 ∈[-1.25,0]，均值 -0.625 LSB，平均绝对 0.625；报告称“只显示整数部分”实际是 floor 不是向零截断 `[模型]` | 加半 LSB 舍入（`+64` 后 `>>>7`）；只改 MUL 舍入不够（见 §2.4 的 22 个上边界回绕），需配合宽位加/饱和或一次性合并舍入；见 §2.1、§2.4 |
| **P1-2** | **P1** | `counter.sv:2-19`；`picoMIPS.sv:1,25,45`；`[报告]` p.6 | counter 未被实例化；`logic count;` 1 bit；有效代码 `always_comb clk=fastclk`；被注释的 `always_ff` 若打开会与 always_comb 多驱动、`count[n-1]` 对 1-bit 非法；n=24 在 50 MHz 下为 2.98 Hz，不是 10 Hz；报告称其输出用于时钟/enable `[静态]` | 删桩或改成 23-bit tick 计数器（50 MHz/5,000,000 = 10 Hz）+ CE；见 §1.5、§3.3 |
| **P1-3** | **P1** | `[报告]` p.6 vs `prog1.sv:26-35`/`picoMIPS.sv:63-64`；p.3 | 报告称 40,40 → X2=80、Y2=-10；RTL 为 70,-10；80 是 PC11 HOLD 时 ALU 组合 result；报告称“LED 直接读 ALU result”与 RTL latch 不符；Y2=-10 正确 `[模型+静态+报告]` | 更正报告/README 的预期值；加 40,40 与边界测试向量；见 §5.1、§5.3 |
| **P1-4** | **P1** | `alu.sv:3,9,36`；`picoMIPS.sv:7-8,48-49,61`；`prog1.sv:12` | `n` 参数化是假象：`mulResult` 固定 `[15:0]`、切片固定 `[14:7]`；`Psize`/`Isize` 与 HOLD target 5-bit、15-bit 字面量、decoder 固定位宽耦合；`progMem` 声明为 `[Isize:0]`（16-bit）且未使用 `[静态]` | `2*n` 位乘积、`[2*n-2:n-1]`/`>>> (n-1)`；统一参数或直接固定 8-bit 并写清；删 `progMem`；见 §2.3 |
| **P1-5** | **P1** | 仓库整体；`[报告]` p.6-7 | 原始 zip 无 testbench、无 `.qpf/.qsf/.sdc`、无 bitstream/hex、README 仅 2 行；报告称经 ModelSim/Quartus 仿真、126 LE、<1% 资源，均无法在仓库复现 `[静态]` | 添加自检 TB、Quartus 工程/引脚约束/时序约束、README；用真实工具重跑并记录版本与结果；见 §4、§5.4 |
| **P1-6** | **P1** | `opcodes.sv:14`；`decoder.sv:7`；`pc.sv:9`；`prog1.sv:1-6`；`picoMIPS.sv:2,63,67` | MULI 指令注释写成 `MUL %d %d imm; %d = %d*imm`，实际是 `%d = %s * imm`（Rd 只是目的，Rs 才是源）；“top 2 bits”实为 3-bit opcode；“sync reset”实为 async；“prog.sv/prog.hex”旧头；“3'b010”魔数；见 §5.2 | 修正注释/文档；宏改 package/enum；opcode 用符号名；见 §4、§5.2 |
| **P2-1** | **P2** | `alu.sv`、`decoder.sv`、`prog1.sv`、`picoMIPS.sv`、`counter.sv` | PPA/结构优化点：常量乘法 shift-add、单时钟 CE、LED 寄存器、ROM 编码、decoder 化简、regfile 无大改、流水/多周期取舍；见 §3 | 先综合量化再取舍；课程设计已 126 LE，不建议为 PPA 引入过度流水；见 §3 各小节 |
| **P2-2** | **P2** | 全仓库 | `` `define`` 全局宏、魔数、死代码/重复行、`progMem`、`Fsize`、`SUB`、`pstest`、`still need to be modified`、命名、`default_nettype`/`unique case`、README 过薄、缺 lint/断言 | 见 §4；纯质量项，除 MULI 注释外不影响功能 |

> 说明：**P0 是真实功能/鲁棒性缺陷**；P1 是应修复但可能不阻塞课程 demo 的问题或报告不一致；P2 是优化/可维护性/风格。对“是否为 bug”的判断在每节末尾给出诚实说明。

---

## 1. 功能正确性与鲁棒性

### 1.1 LED 推断锁存器（P0）

**证据**（`picoMIPS.sv:56-65`）：

```systemverilog
always_comb
begin
    Wdata = (writeSelect ? SW[7:0] : result); // Regmux
    alub = (imm ? I[7:0] : Rd);               // select instruction or register
    BranchAddress = I[Psize-1:0];             // branch address
    if (I[Isize-1:Isize-3] == 3'b010 )        // ADDI display
        LED [7:0] = result;                   // <-- 只在 ADDI 时赋值
end
```

`LED` 只在 `if` 为真时赋值，其余路径没有 default。`always_comb` 并不自动把变量变成组合逻辑；仿真器/综合器会保留上一次的值，即**电平敏感锁存器**。Quartus/Verilator 通常会报 `latch inferred for LED` 一类告警。由此：

- 上电和复位后，在第一次执行 ADDI 之前，LED 在 4-state 仿真中是 X；在 FPGA 上是未定义/随机，直到 PC=10 第一次 ADDI；
- 锁存使能是**组合译码** `opcode==ADDI`，`result` 的组合毛刺会在透明期直接传到输出；
- 复位 `SW[9]` 不会清 LED，按复位后仍显示旧值；
- 该 latch 是有意用来跨 HOLD 保持显示的“省一个寄存器”的 hack，但它是真实推断锁存器，不是风格问题。

**注意不能简单改成 `LED = result`**：在 PC=11 的 HOLD 0 指令上，decoder 默认 `func=RADD`、`imm=0`，而这条 HOLD 的 `Rd=Rs=00`，于是 `a=Rs=%0=40`、`b=Rd=%0=40`，**ALU `result=80`**。若 LED 直接显示 `result`，x2 保持阶段会显示 80（这很可能就是报告里 X2=80 的来源；见 §5.1）。HOLD/INPUT 等非算术指令的 ALU result 是无意义的。

**建议替换**（把纯组合 mux 与显示寄存器分开；`opcode` 可来自 decoder 的输出或直接切片；`rst_n`、`ce` 见 §1.3、§3.3）：

```systemverilog
// picoMIPS.sv：纯组合部分
logic [2:0] opcode;
assign opcode        = I[Isize-1:Isize-3];      // 或 decoder 提供 opcode 给 LED
assign Wdata         = writeSelect ? SW[7:0] : result;
assign alub          = imm ? I[7:0] : Rd;
assign BranchAddress = I[Psize-1:0];

// 显示寄存器：只在 ADDI（或专用 OUT 指令/out_we）时更新
always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n)
        LED <= 8'h00;
    else if (ce && (opcode == `ADDI))
        LED <= result;
end
```

如果希望显示与“ADDI 恰好是最后一步”解耦，建议在 decoder 增加 `out_we`（或新增 OUT/STORE 指令），只在真正的输出点更新 LED；当前实现中任何 ADDI 都会改写显示，只是这个程序恰好只有 PC10/PC15 两条 ADDI。

**诚实评估**：按当前程序和理想开关，latch 会让 LED 在 PC11/PC16 保持 70/-10，功能“碰巧正确”；但它是真实的推断锁存器、无复位、有毛刺风险，属于必须修的 P0。

---

### 1.2 寄存器没有复位；`MULI %0,%0,0` 不能清除 X（P0）

**证据**（`regs.sv:1-14`）：

```systemverilog
module regs #(parameter n = 8) (input logic clk, w, //reset,// clk and write control
                                          input logic [n-1:0] Wdata,
                                          input logic [1:0] Rdno, Rsno,
                                          output logic [n-1:0] Rd, Rs);
logic [n-1:0] gpr [3:0];

always_ff @ (posedge clk)//or negedge reset)
begin
    if (w)
        gpr[Rdno] <= Wdata;
end
```

`gpr[3:0]` 没有复位/初值；`reset` 端口、`negedge reset` 都被注释掉。仿真 t=0 时四个寄存器都是 X。

`prog1.sv:19`：

```systemverilog
0: I = 15'b011000000000000; //MULI %0,%0,0; %0 = %0 * 0// clear %0
```

PC=0 时 `a = Rs = %0 = X`，`b = imm = 0`；在 Verilog/SystemVerilog 4-state 算术中 **`X * 0 = 16'hxxxx`**，`mulResult[14:7]` 还是 X，于是 `%0 <= X`，并没有清零。只有按位与/选择等才可能被 0 屏蔽。`[模型]` 的逐拍跟踪确认：PC0 后 `%0` 仍为 X，PC2 `INPUT %0` 才把它覆盖成 SW[7:0]。因此：

- 这条“clear %0”**不能**作为复位/清除使用；在 4-state 仿真里无效，在真实 FPGA 上只是因为寄存器上电默认值碰巧为 0 才看起来有效（依赖器件上电状态，不是可移植设计）。
- 在本程序的正常流程里，`%0`/`%1` 在 PC2/PC5 的 INPUT 会被覆盖，`%2`/`%3` 在 PC7/8 与 PC12/13 会被覆盖，所以它没有让 40,40 的结果出错；但它浪费一条指令，并让“复位后状态”与“仿真初值”都不可信。`%0` 在 PC0/PC1 为 X；LED 到 PC10 前为 X。
- 即使有复位，这条 MULI 也是多余的（PC2 的 INPUT 马上覆盖 `%0`）。推荐删除它并重排 HOLD 的 target；或者保留编号，在 regs 复位后它只是把 0 乘成 0。
- 另外 `%1` 在 PC5 前是 X；任何以后把 PC 改到 PC2 之前/跳过 INPUT 的修改都会立刻传播 X。

**建议替换**：

```systemverilog
logic [n-1:0] gpr [0:3];
integer i;
always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
        for (i = 0; i < 4; i = i + 1)
            gpr[i] <= '0;
    end else if (w) begin
        gpr[Rdno] <= Wdata;
    end
end
assign Rd = gpr[Rdno];
assign Rs = gpr[Rsno];
```

同时给 LED 复位（§1.1），PC 统一用 `rst_n`（§1.3）。如果目标是极简面积，同步复位也可以，但必须与 PC 的复位风格一致；`SW[9]` 仍要做同步释放。

**诚实评估**：这条不是“40,40 输出错”的直接原因（INPUT 掩盖了它），但 `MULI %0,%0,0` 的“clear”注释在 4-state 下是错的，且整个设计没有完整复位，属于真实的鲁棒性/X 初始化缺陷。**建议 P0 修复，但报告里要说明旧结果依赖 INPUT 覆盖。**

---

### 1.3 复位极性、异步释放与复位范围（P0/P1）

**证据**：

- `picoMIPS.sv:2`：`//input logic reset, // master reset (active low push button)` —— 复位端口被注释；`picoMIPS.sv:26` 直接用 `.reset(SW[9])`。所以顶层没有正式的复位端口，`SW[9]` 被复用为低有效复位（且 `SW[9]` 是 DE0 拨码开关，不是注释说的 push button）。
- `pc.sv:7-16`：

```systemverilog
always_ff @ ( posedge clk or negedge reset) // async reset
begin
    if (!reset) // sync reset
        PCout <= {Psize{1'b0}};
    else if (PCup) // increment
        PCout <= PCout + 1'b1;
    else if (!PCup) // absolute branch
        PCout <= BranchAddress;
end
```

  `negedge reset` 是**异步低有效复位**；第 9 行注释却写 `// sync reset`，两者矛盾。第 15 行 `else if (!PCup)` 是冗余条件（可写 `else`）。
- `regs.sv:2,10` 的 `reset` 被注释；`picoMIPS.sv:46` 的 `.reset(SW[9])` 也被注释；LED 无复位。因此 `SW[9]=0` 只异步清 PC，不清寄存器、不清 LED、不清 counter/同步器。
- 释放 `SW[9]`（0→1）是异步的，若靠近 `clk` 上升沿，PC 各触发器可能违反 recovery/removal，出现亚稳态/不同步离开复位。`SW[9]` 作为机械开关还会抖动，可能在释放时产生多次异步复位。

**建议**：

1. 顶层增加正式 `rst_n` 端口（或明确 `SW[9]` 为低有效复位），用复位同步器：异步置位、同步释放；所有时序状态（PC、regs、LED、分频/CE 计数器、SW 同步器）都接 `rst_n`：
   ```systemverilog
   logic [1:0] rst_sync_q;
   always_ff @(posedge clk or negedge SW[9])   // 低有效异步置位
       if (!SW[9]) rst_sync_q <= 2'b00;
       else        rst_sync_q <= {rst_sync_q[0], 1'b1};
   wire rst_n = rst_sync_q[1];                 // 同步释放后的复位
   ```
   若复位是 active-high 按钮，则按实际极性重命名（`rst`/`rst_n` 不要混用）。
2. `pc.sv` 用 `rst_n` 并修正注释；`else if (!PCup)` 改 `else`。
3. 复位释放后 `SW[8]`/`SW[7:0]` 应已知：若 SW8 默认 0，PC1 的 HOLD0 会停在 1 等用户把 SW8 拉高；这符合流程，但需要在 README/测试平台说明。
4. 若坚持用异步复位，务必加同步释放；若用同步复位，则复位信号也要同步/消抖。不要在同一个设计里混用“PC 异步、regs 无复位”。

**诚实评估**：仿真中只要 testbench 先拉低 SW9 再释放，PC 能正确从 0 开始；异步释放的亚稳态在行为级仿真不会体现，但在 DE0 上是真实风险。`SW[9]` 不是 push button 的注释也是错误文档。

---

### 1.4 `SW[8]` 作为 FSM 握手：无同步、无消抖（P0）

**证据**：

- `picoMIPS.sv:38`：`.Switch8(SW[8])`，直接接原始开关；
- `decoder.sv:57-61`：

```systemverilog
`HOLD:
    begin
        if(HOLDen == Switch8)
            PCup = 1'b0;
    end
```

- `pc.sv`：`PCup=0` 时 `PCout <= BranchAddress`，`PCup=1` 时 `PCout+1`；`BranchAddress=I[4:0]`。
- 因此 `a=0` 的 HOLD 在 SW8=0 时停住、SW8=1 时前进；`a=1` 的 HOLD 在 SW8=1 时停住、SW8=0 时前进。每次切换都由原始开关电平决定。

**具体风险**：

1. **亚稳态**：SW[8] 在时钟沿附近变化，`decoder` 的组合比较 → `PCup` → PC 的 D/使能，以及 `w`/mux 等都可能采样到不同值，导致 PC 进入错误状态。虽然它主要进 PC 触发器，但异步输入不保证 0/1 分辨率时间。
2. **抖动导致跳步**：设想 PC=3（HOLD 1，等待 SW8=0）。用户把 SW8 从 1 拨到 0，抖动序列可能是 1→0→1→0→…：某拍 SW8=0 使 PC 到 4；PC=4（HOLD 0，等待 SW8=1）若紧接着抖回 1，则下一拍 PC 到 5（INPUT %1）；如果此时 SW[7:0] 还是 x1=40（用户尚未改 y1），`%1` 会装入 x1；再在 PC=6（HOLD 1）若抖回 0，程序就带着错误的 y1 继续计算，得到错误的 X2/Y2。PC=16（HOLD 1）的抖动也可能直接让 PC 到 17 并提前重启、清掉 `%0`。
3. **数据总线 SW[7:0] 同样未同步**：在 PC=2/5 的 INPUT 拍直接写入 gpr；只有用户保证“先设 SW[7:0]，再切 SW[8]”并且 SW[8] 稳定足够久，数据才安全。没有同步器/消抖时，这个保证很脆弱。
4. **时钟频率放大了风险**：仓库的 `picoMIPS` 直接用 `clk`，没有分频（见 §1.5）。如果板上把 50 MHz 直接接到 `clk`，50 MHz 会以 20 ns 为单位采样开关抖动（机械抖动毫秒级，含大量翻转边沿），比 10 Hz 慢时钟危险得多；即使慢时钟把一个抖动脉冲漏过去，也可能恰好落在有效沿上。

**建议**：在 50 MHz 单时钟域做 2FF 同步 + 稳定计数消抖，例如（示意，未在本次环境编译；`DB_CYCLES` 按实际时钟换算，50 MHz 下 500,000 ≈ 10 ms）：

```systemverilog
logic [1:0] sw8_meta_q;
always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) sw8_meta_q <= 2'b00;
    else        sw8_meta_q <= {sw8_meta_q[0], SW[8]};
wire sw8_sync = sw8_meta_q[1];

localparam int unsigned DB_CYCLES = 500_000;  // 10 ms @ 50 MHz
logic [19:0] db_cnt_q;
logic        sw8_db_q;
always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) begin
        db_cnt_q <= '0; sw8_db_q <= 1'b0;
    end else if (sw8_sync != sw8_db_q) begin
        if (db_cnt_q == DB_CYCLES-1) begin
            sw8_db_q <= sw8_sync; db_cnt_q <= '0;
        end else db_cnt_q <= db_cnt_q + 1'b1;
    end else db_cnt_q <= '0;
```

- `decoder` 的 `.Switch8()` 改用 `sw8_db_q`。
- 对 `SW[7:0]`：如果保持“先设数据、再切 SW8”的协议，SW8 经过 2FF+10 ms 消抖后，数据通常早已稳定；但仍建议每个 bit 做 2FF 同步，或在 `tick` 时刻采样，并在 README 写明建立/保持协议。多 bit 总线不宜只做每 bit 2FF 当作一致性保证，最好靠“SW8 消抖延迟 + 数据先稳定”的时序协议。
- 若用 `tick`（10 Hz CE），同步/消抖仍应在 50 MHz 上进行，`tick` 只用于 CPU 寄存器使能；不要在 10 Hz 慢时钟上做消抖。

**诚实评估**：在理想 testbench（SW8 只在时钟沿后很久、无抖动地变化）里，当前握手能工作；问题在真实板级和边界时序。报告说 DE0 上“正常运行”，但仓库没有消抖/同步证据，也没有约束。按硬件设计标准，这是 P0 鲁棒性缺陷。

---

### 1.5 `counter.sv`：死桩/坏桩与 10 Hz 不一致（P1）

**证据**（`counter.sv:1-20`）：

```systemverilog
// counter for slow clock
module counter #(parameter n = 24) //clock divides by 2^n, adjust n if necessary
  (input logic fastclk, output logic clk);

//logic [n-1:0] count;
logic count;

/*always_ff @(posedge fastclk)
    begin
      count <= count + 1'b1;
//assign clk = count[n-1]; // slow clock
       clk <= count;
    end*/
always_comb begin
  clk = fastclk;
end
endmodule
```

问题逐项：

1. **没有被实例化**：`picoMIPS.sv` 中没有 `counter` 实例，`counter.sv` 在仓库里是孤立的。顶层 `picoMIPS` 只有 `clk` 输入，直接送到 `pc`（L25）和 `regs`（L45），没有 `fastclk`/时钟使能端口。`prog1` 也只用 `clk` 的 PC。报告 p.6 说“I collect the counter output sign in to picoMIPS.sv, so the clock can enable the PC and Register”——与仓库代码不符。
2. **`count` 只有 1 bit**：`logic count;`；被注释的 `count[n-1]`（n=24）对 1-bit 量是非法/越界选择（如果取消注释会编译错误或得到 0）。即使改成 `count <= count + 1'b1; clk <= count;`，也只是把 `fastclk` 二分频，不是 `2^n` 分频。
3. **有效代码是直通**：`always_comb clk = fastclk;`；`clk` 输出不是分频时钟。若把被注释的 `always_ff` 同时打开，`clk` 会被 `always_ff` 和 `always_comb` 同时驱动（多驱动）；`clk <= count` 用非阻塞赋值给时钟输出也是不推荐的。
4. **没有复位/初值**：`count` 无初值；如果那个 always_ff 被打开，仿真中 `count` X → `clk` X，永远无法起振。
5. **分频数学不对**：注释说“divides by 2^n”；DE0 常见 50 MHz 时：

| 计数 | 50 MHz / 2^n |
|---|---|
| n=24 | 2.980 Hz |
| n=23 | 5.960 Hz |
| n=22 | 11.921 Hz |
| 除 5,000,000 | 10.000 Hz |

   因此即使把 counter 修好，n=24 也不是 10 Hz；精确 10 Hz 需要非 2 的幂的 5,000,000 分频，或者把“10Hz”改成 3Hz/6Hz 并写清。反过来，如果 `picoMIPS.clk` 由外部 testbench 直接给 10 Hz，那么 counter 完全不需要，其存在只会误导读者。
6. **报告 vs RTL**：报告 p.6 称 counter 的输出接到 picoMIPS 使时钟能 enable PC/register；RTL 中 PC/regs 直接由 `clk` 驱动、每个上升沿都更新，没有 CE。这是 P1 级别的报告/实现不一致；也解释了为什么顶层 `clk` 的注释写“10Hz clock”却没有 10 Hz 来源。
7. **“分频时钟”本身是坏实践**：见 §3.3，单时钟 + CE 更好；若真的用分频时钟，需 `create_generated_clock` 约束和跨时钟域处理，而这里没有。

**建议**：直接删除 `counter.sv`（如果 `clk` 由外部 10 Hz 提供），或替换为 `tick` 发生器 + CE（见 §3.3 代码）。无论哪种，README 要说明 `clk` 到底是 50 MHz 还是 10 Hz。

**诚实评估**：如果评测时 testbench 直接把 `clk` 接 10 Hz 方波，那么 counter 是死代码，不影响功能，但报告说法错误；如果按 DE0 直接接 50 MHz 板载时钟，设计没有 10 Hz 分频，且 SW8 抖动风险更大（§1.4），但 HOLD 握手仍会控制 PC 前进，所以功能可能“看起来正常”，只是不是报告描述的 10 Hz。两种情况下 counter 都是 P1 问题。

---

### 1.6 指令编码与注释问题（摘要，详见 §5.2）

- **`prog1.sv` 的 18 条指令与注释全部匹配**：我按 `[14:12] opcode、[11:10] Rd、[9:8] Rs、[7:0] imm` 以及 HOLD 的 `a=I[7]、2'b00=I[6:5]、target=I[4:0]` 逐条解码，没有发现注释与位域不一致（见 §5.2 表）。报告 Table 1 的编码也基本与 RTL 相符（HOLD 的格式、`SW[8]==I[7]` 的挂起条件正确）。
- **`opcodes.sv:14` 的 MULI 注释是错的**：`// MUL %d  %d imm;  %d = %d*imm`。实际是 `MULI Rd, Rs, imm`，结果 `Rd = Rs * imm`；`Rd` 只是在写回时作为目的寄存器，不是乘数来源。程序里的 `MULI %2,%0,0.75` 就是用 `%0`（Rs）而不是 `%2`（Rd）作被乘数；按注释写程序会错。
- **`MULI %0,%0,0` 的“clear %0”在 4-state 下不成立**（§1.2）。
- 其他：`decoder.sv:7` 的 “top 2 bits” 错误（实际 3 bits `I[14:12]`）；`pc.sv:9` 的 “sync reset” 与 `negedge reset` 矛盾；`prog1.sv` 文件头仍是 `prog.sv / prog.hex / tjk / 2012`；`prog1.sv:12` 的 `progMem` 是 16-bit 未使用；`picoMIPS.sv:2,4,32,67` 的旧注释/重复行；`opcodes.sv:13` 的 `SUB` 被注释但 `decoder` 无 SUB；`alucodes.sv:3` 的 `Fsize` 被注释。均为 P2/P1 文档卫生问题。

---

## 2. 算术 / datapath 质量

### 2.1 Q0.7 立即数与 `mulResult[14:7]` 的 floor 语义（P1）

**编码事实**（`prog1.sv:26-34`，`opcodes.sv:14-15`，`alu.sv:13-14,36`）：

| 指令 | imm[7:0] | 有符号值 | 解释 |
|---|---|---|---|
| `MULI %2,%0,0.75` | `0x60` = 96 | +96 | Q0.7：96/128 = 0.75 |
| `MULI %3,%1,0.5` | `0x40` = 64 | +64 | Q0.7：64/128 = 0.5 |
| `MULI %2,%0,-0.5` | `0xC0` = 192 | -64 | Q0.7：-64/128 = -0.5 |
| `ADDI %2,%2,20` | `0x14` = 20 | +20 | **8-bit 整数** 20 |
| `ADDI %2,%2,-20` | `0xEC` = 236 | -20 | **8-bit 整数** -20 |

所以 `imm` 字段是**按 opcode 复用**的：MULI 把它当 Q0.7 有符号系数（范围 [-1, 127/128]，不能表示 +1.0），ADDI 把它当 s8 整数。RTL 没有任何类型/注释说明（`opcodes.sv` 只写“8-bit operand”），报告 Table 1 也只写“8-bit operand”；需要明确写入 README/ISA 表，否则用户会以错误方式编码系数，例如把 1.0 写成 0x80（作为 Q0.7 是 -1.0）。

**`a * b` 与 `mulResult[14:7]`**：

- `a = Rs`（s8），`b = imm`（s8 Q0.7）；`mulResult = a * b` 为 s16（`alu.sv:9` 声明 `[15:0]`）。
- `mulResult[14:7]` 等价于算术右移 7 位后取低 8 位：`floor(P / 128) mod 256`，其中 `P = a*imm`。由于 `imm = 128*c`，`P/128 = a*c` 是精确的；所以 MULI 的结果是 **`floor(a*c)`**（向 -∞），不是 round-to-nearest，也不是向零截断。
- 负的非整数会因此多减 1：`0.5 * 1 = 0.5 → 0`（floor 0），`-0.5 * 1 = -0.5 → -1`（floor -1；向零截断应是 0）。`0.75 * 1 = 0.75 → 0`。
- Q0.7 × Q0.7 的乘积有 14 个小数位；`[14:7]` 只丢掉了 7 位，结果仍是整数部分，分数全丢，没有舍入。

**举例 `[模型]`**：

| (x1,y1) | 精确 (x2,y2) | RTL (x2,y2) | 误差 | 原因 |
|---|---|---|---|---|
| (40,40) | (70.00,-10.00) | (70,-10) | 0, 0 | 乘数恰好整除 |
| (1,1) | (21.25,-19.75) | (20,-21) | -1.25, -1.25 | 0.75→0、0.5→0、-0.5→-1 |
| (41,40) | (70.75,-10.50) | (70,-11) | -0.75, -0.50 | floor 偏差 |
| (1,0) | (20.75,-20.50) | (20,-21) | -0.75, -0.50 | floor 偏差 |
| (2,0) | (21.50,-21.00) | (21,-21) | -0.50, 0 | floor 偏差 |

**统计**（`[模型]`，全部 65536 对输入，排除 7670 个真值超范围的输出及 43 个回绕符号翻转后，对 123359 个 in-range 正常输出）：

- 误差范围 **[-1.25, 0]**，全部 ≤ 0（只会偏小），均值 **-0.625 LSB**，平均绝对 **0.625 LSB**；
- 误差直方图：-1.25: 15392、-1.00: 15414、-0.75: 30840、-0.50: 30840、-0.25: 15425、0: 15448。
- 报告 p.6 说 “ALU result only show the integer part ... make some different from calculation by hand”：严格说它不只是“取整数部分”，而是 **floor（向 -∞）且没有四舍五入**；对负数和 .5/.75 情况，floor 比“向零截断”再多偏 1。这个区别应在报告/README 里写明，并且 126 LE 的面积理由不能掩盖算术语义的选择。

**修正思路（按侵入性从小到大）**：

1. **只给 MUL 加舍入**（最小改动）：`result = (mulResult + 16'sd64) >>> 7;`（n=8 时）。见 §2.4 的代码与统计。它把偏差从 -0.625 降到约 +0.375（round-half-up 的偏差），平均绝对从 0.625 降到 0.437；但**单独不够**：8-bit 中间加/回绕仍会错（例如 `(-123,114)` 的 Y2 真值 127.0，逐乘 round 后 `62+86=148` 在 8-bit 回绕成 -108，再 -20 得 -128；见 §2.4）。
2. **宽位累加 + 最终一次舍入 + 饱和**（推荐稳健方案，见 §2.4/§3.2）：中间和用 10–11 bit，最后 `(N+2)>>>2` 四舍五入并饱和到 s8；同时用常量移位加代替乘法（如果 ISA 允许）。
3. 若只想要报告里“整数部分”的语义，则至少用**向零截断**或**floor**明确其一，并在 README 写明；同时必须处理溢出。

---

### 2.2 8-bit 溢出/回绕：具体输入与范围（P0）

**真值范围**（由公式直接算出，`[模型]`/解析）：

- x2 = 0.75x + 0.5y + 20 ∈ **[-140, 178.75]**
- y2 = -0.5x + 0.75y - 20 ∈ **[-179.5, 139.25]**

而寄存器/ALU/LED 是 8-bit 有符号 s8 [-128,127]。**没有任何 8-bit 表示能覆盖全部输入**；RTL 选择的是模 256 回绕，且中间 ADD 也回绕。必须明确：是加宽/饱和，还是限制输入范围/缩放。当前代码两者都没做，也没有文档说明。

**模型穷举结果**（`x,y ∈ [-128,127]`，共 65536 对、131072 个输出）：

- x2 超范围：**3848** 对；y2 超范围：**3822** 对；至少一个超范围：**7670 对 = 11.70%**（`[模型]`）。x2/y2 没有同时超范围的 pair。
- 131072 个输出中，**7670 个（5.85%）真值在 s8 范围外**，RTL 必然回绕。
- 真值在范围内的 123402 个输出中，**43 个仍因 floor 偏差被推到 -128 以下而回绕成 +127（符号翻转）**；其余 123359 个为上一节的 [-1.25,0] floor 误差。
- 如果输入限制在对称范围 **|x|,|y| ≤ 86**，当前 RTL（floor）不会发生回绕；从 |x| 或 |y| = 87 开始出现错误：如 `(85,-87)`、`(87,86)`。这可以作为临时测试范围，但**不是**一个已写入设计的规格。

**具体例子**（`[模型]`，程序完整跑完的输出；x2 在 PC10/PC11 显示，y2 在 PC15/PC16 显示）：

| (x1,y1) | 精确 (x2,y2) | RTL (x2,y2) | 说明 |
|---|---|---|---|
| (40,40) | (70.00,-10.00) | (70,-10) | 正确；报告 X2=80 错误（§5.1） |
| (1,1) | (21.25,-19.75) | (20,-21) | floor+无舍入；误差 -1.25 |
| (127,127) | (178.75,11.75) | **(-78,11)** | x2: 95+63+20=178 → 回绕 -78；y2 11 |
| (127,-128) | (51.25,-179.50) | **(51,76)** | y2: -64-96=-160 → +96；96-20=76 |
| (-128,127) | (-12.50,139.25) | **(-13,-117)** | y2: 64+95=159 → -97；-97-20=-117 |
| (-128,-128) | (-140.00,-52.00) | **(116,-52)** | x2: -96-64+20=-140 → +116 |
| (-127,-105) | (-127.75,-35.25) | **(127,-36)** | 真值在范围内；floor 使 p1+p2+20=-129 → 回绕 +127 **符号翻转** |
| (85,-87) | (40.25,-127.75) | **(39,127)** | y2 floor 后 -129 → +127；x2 floor -1.25 |
| (87,86) | (128.25,1.00) | **(-128,0)** | x2 128 → 回绕 -128；y2 floor 0 vs 1.0 |
| (100,100) | (145.00,5.00) | **(-111,5)** | x2 145 → -111 |

**为什么 `(127,127)` 的 x2 是 -78**：`0.75*127 = 95.25 → floor 95`；`0.5*127 = 63.5 → floor 63`；`95+63=158`（8-bit 回绕为 -98）；`+20 = 178`（再回绕为 -78）。最终是真值 178.75 模 256 的 -78。中间 `158` 与最终 `178` 都溢出。

**中间 ADD 也独立溢出**：即使最终值在范围内，`q1 + q2` 也可能超出 127 后再减 20；模 256 后有时“抵消”，有时（如 `(-123,114)` 的 Y2 = 127.0）在修复乘法舍入后会造成上边界回绕。因此不能只修 MUL，必须把 ADD/ADDI 的内部求和加宽，并在最终写回/显示处饱和。

**建议**：

- **方案 A（通用 ISA）**：regfile/数据通路内部加宽到 9–10 bit（或至少 ADD/ADDI 用 10-bit 中间和），MUL 结果不舍入进 8-bit；最终 LED 显示用饱和 `sat8`，寄存器写回也饱和（或保留 9–10 bit）。配合 §2.4 的合并舍入。
- **方案 B（针对本算法）**：直接用 11-bit 移位加：`x2 = round((3x+2y+80)/4)`、`y2 = round((-2x+3y-80)/4)`，最后饱和。见 §2.4/§3.2。11-bit 范围可容纳中间和（x2 中间 [-560,715]，y2 中间 [-718,557]）。
- **方案 C（最省事但不完整）**：在 README/报告里声明有效输入范围 `|x|,|y| ≤ 86` 且输出按 floor，并加边界测试；不要声称完整 8-bit 范围都正确。若评测会用大输入，方案 C 不够。
- **LED 只有 8 位**：真值 178 无法显示；必须决定是饱和到 127、回绕，还是按比例缩放（例如输出除以 2 并改变定点约定）。不能既要求完整范围又只给 8-bit LED。

**诚实评估**：如果课程验收只测小范围（例如 0..40 的 40,40），当前回绕不会被触发，但这是**输入域未定义**而非“正确”；`(127,127)`、`(127,-128)` 等是明确不正确的数学结果。P0。

---

### 2.3 参数化：`n` 与 `[14:7]` 硬编码（P1）

**证据**：

- `alu.sv:3`：`module alu #(parameter n =8) ...`；`alu.sv:9`：`logic signed [15:0] mulResult;`；`alu.sv:36`：`result = mulResult[14:7];`。`n` 被用来声明端口/`addResult`，但乘法结果和切片完全写死为 8-bit 的 `16` 位/`[14:7]`。
- 如果 `n=4`：`result` 4 位，但 `[14:7]` 取的是错误位；如果 `n=16`：16 位乘积不够（应为 32 位），`[14:7]` 更无意义。`alu #(.n(8))` 现在固定 8，所以这是“潜在 bug/维护陷阱”，不是当前 40,40 的错误。
- `picoMIPS.sv:7-8` 的 `Psize=5`、`Isize=15` 看起来可参数化，但 `decoder` 的 opcode 固定 3 位、HOLD 的 target 固定 5 位（`prog1.sv` 的 `15'b` 字面量与 `BranchAddress=I[Psize-1:0]`），`Isize` 改变后 `I[Isize-1:Isize-3]` 与 `15'b` 都会错；`Psize≠5` 时 HOLD target 与 `BranchAddress` 也不匹配。
- `regs.sv` 的 `n` 是真正用了的（`gpr[n-1:0]`、`Wdata`），但 `picoMIPS` 的 `Wdata`/`LED`/`SW[7:0]` 固定 8，所以整机实际只能 n=8。
- `prog1.sv:12`：`logic [Isize:0] progMem[ (1<<Psize)-1:0];` 是 16-bit × 32，而 `I` 是 15-bit；未使用。若将来使用会宽 1 位；且 `(1<<Psize)` 在 Psize 大时是 32-bit int 移位。应删除，或改成 `[Isize-1:0]` 并真正用起来。

**建议**：

```systemverilog
module alu #(parameter int n = 8) (
    input  logic signed [n-1:0] a, b,
    input  logic func,
    output logic signed [n-1:0] result
);
    logic signed [2*n-1:0] mulResult;
    localparam logic signed [2*n-1:0] HALF = 1 << (n-2); // n=8 -> 64
    always_comb begin
        mulResult = a * b;
        if (func == `RMUL)
            result = (mulResult + HALF) >>> (n-1); // n=8: 等价 [14:7]，round-half-up
        else
            result = a + b;
    end
endmodule
```

（`HALF` 的写法在不同工具的 signed 处理上要验证；若不想冒险，可在 `n=8` 下直接写 `16'sd64`，并把 `n` 参数删掉或加 `initial assert (n==8)` 说明当前仅支持 8-bit。）若保留 `Psize/Isize`，建议把 HOLD target 宽度、指令字长、opcode 宽度做成包里的 `localparam`，并在 `prog1` 用参数化拼接而不是 `15'b` 字面量；否则至少写清楚“本设计固定 8-bit/15-bit/5-bit，参数仅为形式”。

**诚实评估**：当前 top 确实全部固定 8，所以不是运行时 bug；但测试/复用时改 `alu #(.n(12))` 会静默出错，是真实的参数化缺陷。P1/P2 边界，按“可优化/可维护”放 P1 偏低。

---

### 2.4 修正方案、替换代码与模型统计（P1）

下面给出三种层次，均**不是**对当前 RTL 的已编译/已仿真补丁（本机无 HDL 工具），只是建议代码；数字来自我的 Python 模型。

#### (a) 只修 MUL 舍入（最小改动，仍 8-bit）

```systemverilog
// alu.sv:9,36 附近
logic signed [2*n-1:0] mulResult;
localparam logic signed [2*n-1:0] HALF = 1 << (n-2); // n=8 -> 64
...
result = (mulResult + HALF) >>> (n-1); // round-half-up; n=8: +64 后算术右移 7
```

效果（`[模型]`，131072 个输出）：

| 方案 | 回绕/翻转 | 偏差 bias | 平均绝对误差 | 误差范围 | 说明 |
|---|---|---|---|---|---|
| **RTL 现状**（floor，8-bit） | 7670 超出 + 43 符号翻转 | -0.625 | 0.625 | [-1.25, 0] | 正常 in-range 的 123359 个输出 |
| 仅 MUL 改 round-half-up，仍 8-bit | 7670 超出 + 22 上边界翻转 | +0.375 | 0.437 | [-0.25, +1] | 123380 个正常；仍不够（例 `(-123,114)` Y2=127→-128） |
| 逐乘 round + 宽位加 + 输出饱和 | 无 | +0.353 | 0.412 | [-0.25, +1] | 推荐的最小稳健改动（需加宽 ADD/ADDI） |
| 仅宽位加 + floor + 饱和 | 无 | -0.588 | 0.588 | [-1.25, 0] | 不回绕但仍有 floor 偏差 |
| **合并精确 round + 饱和** | 无 | **+0.118** | **0.235** | **[-0.25, +0.5]** | 最准确；需要 11-bit 累加/专用 datapath |

> 统计基准：对被 8-bit 范围钳位的真值比较；bias 单位 LSB；RTL 现状行只统计“真值在范围内且未发生符号翻转”的输出，另外 7670 个真值超范围和 43 个符号翻转单独列出。

关键结论：**只加 `+64` 不能解决 8-bit 回绕**；它甚至会在上边界产生新的翻转（`(-123,114)` 的 Y2 真值 127.0，逐乘 round 后 62+86=148 在 8-bit 回绕，最终 -128）。必须让 ADD/ADDI 的中间和至少 9–10 bit，并在写回/LED 饱和。

#### (b) 推荐：宽位累加 + 最终舍入 + 饱和（通用 ISA 的最小稳健版）

概念（以 8-bit 外部输入、9–10 bit 内部为例）：

```systemverilog
// 伪代码/结构示意：内部 s10/s11 运算；MUL 结果不舍入回 8-bit 再相加
// p1 = round(3*x/4) 或保留若干小数位；p2 = round(y/2)；
// sum = p1 + p2 + 20;  // 10-bit 内完成
// out = sat8(sum);     // LED/写回
```

更干净的是**合并舍入**（见 (c)），只在最终结果舍入一次，避免两次偏置。

#### (c) 针对 affine 的精确 11-bit 数据通路（无乘法，推荐用于本算法）

由公式：

- `x2 = 0.75x + 0.5y + 20 = (3x + 2y + 80) / 4`
- `y2 = -0.5x + 0.75y - 20 = (-2x + 3y - 80) / 4`

两个分子都是整数，最终只需 `/4` 后 round-half-up；中间 `3x+2y+80 ∈ [-560,715]`，`-2x+3y-80 ∈ [-718,557]`，**11-bit 有符号足够**。可以完全不用乘法器：

```systemverilog
// 仅针对本 affine 变换的专用 datapath（或一条新指令/微码）；
// x, y 为 s8；11-bit 有符号中间量
logic signed [10:0] x11, y11, nx, ny, rx, ry;
assign x11 = {{3{x[7]}}, x};   // 符号扩展到 11-bit
assign y11 = {{3{y[7]}}, y};
assign nx  = x11 + (x11 <<< 1) + (y11 <<< 1) + 11'sd80;   // 3x + 2y + 80
assign ny  = -(x11 <<< 1) + y11 + (y11 <<< 1) - 11'sd80;  // -2x + 3y - 80
assign rx  = (nx + 11'sd2) >>> 2;  // round-half-up（向 +∞）
assign ry  = (ny + 11'sd2) >>> 2;

function automatic logic signed [7:0] sat8(input logic signed [10:0] v);
    if (v > 11'sd127)       return 8'sd127;
    else if (v < -11'sd128) return -8'sd128;
    else                    return v[7:0];
endfunction
// LED / 最终结果 = sat8(rx), sat8(ry)；rx round 后范围 [-140,179]，ry 为 [-179,139]
```

（`round-half-up` 对负的 .5 向 +∞；例如 -20.5→-20。若想 round-half-away-from-zero/even，改 `+2` 的偏置或显式判断。`x11<<<1` 要保证在 11-bit 内有符号扩展，`3x` 最大 381，`-2x+3y-80` 最小 -718，均不溢出。）

`[模型]` 对比：精确合并 round+饱和的偏差 +0.118、平均绝对 0.235、误差 [-0.25,+0.5]；逐乘 round+宽位+饱和为 +0.353/0.412/[-0.25,+1]。如果课程要求保留通用 `MULI` 指令，仍需通用乘法器，但可以：
- 让 `MULI` 只支持 `{0.5, 0.75, -0.5}` 三个系数（用 shift-add，见 §3.2）；或
- 保留通用 `*` 但把 ADD/ADDI 加宽+饱和+舍入（(a)/(b)），至少保证不回绕；或
- 把 affine 计算作为专用指令/硬件，去掉通用乘法器。

**诚实评估**：方案 (c) 改变 ISA/微架构，不适合“只修 bug”；但对这个固定 affine 课程设计，它是最干净、最省逻辑、结果最准的方案。方案 (a) 只是止血，不能单独消除符号翻转；必须至少配 (b)。报告中应明确选择哪一种语义。

---

## 3. 微架构 / PPA 优化

### 3.1 当前数据通路与关键路径

当前是**单周期组合数据通路**（`picoMIPS.sv:25-54`）：

```
PC(reg) → prog1 case ROM（18 路 15-bit 组合 mux）
        → decoder（opcode → PCup/func/writeSelect/imm/w）
        → alub mux（I[7:0] vs Rd）
        → ALU（8×8 signed multiplier，a=Rs，b=alub）
        → mulResult[14:7] / result
        → Wdata mux（SW[7:0] vs result）
        → regs D（写使能 w 由 opcode 译码）
```

反馈路径：`PC → ROM → decoder → PCup / BranchAddress → PC D`；`SW[8]` 也直接进入这条路径。最长的“数据”路径是 **PC → ROM → decode → operand mux → 8×8 multiplier → slice → Wdata mux → regfile D**；控制路径是 `opcode/w` 到 regfile 写使能。`func`、`imm` 依赖 opcode；ALU 结果再经 `writeSelect` mux 回 regs。LED 走 `result → latch`。

- 如果 `clk` 是 10 Hz（100 ms），这个组合路径的时序完全不构成问题；如果按 DE0 的 50 MHz 直接接 `clk`（仓库没有分频器），20 ns 内要完成 ROM+decode+mux+8×8 乘法+mux+regfile setup，**需要实际 STA**；没有 SDC/Quartus 工程，报告也没有 Fmax。`126 LE` 只说明面积，不说明 Fmax。
- **关键路径优化选项**：
  1. 常量乘法 shift-add（§3.2）能缩短/去掉乘法路径；
  2. 在 ROM 与 decoder 之间插入指令寄存器（IF/ID 流水）或把 ROM 改成同步 ROM，打断 `PC→ROM→decode→mult`；但这会引入 HOLD/分支的流水线清空/冻结逻辑，课程设计未必值得；
  3. 多周期 FSM（FETCH→DECODE/EXEC→WB）：因为 HOLD 本身已经让 CPU 在大多数时间停住，多周期不会降低“用户体验”，但能显著放松组合路径；代价是控制复杂度；
  4. 用多周期移位加乘法（8 拍）而不是组合乘法：面积更小，并为 50 MHz 留出更多时序余量；同理，HOLD 的空闲拍本来很多。
- **诚实评估**：由于整机只有 18 条指令、LED 只在人工操作时变化，**吞吐率不是目标**；为 PPA 做深流水/多周期很可能是过度设计。若只是课程验收，优先做 shift-add、CE、LED 寄存器和 ROM/decoder 清理即可。若要做 50 MHz 单周期并关心 Fmax，再考虑流水/多周期；先补 SDC 和 STA。

### 3.2 用 shift-add 替换常量系数乘法（P1/P2，视是否保留通用 MULI）

本程序的 MULI 只有三个常数：`0x60`（0.75）、`0x40`（0.5）、`0xC0`（-0.5）。它们都可以用移位加实现，**不需要通用 8×8 乘法器**：

| 系数 | 精确运算（round-half-up） | 移位加形式（a 为 s8） |
|---|---|---|
| 0.75 | `(3a + 2) >>> 2` | `(a + (a<<<1) + 2) >>> 2` |
| 0.5 | `(a + 1) >>> 1` | `(a + 1) >>> 1` |
| -0.5 | `(-a + 1) >>> 1` | `(-a + 1) >>> 1` |

（若保留原 floor 语义，则去掉 `+2/+1`：`(3a)>>>2`、`a>>>1`、`(-a)>>>1`；floor 与 `a*96>>7` 等在数学上一致，边界要核符号。）

示意代码（先符号扩展到 10-bit 再做加法，避免 `a<<<1` 在 8-bit 内溢出；`b` 为 imm 字节）：

```systemverilog
logic signed [9:0] ae;
logic signed [9:0] t;  // 中间和
always_comb begin
    ae = {{2{a[7]}}, a};              // s8 -> s10
    case (b)
        8'h60: result = (ae + (ae <<< 1) + 10'sd2) >>> 2; // 0.75a, round-half-up
        8'h40: result = (ae + 10'sd1) >>> 1;              // 0.5a
        8'hC0: result = (-ae + 10'sd1) >>> 1;             // -0.5a
        default: result = (a * b + 16'sd64) >>> 7;        // 通用 fallback（若保留）
    endcase
end
```

- 若**只支持这三个系数**（MULI 的 imm 限定为 0x40/0x60/0xC0，其余视为非法/0），`default` 中不再出现 `*`，综合就能把通用乘法器完全去掉；这对本 affine 程序完全够用，且报告本身也说乘法可以优化。
- 若必须保留任意 Q0.7 立即数的通用 `MULI`，则 `default` 仍需 `*`，面积不会省；那时 shift-add 只对三个常数做特化，是否值得取决于综合（多数工具会保留通用乘法器 + mux）。这时更现实的 PPA 收益来自 CE/寄存器/ROM 清理，而不是“换乘法”。
- **重要限制**：shift-add 版只解决 MUL 的舍入/面积问题；8-bit 的 ADD/ADDI 回绕仍在（§2.2），仍需宽位/饱和。若要同时做到精确 affine，直接用 §2.4(c) 的 11-bit 数据通路最省。
- 面积/时序数字：报告称 126 LE；Cyclone III/DE0 上 8×8 signed 乘法可能映射到一个 9×9 嵌入式乘法器，或 LUT 阵列；**没有综合结果，不能断言 shift-add 一定更小/更快**。请用 Quartus 分别综合两种版本比较 LE、DSP、Fmax。

### 3.3 单时钟 + 时钟使能（CE）代替分频时钟（P1/P2）

现状不是“分频时钟”，而是“没有分频器、直接 `clk`”；`counter.sv` 若被按注释修复，则会生成分频时钟。无论哪种，推荐单时钟方案：

- 顶层（或 new `top.sv`）只接 DE0 的 50 MHz 时钟 `CLOCK_50`；
- 用计数器产生 1 拍宽的 `tick`（50 MHz / 5,000,000 = 10 Hz；若只需人眼观察，1 Hz 也可以）；
- 所有寄存器（PC、gpr、LED、同步器/消抖、tick 计数器）都在同一个 50 MHz `clk` 上；PC/regs/LED 只在 `tick` 时更新（CE）；
- 不再有 `counter` 生成的 `clk`、没有派生时钟、没有跨时钟域。

示意：

```systemverilog
// 50 MHz 单时钟域，10 Hz tick（50e6/10 = 5e6）
localparam logic [22:0] TICK_MAX = 23'd4_999_999;
logic [22:0] div_q;
logic        tick;
always_ff @(posedge clk or negedge rst_n)
    if (!rst_n)                  div_q <= '0;
    else if (div_q == TICK_MAX)  div_q <= '0;
    else                         div_q <= div_q + 1'b1;
assign tick = (div_q == TICK_MAX);

// pc / regs：
always_ff @(posedge clk or negedge rst_n)
    if (!rst_n)      PCout <= '0;
    else if (tick) begin
        if (PCup)    PCout <= PCout + 1'b1;
        else         PCout <= BranchAddress;
    end
```

- `tick` 是 1 拍脉冲；在 PC/regs/LED 的 always_ff 中用 `if (tick)` 作为时钟使能（也可以把 `tick` 作为 `ce` 端口传进 `pc`/`regs`）。
- **时序注意**：CE 只降低翻转/功耗，不会自动把 STA 变成多周期；50 MHz 时钟仍按 20 ns 检查寄存器间的组合路径（除非加 `set_multicycle_path` 或保证单周期收敛）。所以如果 Fmax 不够，要么加流水/多周期，要么保留慢时钟（并正确约束生成时钟）。也正因如此，CE 方案最好配合 SDC 和 STA 验证；若只是 10 Hz 功能演示，单周期 50 MHz 的路径很可能也能过时序，但不能假设。
- 如果根本不需要 10 Hz（HOLD 握手已经控制节拍），可以直接 50 MHz + SW8 消抖，不生成 tick；这样省掉 23-bit 计数器和“10 Hz”的伪需求。两种方案都比“分频时钟 + 未同步握手”干净。README 应说明 `clk` 是 50 MHz 还是 10 Hz。

**建议**：删除 `counter.sv` 的当前实现，改成 `tick` 发生器（或直接 50 MHz + 握手）；`picoMIPS.sv` 的 `clk` 注释改为真实频率；若保留 `counter` 模块名，参数改为 `DIV = 5_000_000`，不要用 `2^n`。

### 3.4 LED 输出寄存器与显示解耦（P0/P2）

- LED 改为 §1.1 的 `always_ff`，不再推断 latch；这增加 8 个触发器（相对 126 LE 是可接受的），换来无毛刺、可复位、上电确定。
- 显示的触发条件建议由 decoder 产生 `out_we`，或专门定义 `OUT` 指令：当前“任何 ADDI 都显示”紧耦合；如果将来在计算中间加入 ADDI，会覆盖显示。对这个程序，PC10/PC15 的 ADDI 恰是最终结果，所以能工作。
- 是否要同时显示 x2/y2？当前 x2 在 SW8=0、PC11 保持时显示；y2 在 SW8=1、PC16 保持时显示；两者分时显示，不能同时看到。若需要同时观察，可把 x2 存到另一个寄存器并增加 LED 位宽（或七段数码管）；这是功能扩展，不是 bug。README 应说明“x2 在 SW8=0 的 PC11 保持时读 LED；y2 在 SW8=1 的 PC16 保持时读 LED”。
- 如果 LED 要显示无符号十进制/七段，需额外 BCD/译码；当前只输出 8-bit 二进制，报告/README 应说明 LED 位序与二进制值（LED[7] MSB）。不是 bug。

### 3.5 程序 ROM 编码（P2）

**现状**（`prog1.sv:12-39`）：

- 18 条指令用 18 个 `15'b...` 魔数 + 行尾注释；`default` 是 `HOLD 0 target 0`。
- `progMem` 声明 `logic [Isize:0] progMem[(1<<Psize)-1:0]`：**16-bit 宽、32 深、未使用**；`I` 是 15-bit。死代码，lint 会报 unused。
- Psize=5 → 32 地址；只用 0..17；18>16，所以不能把 Psize 降到 4（除非压缩程序）；32 深度本身不是浪费：14 个 default 项是 5-bit 地址的自然结果，综合通常会优化。**不要**为了“深度 32 vs 18”做奇怪改动；真正该做的是删 `progMem`、改默认值/文档。
- `default` 不是 NOP：`HOLD 0 target 0` 在 SW8=0 时 PC 跳到 0，在 SW8=1 时递增；正常流程只有 PC17 且 SW8=1 时进入 18..31，然后 14 拍递增回 0；若 SW8 在 18..31 抖动/拉低，会立刻跳 0。若希望未用地址行为稳定，改成显式 NOP（例如 unused opcode `3'b111` 全 0），并在 README 说明。

**建议**：用 `localparam`/拼接生成指令字，去掉 `progMem`，把 default 改成 NOP，删除旧文件头。示意：

```systemverilog
// 可用 package 中的 opcode enum + 15-bit localparam（保持 case 对工具最友好）
localparam logic [2:0] OP_INPUT = 3'b000;
localparam logic [2:0] OP_ADD   = 3'b001;
localparam logic [2:0] OP_ADDI  = 3'b010;
localparam logic [2:0] OP_MULI  = 3'b011;
localparam logic [2:0] OP_HOLD  = 3'b100;

localparam logic [14:0] I_MULI_0_75 = {OP_MULI, 2'd2, 2'd0, 8'h60}; // %2 = %0 * 0.75
// HOLD: {opcode, Rd=00, Rs=00, a, 2'b00, target[4:0]}
localparam logic [14:0] I_HOLD0_1  = {OP_HOLD, 2'b00, 2'b00, 1'b0, 2'b00, 5'd1};

always_comb begin
    case (address)
        5'd0: I = {OP_MULI, 2'd0, 2'd0, 8'h00};
        ...
        default: I = 15'b111_00_00_00000000; // 显式 NOP（unused opcode）
    endcase
end
```

或者用 18 项 `localparam logic [14:0] PROG [0:17] = '{...}` 数组；Quartus 对常量数组/`case` 的 ROM 推断版本相关，保留 `case` 更稳。若使用 `$readmemh`/hex，则把 `prog.hex` 纳入仓库并写生成脚本；当前文件头说读 `prog.hex` 但实际没有，是过时注释。

**诚实评估**：ROM 只有 18×15 bit；32 深度 vs 18 对面积影响很小；`progMem` 是死代码。P2。

### 3.6 Decoder 化简（P2）

当前 `decoder.sv:23-66` 的 case 风格可读但输出较多；对当前 5 个 opcode，可化简为（已对 8 个 3-bit opcode 逐一核对与现 RTL 等价）：

```systemverilog
always_comb begin
    w           = ~opcode[2];                        // 000..011 写；100..111 不写
    writeSelect = (opcode == 3'b000);                 // INPUT
    imm         = ~opcode[2] & opcode[1];             // ADDI(010), MULI(011)
    func        = ~opcode[2] & opcode[1] & opcode[0]; // MULI(011)
    PCup        = (opcode == 3'b100) ? (HOLDen != Switch8) : 1'b1;
end
```

- 验证：`opcode` 000/001/010/011 的 `w=1`；100/101/110/111 的 `w=0`；`writeSelect` 只在 000；`imm` 只在 010/011；`func` 只在 011；HOLD 的 `PCup = (HOLDen != Switch8)`，其余恒 1——与 case 完全一致。unused 101..111 仍为 NOP。
- 这能省几个 LUT，但 decoder 本来很小；如果觉得可读性变差，保留 `case` 并加 `unique case (opcode)` 即可（default 覆盖非法 opcode）。不要把“化简”当成大 PPA 收益。
- `default: ; // $error(...)`：综合时 `$error` 不能直接用于硬件；可写 `default: ;` 或在 `ifndef SYNTHESIS` 下用 `$error`/`$fatal` 做仿真检查。`unique case` 在 X/非法值下会仿真告警，有助于发现 PC 跑飞。
- `Switch8`/`HOLDen` 建议改名 `sw8_clean`/`hold_when`，并让 `HOLDen` 来自同步后的 SW8 数据；`func`/`imm`/`w` 可改 `alu_mul`/`use_imm`/`reg_we`；`w` 太短易与变量混淆。

### 3.7 寄存器堆（P2）

- 4×8 寄存器 + 两个组合读口 + 一个同步写口；对这么小的 RF，`logic [7:0] gpr [0:3]` + 两个 4:1 mux 是合理的，不需要 block RAM。
- 真正的问题是**没有复位**（§1.2）；加复位后每 bit 多一个复位端；面积增加很小。
- 读口：`always_comb begin Rd=gpr[Rdno]; Rs=gpr[Rsno]; end` 可改 `assign`；写：`always_ff @(posedge clk or negedge rst_n) if (!rst_n) ... else if (w) gpr[Rdno] <= Wdata;`。
- 当前 `Rd` 同时是 ADD 的旧值源（`b`）和写回目标；因为写是时钟沿，读是组合，`Rd` 在沿前读到旧值，沿后更新；单周期内无 read-during-write 问题。若加流水，需要 forward/stall；当前不需要。
- 没有“寄存器堆读端口浪费”级别的 PPA 问题；不建议为它大改。若数据通路加宽到 9–11 bit，regfile 相应加宽（4×10 flops），仍很小；但需重新定义 INPUT/ADDI 的符号扩展和 LED 饱和。
- `regs` 的 `n` 参数是真的；若顶层固定 8-bit，建议把 `n` 与顶层 `Wdata`/`SW`/`LED` 一致，或删参数避免假参数化。

### 3.8 复位策略（汇总）

建议最终形态：

- 顶层 `rst_n`（低有效）来自复位同步器（`SW[9]` 或专用按钮；异步置位/同步释放）；
- 所有时序状态：`PCout`、`gpr[0:3]`、`LED`、`tick`/分频计数器、SW8/SW9 同步器、消抖计数器；
- 复位值：PC=0，gpr=0，LED=0，tick 计数=0，SW 同步器=0；
- 删掉 PC0 的 `MULI %0,%0,0`（或改成真正的 clear；若已复位则多余）；
- 测试平台开始先 `SW[9]=0` 若干拍，再置 1；检查无 X。

如果课程要求“一上电就运行、无复位按钮”，也不要依赖 `initial` 做硬件初始值；Quartus 的寄存器 power-up 默认值不是可移植的复位。用复位同步器最稳。

### 3.9 流水/多周期：何时值得

- **当前场景**：人工拨开关，每次 HOLD 等待；CPU 的有效计算只在几拍内完成；吞吐完全不重要。加流水/多周期只会增加验证复杂度，**不建议仅为 PPA 做**。
- **如果目标是 50 MHz 单周期时序**：先写 SDC + 跑 TimeQuest；如果 `PC→ROM→decode→mux→mult→RF` 不满足，可选：
  - 用 §3.2 的 shift-add（去掉乘法器）——最直接；
  - 把 ROM 输出打一拍（IF/ID 寄存器）→ 需要处理分支/HOLD 的 PC 对齐；
  - 多周期 FSM（fetch/execute/writeback）→ 因为 HOLD 本来就停，多 1–2 拍无感；
  - 8 拍 shift-add 乘法器 → 面积换时序；HOLD 空闲拍足够。
- 如果只看面积，CE/移位加/LED 寄存器/ROM 清理的收益要实际综合比较；不要照搬“乘法一定最大”的直觉（可能映射 DSP）。

---

## 4. 代码风格、可维护性与工具友好性

按“修 bug 时顺手做”和“纯 nitpick”分开：

### 4.1 应一起修的（P1/P2）

| 位置 | 现状 | 建议 |
|---|---|---|
| `opcodes.sv:14` | MULI 注释：`MUL %d %d imm; %d = %d*imm` | 改为 `// MULI %d, %s, imm; %d = %s * imm`（并说明 imm 是 Q0.7） |
| `opcodes.sv` 全文件、`alucodes.sv` | `` `define INPUT 3'b000 `` 等全局宏；`SUB`/`Fsize` 注释 | 改用 `package pico_pkg; typedef enum logic [2:0] {...} opcode_t; ... endpackage` + `import pico_pkg::*;`；或至少加 `` `ifndef`` 守卫。全局宏名 `ADD`/`HOLD`/`INPUT` 很通用，易冲突 |
| `picoMIPS.sv:63` | `3'b010` 魔数判断 ADDI | 用 `opcode == OP_ADDI`，或 decoder 输出 `out_we` |
| `picoMIPS.sv:2,4,32,67` | 注释掉的 reset/Switch/重复 prog1；`end of pstest` | 清理；保留必要注释；实例名 `u_pc/u_rom/u_dec/u_rf/u_alu` |
| `decoder.sv:7` | “top 2 bits of instruction” | 改为 “opcode = I[14:12], 3 bits” |
| `pc.sv:9` | “sync reset” | 改为 “async active-low reset”；`else if (!PCup)` → `else` |
| `prog1.sv:1-6` | `prog.sv` / `prog.hex` / `tjk` / `2012` 旧头 | 改成真实文件名、无 hex 文件读取；去掉 dead `progMem`；`still need to be modified` |
| `prog1.sv:12` | `logic [Isize:0] progMem[...]` 16-bit unused | 删；如保留，宽度 `[Isize-1:0]` 并真正用 `$readmemh`（配 `.hex`/`.mif` + README） |
| `prog1.sv:38` | default `HOLD 0 target 0`，强依赖 SW8 | 改显式 NOP（unused opcode 111），并在 README 说明地址 18..31 行为 |
| `picoMIPS.sv:7-8,48-49` | `Psize/Isize` 与硬编码位宽/字面量 | 统一 `localparam`/参数或写清固定 15/5/8；HOLD target 宽度与 `BranchAddress` 同源 |
| `counter.sv` | 死桩、错误分频、注释代码 | 删除或替换为 tick（§3.3）；不要保留会误导的注释 |
| `README.md` | 只有 2 行 | 见 §4.3 提纲；至少写清 ISA、Q0.7、HOLD 握手、时钟、复位、已知溢出、构建/仿真 |
| 全仓库 | 无 testbench/Quartus 工程/SDC/hex | 加自检 TB、`.qpf/.qsf/.sdc`、必要的 `.hex/.mif`、README；参见 §5.4 |

### 4.2 工具友好 / 代码卫生（P2）

- **`` `default_nettype none``**：当前没有；加上可捕获拼写错误/隐式线网；记得文件末恢复 `` `default_nettype wire``（避免影响后续文件）。所有信号都用 `logic` 显式声明，兼容性好。
- **`unique case`**：`opcode`/`func` 的 case 可加 `unique case`（配合 default），让仿真在 X/非法 opcode 时告警；不要用 `priority case` 掩盖问题。`unique if` 不必滥用。
- **`always_comb` 完整性**：LED 的 latch 已列；其余模块都完整赋值，无 latch（`decoder` 先给默认值再 case 是对的）。建议 lint（Verilator `--lint-only -Wall`、Quartus 综合告警、SpyGlass 等）确认没有 `LATCH`、`WIDTH`、`UNUSED`、`UNDRIVEN`。
- **`always_ff` 复位/使能风格**：统一 `if (!rst_n) ... else if (ce) ...`；不要在 `always_ff` 中用 `else if (!PCup)` 这种冗余条件；`pc`、`regs` 用相同的复位风格。
- **魔数**：`20/-20`、`96/64/-64`、`15`、`5`、`8`、`24`、`3'b010`、`10Hz` 都应 `localparam` 或参数；至少注释单位/Q0.7。`1<<Psize` 用 `$clog2` 或 `1 << Psize` 注意位宽。
- **死代码/注释**：`picoMIPS.sv` 中注释掉的 alua/Switch/reset、重复 prog1；`prog1` 的 `progMem`；`counter` 整块；`opcodes` 的 SUB；`alucodes` 的 Fsize；`pc` 的冗余 `else if`；`regs` 的 `//reset,`/`//or negedge reset)`。清理后代码短很多。
- **命名**：`I`、`w`、`func`、`imm`、`Rd`/`Rs`（数据）与 `Rdno`/`Rsno`（编号）、`Psize`/`Isize` 混用大小写；建议 `instr`、`reg_we`、`alu_mul`、`use_imm`、`rd_data`/`rs_data`、`rd_addr`/`rs_addr`；模块实例 `u_*`。`HOLDen`/`Switch8` 改为 `hold_when`/`sw8_clean`。风格统一（snake_case）。
- **`always_comb` vs `assign`**：`Wdata`/`alub`/`BranchAddress` 是纯连续赋值，可用 `assign`；LED 寄存器单独 `always_ff`；`decoder`/`alu` 保留 `always_comb`。`regs` 的读可 `assign`。合并 `alu` 的两个 `always_comb`（现在 `addResult`/`mulResult` 在第一个块、`result` 选择在第二个块；可以一个块/`assign`，减少 process 数）。
- **`prog1` 的 `always_comb case`**：全 case + default 完整，无 latch；保留 `case` 比常量数组更兼容旧 Quartus；建议用 `localparam` 拼接，别用注释当编码。
- **README 提纲**（当前 2 行）：
  1. 项目概述与 affine 公式；输入/输出都是 s8（SW[7:0] 二补码，LED[7:0] 二进制）；
  2. 架构图/模块表（PC、ROM、decoder、regs、ALU、LED）；
  3. ISA 表（opcode、位域、HOLD 的 a/target、Q0.7 说明、ADDI 整数说明、未用 opcode 行为）；
  4. 程序清单（18 条，地址/机器码/汇编/注释；可直接用本报告 §5.2 表）；
  5. 使用流程：SW[9] 复位（低有效）、SW[8] 握手序列、SW[7:0] 数据、x2/y2 分别在哪个保持状态显示；
  6. 构建：Quartus 版本/顶层/文件/引脚约束 `.qsf`/时钟约束 `.sdc`（50 MHz 或 10 Hz）、是否有 PLL/分频；
  7. 仿真：testbench 路径、运行命令、预期 LED 序列（40,40→70,-10；边界 127,127→-78,11 等）；
  8. 已知限制：8-bit 溢出/floor/round、输入安全范围、复位仅 PC 的历史问题、SW 同步/消抖；
  9. 报告/视频/许可证链接。
- **测试平台/约束/工程文件**：原始 zip 没有 `tb*.sv`、`.qpf`、`.qsf`、`.sdc`、`.mif/.hex`、bitstream；报告说“ModelSim/Quartus 仿真”“DE0 上运行”，但仓库不能复现。建议至少加 `sim/tb_picoMIPS.sv`（驱动复位、按握手序列给 SW8/SW[7:0]、检查 LED）、`sim/run.*`、Quartus 工程与约束。否则“126 LE、<1%、10 Hz”都只是报告文字。
- **断言**：可在 TB 中断言 `opcode inside {0..4}`、HOLD target、`$isunknown(LED)`、复位后 gpr 不为 X、正常流程在 PC0..17 内完成（若在 PC17 把 SW8 保持为 1，则会进入 18..31 的 default 再回 0，需单独覆盖）；对报告中的 40,40 做自检。
- **注释语言/一致性**：中英文都行，但同一个文件统一；`HOLD 0/1`、`PC = N` 的注释建议写清“a=0/1，target=N；当 SW8==a 时保持/跳转”，避免把 `HOLD 0` 误解为“SW8=0 时不保持”。本报告 §5.2 确认现有注释与编码一致。

### 4.3 哪些是 nitpick

- `picoMIPS.sv:67` 的 `//end of pstest`、`prog1.sv` 的 `Author: tjk / Last rev. 24 Oct 2012`、`//still need to be modified`：纯清理项，不影响功能。
- `Psize` 命名风格、`always_comb` 中 `begin/end` 位置、`endmodule` 注释等：不是问题。
- `progMem` 的 16-bit 宽度：当前未使用，所以不是当前功能 bug；但若以后启用会错，且是 lint 噪声。
- “32 深度 vs 18 条”：不是浪费；5-bit 地址自然 32 项；不要为此压缩到 4-bit（18>16）。
- `readme` 只有两行：对课程仓库来说是明显不足，但不是 HDL bug。

---

## 5. 报告 vs RTL 交叉核对

### 5.1 `X1=40, Y1=40`：RTL 是 `(70, -10)`，不是 `(80, -10)`

**报告原文**（pypdf 提取，p.6；已用位置化文本片段核实原文确实是 `X2 =80` 而不是提取错误）：

> “I tried to input X1 = 40, Y1 =40, Finally, the LED output the X2 =80 and Y2 =-10.”

**按 RTL 逐拍计算** `[静态+模型]`（程序在 PC2 读 `%0=x1=40`，PC5 读 `%1=y1=40`；以下从 PC7 开始）：

| PC | 指令（RTL 语义） | a = Rs | b = alub | ALU `result` | 写回 | LED（锁存） |
|---|---|---|---|---|---|---|
| 7 | `MULI %2,%0,0x60`（×0.75） | 40 | 96 | 40×96=3840 → `3840>>7` = **30** | `%2=30` | X（尚无 ADDI） |
| 8 | `MULI %3,%1,0x40`（×0.5） | 40 | 64 | 40×64=2560 → **20** | `%3=20` | X |
| 9 | `ADD %2,%3` | 20（%3） | 30（%2） | 20+30 = **50** | `%2=50` | X |
| 10 | `ADDI %2,%2,0x14`（+20） | 50 | 20 | 50+20 = **70** | `%2=70` | **70 = 0x46** |
| 11 | `HOLD 0 target=11`；SW8=0 保持 | 40（%0） | 40（%0） | 40+40 = **80**（RADD 默认） | 无（w=0） | **70（保持）** |
| 12 | `MULI %2,%0,0xC0`（×-0.5） | 40 | -64 | 40×(-64)=-2560 → **-20** | `%2=-20` | 70（保持） |
| 13 | `MULI %3,%1,0x60`（×0.75） | 40 | 96 | **30** | `%3=30` | 70（保持） |
| 14 | `ADD %2,%3` | 30（%3） | -20（%2） | 30-20 = **10** | `%2=10` | 70（保持） |
| 15 | `ADDI %2,%2,0xEC`（-20） | 10 | -20 | 10-20 = **-10** | `%2=-10` | **-10 = 0xF6** |
| 16 | `HOLD 1 target=16`；SW8=1 保持 | 40（%0） | 40（%0） | **80** | 无（w=0） | **-10（保持）** |
| 17 | `HOLD 0 target=0`；SW8=0 → PC=0 | 40 | 40 | 80 | 无 | -10 |

**关键点**：

- **X2 = 70**：0.75×40 + 0.5×40 + 20 = 30 + 20 + 20 = 70。`0.75*40` 的乘积 3840 = `0x0F00`，`[14:7]` = `0x1E` = 30；`0.5*40` 的 2560 = `0x0A00`，`[14:7]` = 20。没有任何舍入/溢出（70 在 s8 范围内）。
- **Y2 = -10**：-0.5×40 + 0.75×40 - 20 = -20 + 30 - 20 = -10；与报告一致。
- **80 的来源**：PC=11（以及 PC=3/4/6/16/17）的 HOLD 指令 `Rd=Rs=00`，decoder 默认 `func=RADD`、`imm=0`，于是 ALU 把 `%0+%0 = 40+40 = 80` 算出来；但 `w=0`，且 `opcode=100 ≠ ADDI`，所以不写寄存器、不更新 LED。**LED 是锁存器，保持 PC10 写下的 70**。如果观察的是 ALU `result`（或报告所说的“LED 直接读 ALU result”），就会看到 80。因此报告很可能是把 HOLD 时的组合 ALU 结果当成了 LED。
- 如果 RTL 的 LED 真是 `LED=result` 组合直连（如报告 p.3 所暗示），PC11 保持期间 LED 会是 80；当前 checked-in RTL 的 latch 使其保持 70。**报告的文字、其“LED 直读”说法、实际 RTL 三者不一致**。
- 报告 p.6 的“LED 输出 X2=80”可解释为观察点/版本差异，但按仓库 RTL 的事实是 `(70,-10)`。测试平台应把 `(70,-10)` 作为 40,40 的期望值；报告和 README 需要更正。

**给报告的最小更正**：把 X2=80 改为 X2=70，并说明“LED 是 ADDI 锁存输出；HOLD 期间 ALU result 无意义（PC11 为 80），不要把 ALU result 当显示值”。若坚持 80，需要解释是哪个版本/哪个信号。

### 5.2 18 条指令逐条解码（`[静态]`）

字段约定：`[14:12] opcode`、`[11:10] Rd`、`[9:8] Rs`、`[7:0] imm`。HOLD 的 `imm = {a=I[7], 2'b00, target=I[4:0]}`；`PCup=0` 当且仅当 `a==SW8`；此时 `PCout <= BranchAddress = I[4:0] = target`。所有 HOLD 的 `[6:5]` 均为 `00`。

| PC | 15-bit（分组） | 解码 | 语义 | 注释核对 |
|---:|---|---|---|---|
| 0 | `011 00 00 00000000` | MULI Rd=%0 Rs=%0 imm=0x00 | `%0 = %0 * 0.0` | ✓（但“clear %0”对 X 无效，§1.2） |
| 1 | `100 00 00 00000001` | HOLD a=0 target=1 | SW8=0 停，SW8=1 → PC=2 | ✓ `HOLD 0 PC=1` |
| 2 | `000 00 00 00000000` | INPUT Rd=%0 | `%0 = SW[7:0]`（x1） | ✓ |
| 3 | `100 00 00 10000011` | HOLD a=1 target=3 | SW8=1 停，SW8=0 → PC=4 | ✓ `HOLD 1 PC=3` |
| 4 | `100 00 00 00000100` | HOLD a=0 target=4 | SW8=0 停，SW8=1 → PC=5 | ✓ `HOLD 0 PC=4` |
| 5 | `000 01 00 00000000` | INPUT Rd=%1 | `%1 = SW[7:0]`（y1） | ✓ |
| 6 | `100 00 00 10000110` | HOLD a=1 target=6 | SW8=1 停，SW8=0 → PC=7 | ✓ `HOLD 1 PC=6` |
| 7 | `011 10 00 01100000` | MULI Rd=%2 Rs=%0 imm=0x60(96) | `%2 = %0 * 0.75` | ✓ |
| 8 | `011 11 01 01000000` | MULI Rd=%3 Rs=%1 imm=0x40(64) | `%3 = %1 * 0.5` | ✓ |
| 9 | `001 10 11 00000000` | ADD Rd=%2 Rs=%3 | `%2 = %3 + %2`（Rs+Rd） | ✓（ADD 可交换；RTL 是 `%3+%2`） |
| 10 | `010 10 10 00010100` | ADDI Rd=%2 Rs=%2 imm=20 | `%2 = %2 + 20` | ✓ |
| 11 | `100 00 00 00001011` | HOLD a=0 target=11 | SW8=0 停（显示 x2），SW8=1 → PC=12 | ✓ `HOLD 0 PC=11` |
| 12 | `011 10 00 11000000` | MULI Rd=%2 Rs=%0 imm=0xC0(-64) | `%2 = %0 * -0.5` | ✓ |
| 13 | `011 11 01 01100000` | MULI Rd=%3 Rs=%1 imm=0x60(96) | `%3 = %1 * 0.75` | ✓ |
| 14 | `001 10 11 00000000` | ADD Rd=%2 Rs=%3 | `%2 = %3 + %2` | ✓ |
| 15 | `010 10 10 11101100` | ADDI Rd=%2 Rs=%2 imm=-20 | `%2 = %2 - 20` | ✓ |
| 16 | `100 00 00 10010000` | HOLD a=1 target=16 | SW8=1 停（显示 y2），SW8=0 → PC=17 | ✓ `HOLD 1 PC=16` |
| 17 | `100 00 00 00000000` | HOLD a=0 target=0 | SW8=0 → PC=0（重启动）；SW8=1 → PC=18→…→31→0 | ✓ `HOLD 0 PC=0` |

**结论**：

- `prog1.sv` 的 **18 条指令编码与注释全部一致**；没有发现 `HOLD 0/1` 的 a 位或 target 位写错。`HOLD 0` = a=0（SW8==0 时停），`HOLD 1` = a=1（SW8==1 时停）；注释里的 “PC=N” 是保持时的 target（对 PC1/3/4/6/11/16 等于当前 PC，对 PC17 是分支目标 0）。
- 报告 Table 1 的字段/语义与 RTL 基本一致；`HOLD` 的 `a,2'b00,5-bit address` 正确；`SW[8]==I[7]` 的挂起条件正确。
- **唯一的指令语义注释错误**在 `opcodes.sv:14` 的 MULI（`%d=%d*imm` 应为 `%d=%s*imm`），以及 PC0 的 “clear %0” 对 X 不成立。`ADD` 注释 `%d=%d+%s` 与 RTL 的 `Rs+Rd` 在交换律下等价，不算错。
- 程序使用的 4 个寄存器：`%0/%1` 存 x1/y1，`%2/%3` 存中间量；与报告一致。注意 `%2` 在 y2 计算中被复用（PC12-15），`%0/%1` 保持不变，所以 y2 计算不受 x2 溢出影响；x2 的溢出只影响 PC10/11 显示（之后 `%2` 被覆盖）。

**程序流程（SW8 握手，模型确认）**：

| 阶段 | SW8 | 行为 | LED |
|---|---|---|---|
| 复位后 | 0 | PC0 清零（若 %0 未知则无效）→ PC1 HOLD0 停 | X |
| 输入 x1 | 1 → 0 | PC2 INPUT `%0=x1` → PC3 HOLD1 停；降到 0 → PC4 HOLD0 停 | X |
| 输入 y1 | 0 → 1 | PC5 INPUT `%1=y1` → PC6 HOLD1 停；降到 0 → PC7-10 计算 | X→70 |
| 显示 x2 | 0 | PC10 ADDI → LED=70；PC11 HOLD0 停 | 70 |
| 计算 y2 | 1 | PC12-15 → PC15 ADDI LED=-10；PC16 HOLD1 停 | -10 |
| 重启动 | 0 | PC16→17；PC17 HOLD0 且 SW8=0 → PC=0；PC0→PC1 HOLD0 停 | -10（保持） |

所以 x2 在 **SW8=0、PC11 保持**时显示；y2 在 **SW8=1、PC16 保持**时显示；两者是分时的。`SW8=1` 在 PC17 时走 18..31 的 default 再回 0（14 拍），最终也会回到 PC0/PC1；这是 default 行为，不是正常最短路径。

### 5.3 报告其他说法与 RTL 对照

| 报告说法（页） | RTL/仓库事实 | 判定 |
|---|---|---|
| p.3: “18 instructions” | `prog1.sv` PC0..17 共 18 条；`Psize=5`；18..31 default | ✓ |
| p.3: “LED read the ALU result directly so I can save a register from it” | `picoMIPS.sv:63-64` LED 只在 opcode==ADDI 时赋值，是推断 latch，保持旧值；不是直连 ALU；HOLD 时 ALU result=80 但 LED 保持 70 | ✗ 不准确（且导致报告 80 的可能来源） |
| p.6: “I collect the counter output sign in to picoMIPS.sv, so the clock can enable the PC and Register.” | 仓库 picoMIPS 没有 counter 实例；`clk` 直接给 pc/regs；没有 CE；counter 未被实例化；报告与仓库不一致 | ✗ |
| p.3/p.2: HOLD `a==SW[8]` goto/保持；Table 1 HOLD 字段 `a,2'b00,5-bits address` | decoder 比较 `HOLDen==Switch8`；PCup=0 时 PC<=I[4:0]；所有 HOLD 的 bits[6:5]=00 | ✓ |
| p.2 Table 1: MULI `%d=%s*operand` | RTL `Rd=Rs*imm` | ✓（报告对；opcodes.sv 注释错） |
| p.2 Table 1: ADD `%d=%d+%s` | RTL `Rs+Rd` → Rd；交换律等价 | ✓（写法略不精确） |
| p.6: “ALU result only show the integer part ... different from calculation by hand” | 实际是 floor（向 -∞）+ 8-bit 回绕；不只是丢小数；P0-1/P1-1 | 部分/不精确 |
| p.6: X1=40,Y1=40 → X2=80,Y2=-10 | RTL/公式 → X2=70,Y2=-10；80 是 PC11 HOLD 的 ALU 组合 result | **X2 错误；Y2 正确** |
| p.7: “cost ... as low as 126 ... less than 1%” | 无 Quartus 工程/综合报告文件/bitstream，无法复现；126 未注明单位（可能 LE）；<1% 依赖器件 | 不可核实 |
| p.1/p.3: “proven ... through ModelSim and Quartus simulations” | 原始 zip 无 testbench、无 Quartus 工程、无仿真日志/waveform；只有 PDF；报告提到 “verification video” 也不在仓库 | 不可核实/证据缺失 |
| p.4: “When the clock and PCup all are positive edge ...” | RTL 是每个 posedge clk 都触发；PCup 只决定加/不加减；不是 clock gating | 措辞不精确（minor） |
| p.1: “next two specify the target register address and the source register address” | 是 2-bit Rd + 2-bit Rs 共 4 bit | 措辞略混（minor） |
| p.6: “clock can enable PC and Register” | 若指 CE，RTL 无 CE；若指 clock，pc/regs 直接 clk | 与代码不符 |
| p.2: “HOLD can set as 0 or 1 so user can use different states of SW[8]” | a=I[7]，0/1 均存在于程序（PC1/4/11/17 为 0；PC3/6/16 为 1） | ✓ |

### 5.4 建议加入的测试向量（供 TB 用；期望值来自当前 RTL 模型）

| (x1,y1) | 当前 RTL 期望 X2（PC11 保持） | 当前 RTL 期望 Y2（PC16 保持） | 备注 |
|---|---|---|---|
| (40,40) | 70 (`0x46`) | -10 (`0xF6`) | 报告/基本用例；报告误写 80 |
| (1,1) | 20 (`0x14`) | -21 (`0xEB`) | floor 语义；修 round 后为 21/22 等，需按新规格更新 |
| (41,40) | 70 (`0x46`) | -11 (`0xF5`) | 小数舍入示例 |
| (127,127) | -78 (`0xB2`) | 11 (`0x0B`) | x2 回绕；修饱和后为 127/12 |
| (127,-128) | 51 (`0x33`) | 76 (`0x4C`) | y2 回绕；修饱和后为 51/-128 |
| (-127,-105) | 127 (`0x7F`) | -36 (`0xDC`) | 真值 in-range 仍符号翻转；修后 -128/-35 |
| (-128,-128) | 116 (`0x74`) | -52 (`0xCC`) | x2 回绕；修后 -128/-52 |
| (85,-87) | 39 (`0x27`) | 127 (`0x7F`) | 安全区边界 86 之外；y2 翻转 |

测试平台至少应：

1. 复位：`SW[9]=0` 若干拍 → 释放；检查 `PC=0`、LED 最终确定（若加复位，检查 0）。
2. 按 §5.2 流程驱动 SW8/SW[7:0]，在 PC11/PC16 保持时采样 LED；确认 x2/y2 分别显示。
3. 用 `$isunknown` 检查 LED/gpr（当前 RTL 在第一次 ADDI 前 LED 为 X；加复位后应无 X）。
4. 覆盖 `(40,40)`、`(1,1)`、边界 127/-128 以及 0x80 输入（-128），以暴露溢出/floor。
5. 若修复了溢出/舍入，更新期望值并在 README 写明修前/修后差异。

---

## 6. 建议的修复顺序（对原作者/后续维护者）

1. **先修 P0-2/P0-3/P0-4**：LED 寄存器 + regs/LED/PC 完整复位 + SW8 同步/消抖 + reset 同步释放；删除 PC0 的无效 clear。这些改动不改变 40,40 的 70/-10，但消除 latch/X/亚稳态。
2. **决定算术规格**：是保持 floor/8-bit 回绕（则文档限制输入范围 + 加边界测试）还是饱和/宽位 + round。若保持当前行为，至少把 `(127,127)` 等写入已知限制，不能宣称为正确 affine 结果。推荐 §2.4(c) 的 11-bit 合并 round+sat（若允许专用 datapath）或 §2.4(b) 的宽位+round+sat。
3. **把 `counter.sv` 替换为 tick/CE 或删除**；`picoMIPS.sv` 的 `clk` 频率说明写清；若保留 10 Hz，做 50 MHz/5,000,000 的 tick 并加 SDC/STA。
4. **修复报告/README/注释**：X2=70（或说明版本）；MULI 注释；`top 2 bits`/`sync reset`/`prog1` 头/`progMem`；“LED 直读”/“counter 驱动”说法；README 补全；加 TB/Quartus 工程/约束。
5. **PPA 可选**：常量乘法 shift-add（如果 MULI 可限定系数）、ROM 符号化、decoder 化简、LED/复位后的面积/时序复测；先综合再决定，不要盲目流水。
6. **收尾**：修参数化（`2*n`/`[2n-2:n-1]`）、删死代码/重复行、`default_nettype none`、`unique case`、lint、断言；提交前重跑 TB、lint、Quartus 综合并记录版本/结果。

---

## 7. 评审局限与未做的事（诚实声明）

- **未运行** ModelSim/Questa、Quartus、Verilator、Icarus、Yosys 等任何 HDL/综合工具（本机均无）；没有 Fmax、LE、DSP、资源利用率数据。报告的 126 LE、<1% 无法核实，PPA 建议是静态结构分析。
- **未修改**任何仓库 RTL，也未改 `sim/`、`tools/`；只新增 `review/alt_review.md`。
- 数值结论来自**我自写的 Python 行为模型**（不是 HDL 仿真）：模型逐条实现 `prog1` ROM、decoder、`regs` 写回、ALU 的 s8 加/乘与 `mulResult[14:7]`（算术右移 = floor）、HOLD 的 PC 行为、LED 的 ADDI 条件更新；gpr 初值用 None 表示 X，`X*0→X`；对所有 `x,y∈[-128,127]` 穷举。模型没有建模门级/时钟沿/亚稳态、没有建模 `#` 延迟；对 4-state 的其它 X 传播只做了 `%0` 初始 X（`X*0`）的显式建模，足够验证上述结论，但不等价于完整 4-state 仿真。
- 报告 PDF 文本用 pypdf 提取；页码按 PDF 顺序（1–7）引用；`X2 =80` 已通过位置化文本片段核实（不是 pypdf 误读）。
- “126 LE”可能指 Logic Elements；报告未给单位，本报告不将其当作已核实数值。
- 未审查 PDF 中的全部图片/波形（Figures 2/3/4/6/8/9/10）；仅依据文字与 RTL。图里的 testbench/波形若存在，可能包含仓库没有的旧版本；本评审以仓库 RTL 为准。

---

### 附：本次评审覆盖对照（任务点 → 章节）

| 任务要求 | 覆盖位置 |
|---|---|
| LED latch（picoMIPS.sv） | §1.1、P0-2、§5.3 |
| regs 无复位 & `MULI %0,%0,0` 不能清 X | §1.2、P0-3、§5.2 |
| counter 死桩/1-bit/10Hz 数学 | §1.5、P1-2、§3.3 |
| reset 极性/异步、SW[8] 无同步/消抖 | §1.3、§1.4、P0-4 |
| 指令编码/注释错误 | §1.6、§5.2、§5.3、P1-6 |
| MUL floor bias、Q0.7、8-bit 溢出示例、n 硬编码 | §2.1、§2.2、§2.3、§2.4 |
| 常量乘法 shift-add、关键路径、单时钟 CE、LED 寄存器、ROM、decoder、regfile、reset | §3.1–§3.9 |
| 风格/可维护性/工具友好/README/TB/约束 | §4、§5.4 |
| 报告 X1=40,Y1=40 核算；prog1 18 条逐条核对 | §5.1、§5.2、§5.3 |
| 优先级表 | §0.1 |
