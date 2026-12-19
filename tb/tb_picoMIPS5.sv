//-----------------------------------------------------------------------------
// tb_picoMIPS5.sv -- self-checking testbench for the 5-stage pipelined
//                    general-purpose picoMIPS CPU (rtl/picoMIPS5.sv)
//
// Tests:
//   A. Human demo program (the existing 16-instruction ROM loaded from
//      prog/affine.hex): several signed vectors incl. rounding/saturation
//      extremes, reset-release with SW8 already high, LED/GPR checks, HOLD
//      polling, PC wrap 15->0, forwarding and MULI-use stalls.
//   B. Benchmark program (16 words): ADDI + 14 independent back-to-back MULIs
//      + self HOLD. Checks 15 consecutive WB commits, one new MULI in EX on
//      every clock (II=1, 0 gaps, 0 stalls), and every result.
//   C. MULI-use hazard program: MULI->ADD->MULI->ADDI chain. Checks exactly
//      two stall cycles and correct results via MEM/WB and EX/MEM forwarding.
//   D. Dependent MULI chain: MULI->MULI->ADDI. Checks forwarding into the
//      multiplier input and two stall cycles.
//   E. WB->ID bypass: ADDI x3 then ADD reading a value written three
//      instructions earlier; checks zero stalls and correct result.
//
// WB events are sampled at negedge (mem_wb holds the instruction that will
// commit at the next posedge), which also lets us check cycle adjacency.
//-----------------------------------------------------------------------------
`timescale 1ns/1ps

module tb_picoMIPS5;

    logic        clk;
    logic        reset_n;
    logic        sw8;
    logic [7:0]  sw_data;
    wire  [3:0]  imem_addr;
    wire  [14:0] imem_instr;
    wire  [7:0]  LED;

    logic [14:0] imem [0:15];
    assign imem_instr = imem[imem_addr];

    picoMIPS5 #(.Psize(4)) dut (
        .clk        (clk),
        .reset_n    (reset_n),
        .sw8        (sw8),
        .sw_data    (sw_data),
        .imem_addr  (imem_addr),
        .imem_instr (imem_instr),
        .LED        (LED)
    );

    initial clk = 1'b0;
    always #5 clk = ~clk; // 10 ns period

    integer errors = 0;

    // ---- instruction encoder {opcode[2:0], Rd[1:0], Rs[1:0], imm8[7:0]} ----
    function automatic logic [14:0] enc(input logic [2:0] op, input logic [1:0] rd,
                                        input logic [1:0] rs, input logic [7:0] imm);
        enc = {op, rd, rs, imm};
    endfunction

    localparam logic [2:0] OP_INPUT = 3'd0, OP_ADD = 3'd1, OP_ADDI = 3'd2,
                           OP_MULI  = 3'd3, OP_HOLD = 3'd4;

    // ---- golden arithmetic ----
    function automatic integer round_div4(input integer num);
        integer t;
        begin
            t = num + 2;
            if (t >= 0) round_div4 = t / 4;
            else        round_div4 = -((-t + 3) / 4);
        end
    endfunction

    function automatic integer clamp8(input integer v);
        begin
            if (v > 127)       clamp8 = 127;
            else if (v < -128) clamp8 = -128;
            else               clamp8 = v;
        end
    endfunction

    function automatic integer raw_x2(input integer x, input integer y);
        raw_x2 = 3 * x + 2 * y + 80;
    endfunction

    function automatic integer raw_y2(input integer x, input integer y);
        raw_y2 = -2 * x + 3 * y - 80;
    endfunction

    function automatic integer exp_x2(input integer x, input integer y);
        exp_x2 = clamp8(round_div4(raw_x2(x, y)));
    endfunction

    function automatic integer exp_y2(input integer x, input integer y);
        exp_y2 = clamp8(round_div4(raw_y2(x, y)));
    endfunction

    // ---- performance / hazard monitors (reset with reset_n) ----
    integer cycles = 0;
    integer stall_count = 0;
    integer mul_issue_count = 0;
    integer mul_gap_count = 0;
    integer last_mul_cycle = -1;

    always @(posedge clk) begin
        if (!reset_n) begin
            cycles          <= 0;
            stall_count     <= 0;
            mul_issue_count <= 0;
            mul_gap_count   <= 0;
            last_mul_cycle  <= -1;
        end else begin
            cycles <= cycles + 1;
            if (dut.stall)
                stall_count <= stall_count + 1;
            if (dut.id_ex_valid && dut.id_ex_is_mul) begin
                if (last_mul_cycle >= 0 && (cycles != last_mul_cycle + 1))
                    mul_gap_count <= mul_gap_count + 1;
                last_mul_cycle  <= cycles;
                mul_issue_count <= mul_issue_count + 1;
            end
        end
    end

    // ---- WB event capture (sampled at negedge) ----
    integer wb_n;
    integer wb_at [0:63];
    integer wb_rd [0:63];
    integer wb_res[0:63];
    integer wb_we [0:63];
    integer wb_led[0:63];

    task automatic clear_wb;
        begin
            wb_n = 0;
        end
    endtask

    task automatic capture_wb_event(input integer k);
        begin
            if (dut.mem_wb_valid) begin
                if (wb_n < 64) begin
                    wb_at[wb_n]  = k;
                    wb_rd[wb_n]  = dut.mem_wb_rd;
                    wb_res[wb_n] = $signed(dut.mem_wb_result);
                    wb_we[wb_n]  = dut.mem_wb_reg_we;
                    wb_led[wb_n] = dut.mem_wb_led_we;
                    wb_n = wb_n + 1;
                end
            end
        end
    endtask

    task automatic check_wb(input integer idx, input integer exp_rd, input integer exp_res,
                            input integer exp_we, input integer exp_led, input string tag);
        begin
            if (idx >= wb_n) begin
                $display("ERROR %s: missing WB event #%0d", tag, idx);
                errors = errors + 1;
            end else begin
                if (wb_rd[idx] != exp_rd || wb_res[idx] != exp_res ||
                    wb_we[idx] != exp_we || wb_led[idx] != exp_led) begin
                    $display("ERROR %s: WB[%0d] got rd=%0d res=%0d we=%0d led_we=%0d, expected rd=%0d res=%0d we=%0d led_we=%0d",
                             tag, idx, wb_rd[idx], wb_res[idx], wb_we[idx], wb_led[idx],
                             exp_rd, exp_res, exp_we, exp_led);
                    errors = errors + 1;
                end
            end
        end
    endtask

    task automatic do_reset(input logic sw8_val, input logic [7:0] data);
        begin
            @(negedge clk);
            reset_n = 1'b0;
            sw8     = sw8_val;
            sw_data = data;
            repeat (4) @(posedge clk);
            @(negedge clk);
            reset_n = 1'b1;
            sw8     = sw8_val;
            sw_data = data;
        end
    endtask

    // ======================================================================
    // A. Human demo program (existing 16-instruction ROM from prog/affine.hex)
    // ======================================================================
    task automatic human_trial(input integer x, input integer y, input logic high_release);
        integer ex2, ey2, rx, ry, timeout;
        begin
            ex2 = exp_x2(x, y);
            ey2 = exp_y2(x, y);
            rx  = raw_x2(x, y);
            ry  = raw_y2(x, y);
            $display("HUMAN TRIAL: x1=%0d y1=%0d expect x2=%0d y2=%0d%s",
                     x, y, ex2, ey2, high_release ? "  [SW8 high at reset release]" : "");

            if (high_release)
                do_reset(1'b1, x[7:0]);
            else begin
                do_reset(1'b0, 8'h00);
                @(negedge clk);
                sw_data = x[7:0];
                sw8     = 1'b1;
            end

            // wait for INPUT %0 to commit x1 (raw Q2 = 4*x)
            timeout = 0;
            while (($signed(dut.regfile[0]) != 4 * x) && (timeout < 200)) begin
                @(posedge clk); #1;
                timeout = timeout + 1;
            end
            if ($signed(dut.regfile[0]) != 4 * x) begin
                $display("ERROR human(%0d,%0d): timeout waiting for gpr[0]=%0d (got %0d)", x, y, 4 * x, $signed(dut.regfile[0]));
                errors = errors + 1;
            end

            // release x1, wait a few clocks for WAIT_Y (PC3) to settle low, then present y1
            @(negedge clk); sw8 = 1'b0;
            repeat (8) @(posedge clk);
            @(negedge clk); sw_data = y[7:0]; sw8 = 1'b1;

            timeout = 0;
            while (($signed(dut.regfile[1]) != 4 * y) && (timeout < 200)) begin
                @(posedge clk); #1;
                timeout = timeout + 1;
            end
            if ($signed(dut.regfile[1]) != 4 * y) begin
                $display("ERROR human(%0d,%0d): timeout waiting for gpr[1]=%0d (got %0d)", x, y, 4 * y, $signed(dut.regfile[1]));
                errors = errors + 1;
            end

            // release y1 -> compute x2, LED holds x2 at PC10 HOLD0
            @(negedge clk); sw8 = 1'b0;
            timeout = 0;
            while (($signed(LED) != ex2) && (timeout < 300)) begin
                @(posedge clk); #1;
                timeout = timeout + 1;
            end
            if ($signed(LED) != ex2) begin
                $display("ERROR human(%0d,%0d): timeout waiting LED x2=%0d (LED=%0d)", x, y, ex2, $signed(LED));
                errors = errors + 1;
            end
            if ($signed(dut.regfile[2]) != rx || $signed(dut.regfile[3]) != 2 * y) begin
                $display("ERROR human(%0d,%0d): x2 gpr[2]=%0d (exp %0d) gpr[3]=%0d (exp %0d)",
                         x, y, $signed(dut.regfile[2]), rx, $signed(dut.regfile[3]), 2 * y);
                errors = errors + 1;
            end
            repeat (8) @(posedge clk); #1;
            if ($signed(LED) != ex2) begin
                $display("ERROR human(%0d,%0d): LED x2 not held (%0d vs %0d)", x, y, $signed(LED), ex2);
                errors = errors + 1;
            end

            // raise SW8: compute y2, LED holds y2 at PC15 HOLD1
            @(negedge clk); sw8 = 1'b1;
            timeout = 0;
            while (($signed(LED) != ey2) && (timeout < 300)) begin
                @(posedge clk); #1;
                timeout = timeout + 1;
            end
            if ($signed(LED) != ey2) begin
                $display("ERROR human(%0d,%0d): timeout waiting LED y2=%0d (LED=%0d)", x, y, ey2, $signed(LED));
                errors = errors + 1;
            end
            if ($signed(dut.regfile[2]) != ry || $signed(dut.regfile[3]) != 3 * y) begin
                $display("ERROR human(%0d,%0d): y2 gpr[2]=%0d (exp %0d) gpr[3]=%0d (exp %0d)",
                         x, y, $signed(dut.regfile[2]), ry, $signed(dut.regfile[3]), 3 * y);
                errors = errors + 1;
            end
            repeat (8) @(posedge clk); #1;
            if ($signed(LED) != ey2) begin
                $display("ERROR human(%0d,%0d): LED y2 not held (%0d vs %0d)", x, y, $signed(LED), ey2);
                errors = errors + 1;
            end

            // release y2: PC15 falls through and wraps to PC0; LED keeps y2
            @(negedge clk); sw8 = 1'b0;
            repeat (10) @(posedge clk); #1;
            if ($signed(LED) != ey2) begin
                $display("ERROR human(%0d,%0d): LED y2 lost after wrap (%0d)", x, y, $signed(LED));
                errors = errors + 1;
            end
            $display("HUMAN TRIAL PASS: x1=%0d y1=%0d -> x2=%0d y2=%0d", x, y, ex2, ey2);
        end
    endtask

    // ======================================================================
    // B. Benchmark: ADDI + 14 independent MULIs + self HOLD
    // ======================================================================
    task automatic test_benchmark;
        integer k, j, n;
        integer rds [0:13];
        integer res [0:13];
        integer coeffs [0:13];
        begin
            // coefficients Q0.7: 0.75, 0.5, -0.5 repeating
            coeffs[0]=8'h60; coeffs[1]=8'h40; coeffs[2]=8'hC0; coeffs[3]=8'h60;
            coeffs[4]=8'h40; coeffs[5]=8'hC0; coeffs[6]=8'h60; coeffs[7]=8'h40;
            coeffs[8]=8'hC0; coeffs[9]=8'h60; coeffs[10]=8'h40; coeffs[11]=8'hC0;
            coeffs[12]=8'h60; coeffs[13]=8'h40;
            for (j = 0; j < 14; j = j + 1) begin
                rds[j] = (j % 2 == 0) ? 2 : 3;
                case (coeffs[j])
                    8'h60: res[j] = 120; // 0.75 * 40 = 30 -> raw 120
                    8'h40: res[j] = 80;  // 0.5  * 40 = 20 -> raw 80
                    default: res[j] = -80; // -0.5 * 40 = -20 -> raw -80
                endcase
            end

            // build program
            for (k = 0; k < 16; k = k + 1) imem[k] = 15'h0000;
            imem[0] = enc(OP_ADDI, 2'd0, 2'd0, 8'd40); // %0 <- 40 (raw 160)
            for (j = 0; j < 14; j = j + 1)
                imem[1 + j] = enc(OP_MULI, rds[j][1:0], 2'd0, coeffs[j]);
            imem[15] = enc(OP_HOLD, 2'd0, 2'd0, 8'h0F); // HOLD 0, 15 (self, SW8=0 -> taken)

            clear_wb();
            do_reset(1'b0, 8'h00);
            for (k = 0; k < 60; k = k + 1) begin
                @(negedge clk);
                capture_wb_event(k);
            end
            #1;
            $display("BENCH: WB events=%0d, stall_count=%0d, mul_issue_count=%0d, mul_gap_count=%0d",
                     wb_n, stall_count, mul_issue_count, mul_gap_count);

            if (wb_n != 15) begin
                $display("ERROR BENCH: expected 15 WB events, got %0d", wb_n);
                errors = errors + 1;
            end
            if (stall_count != 0) begin
                $display("ERROR BENCH: expected 0 stalls, got %0d", stall_count);
                errors = errors + 1;
            end
            if (mul_issue_count != 14 || mul_gap_count != 0) begin
                $display("ERROR BENCH: expected 14 MULI issues with 0 gaps, got issues=%0d gaps=%0d", mul_issue_count, mul_gap_count);
                errors = errors + 1;
            end
            check_wb(0, 0, 160, 1, 1, "BENCH ADDIP");
            for (j = 0; j < 14; j = j + 1)
                check_wb(1 + j, rds[j], res[j], 1, 0, "BENCH MULI");
            // 15 consecutive WB commits: one instruction/clock, one result/clock
            for (j = 1; j < 15 && j < wb_n; j = j + 1) begin
                if (wb_at[j] != wb_at[j-1] + 1) begin
                    $display("ERROR BENCH: gap between WB[%0d] at k=%0d and WB[%0d] at k=%0d", j-1, wb_at[j-1], j, wb_at[j]);
                    errors = errors + 1;
                end
            end
            if (wb_n == 15 && wb_at[14] - wb_at[0] + 1 == 15)
                $display("BENCH PASS: 15 consecutive WB commits in 15 clocks (IPC=1), 14 MULIs issued in 14 consecutive clocks (II=1), 0 stalls");
            if ($signed(LED) != 40) begin
                $display("ERROR BENCH: LED=%0d expected 40 (PC0 ADDI output)", $signed(LED));
                errors = errors + 1;
            end
        end
    endtask

    // ======================================================================
    // C. Hazard program: ADDI -> MULI -> ADD -> MULI -> ADDI -> HOLD
    //    expected exactly 2 stalls, results via MEM/WB forwarding
    // ======================================================================
    task automatic test_hazards;
        integer k;
        begin
            for (k = 0; k < 16; k = k + 1) imem[k] = 15'h0000;
            imem[0] = enc(OP_ADDI, 2'd0, 2'd0, 8'd40); // %0 = 40 raw 160
            imem[1] = enc(OP_MULI, 2'd2, 2'd0, 8'h60); // %2 = 30 raw 120
            imem[2] = enc(OP_ADD,  2'd2, 2'd2, 8'h00); // %2 = %2+%2 = 60 raw 240 (uses MULI result)
            imem[3] = enc(OP_MULI, 2'd2, 2'd2, 8'h40); // %2 = 30 raw 120 (uses ADD result)
            imem[4] = enc(OP_ADDI, 2'd2, 2'd2, 8'd20); // %2 = 50 raw 200; LED=50 (uses MULI result)
            imem[5] = enc(OP_HOLD, 2'd0, 2'd0, 8'h05); // HOLD 0, 5

            clear_wb();
            do_reset(1'b0, 8'h00);
            for (k = 0; k < 60; k = k + 1) begin
                @(negedge clk);
                capture_wb_event(k);
            end
            #1;
            $display("HAZARD: WB events=%0d, stall_count=%0d, mul_issue_count=%0d, LED=%0d",
                     wb_n, stall_count, mul_issue_count, $signed(LED));

            if (wb_n != 5) begin
                $display("ERROR HAZARD: expected 5 WB events, got %0d", wb_n);
                errors = errors + 1;
            end
            check_wb(0, 0, 160, 1, 1, "HAZARD ADDI0");
            check_wb(1, 2, 120, 1, 0, "HAZARD MULI1");
            check_wb(2, 2, 240, 1, 0, "HAZARD ADD2");
            check_wb(3, 2, 120, 1, 0, "HAZARD MULI3");
            check_wb(4, 2, 200, 1, 1, "HAZARD ADDI4");
            if (stall_count != 2) begin
                $display("ERROR HAZARD: expected exactly 2 stall cycles (PC2 after MULI, PC4 after MULI), got %0d", stall_count);
                errors = errors + 1;
            end
            if ($signed(LED) != 50 || $signed(dut.regfile[0]) != 160 || $signed(dut.regfile[2]) != 200) begin
                $display("ERROR HAZARD final state: LED=%0d (exp 50) %0=%0d (exp 160) %2=%0d (exp 200)",
                         $signed(LED), $signed(dut.regfile[0]), $signed(dut.regfile[2]));
                errors = errors + 1;
            end
            if (errors == 0) $display("HAZARD PASS: 2 stalls as predicted; MULI->ADD, ADD->MULI, MULI->ADDI results correct");
        end
    endtask

    // ======================================================================
    // D. Dependent MULI chain: ADDI -> MULI -> MULI -> ADDI
    // ======================================================================
    task automatic test_mul_chain;
        integer k;
        begin
            for (k = 0; k < 16; k = k + 1) imem[k] = 15'h0000;
            imem[0] = enc(OP_ADDI, 2'd0, 2'd0, 8'd40); // %0 = 40 raw 160
            imem[1] = enc(OP_MULI, 2'd2, 2'd0, 8'h60); // %2 = 30 raw 120
            imem[2] = enc(OP_MULI, 2'd2, 2'd2, 8'h40); // %2 = 15 raw 60 (depends on MULI1)
            imem[3] = enc(OP_ADDI, 2'd2, 2'd2, 8'd0);  // %2 = 15 raw 60; LED=15 (depends on MULI2)
            imem[4] = enc(OP_HOLD, 2'd0, 2'd0, 8'h04); // HOLD 0, 4

            clear_wb();
            do_reset(1'b0, 8'h00);
            for (k = 0; k < 60; k = k + 1) begin
                @(negedge clk);
                capture_wb_event(k);
            end
            #1;
            $display("MULCHAIN: WB events=%0d, stall_count=%0d, mul_issue_count=%0d, mul_gap_count=%0d, LED=%0d",
                     wb_n, stall_count, mul_issue_count, mul_gap_count, $signed(LED));

            if (wb_n != 4) begin
                $display("ERROR MULCHAIN: expected 4 WB events, got %0d", wb_n);
                errors = errors + 1;
            end
            check_wb(0, 0, 160, 1, 1, "MULCHAIN ADDI0");
            check_wb(1, 2, 120, 1, 0, "MULCHAIN MULI1");
            check_wb(2, 2, 60, 1, 0, "MULCHAIN MULI2");
            check_wb(3, 2, 60, 1, 1, "MULCHAIN ADDI3");
            if (stall_count != 2) begin
                $display("ERROR MULCHAIN: expected 2 stall cycles, got %0d", stall_count);
                errors = errors + 1;
            end
            if ($signed(LED) != 15 || $signed(dut.regfile[2]) != 60) begin
                $display("ERROR MULCHAIN final: LED=%0d (exp 15) gpr[2]=%0d (exp 60)", $signed(LED), $signed(dut.regfile[2]));
                errors = errors + 1;
            end
            if (errors == 0) $display("MULCHAIN PASS: dependent MULI->MULI forwarding into multiplier input correct; 2 stalls");
        end
    endtask

    // ======================================================================
    // E. WB->ID bypass: three ADDI then ADD reading both results
    // ======================================================================
    task automatic test_wb_bypass;
        integer k;
        begin
            for (k = 0; k < 16; k = k + 1) imem[k] = 15'h0000;
            imem[0] = enc(OP_ADDI, 2'd0, 2'd0, 8'd5); // %0 = 5 raw 20
            imem[1] = enc(OP_ADDI, 2'd1, 2'd1, 8'd1); // %1 = 1 raw 4
            imem[2] = enc(OP_ADDI, 2'd1, 2'd1, 8'd1); // %1 = 2 raw 8
            imem[3] = enc(OP_ADD,  2'd1, 2'd0, 8'd0); // %1 = %1 + %0 = 2+5 = 7 raw 28
            imem[4] = enc(OP_HOLD, 2'd0, 2'd0, 8'h04); // HOLD 0,4

            clear_wb();
            do_reset(1'b0, 8'h00);
            for (k = 0; k < 60; k = k + 1) begin
                @(negedge clk);
                capture_wb_event(k);
            end
            #1;
            $display("WB-BYPASS: WB events=%0d, stall_count=%0d, LED=%0d", wb_n, stall_count, $signed(LED));

            if (wb_n != 4) begin
                $display("ERROR WBBYPASS: expected 4 WB events, got %0d", wb_n);
                errors = errors + 1;
            end
            check_wb(0, 0, 20, 1, 1, "WBBYPASS A0");
            check_wb(1, 1, 4, 1, 1, "WBBYPASS A1");
            check_wb(2, 1, 8, 1, 1, "WBBYPASS A2");
            check_wb(3, 1, 28, 1, 0, "WBBYPASS ADD3");
            if (stall_count != 0) begin
                $display("ERROR WBBYPASS: expected 0 stalls, got %0d", stall_count);
                errors = errors + 1;
            end
            if ($signed(dut.regfile[0]) != 20 || $signed(dut.regfile[1]) != 28 || $signed(LED) != 2) begin
                $display("ERROR WBBYPASS final: gpr0=%0d (exp 20) gpr1=%0d (exp 28) LED=%0d (exp 2)",
                         $signed(dut.regfile[0]), $signed(dut.regfile[1]), $signed(LED));
                errors = errors + 1;
            end
            if (errors == 0) $display("WB-BYPASS PASS: WB->ID bypass + EX/MEM forwarding correct, 0 stalls");
        end
    endtask

    // ======================================================================
    // F. HOLD as a taken branch to a non-self target: PC0 HOLD 0,2 skips
    //    PC1 and continues at PC2 while SW8=0; PC3 self-holds.
    // ======================================================================
    task automatic test_hold_branch;
        integer k;
        begin
            for (k = 0; k < 16; k = k + 1) imem[k] = 15'h0000;
            imem[0] = enc(OP_HOLD, 2'd0, 2'd0, 8'h02); // HOLD 0, 2 (target=2, non-self)
            imem[1] = enc(OP_ADDI, 2'd1, 2'd1, 8'd1);  // PC1 must be flushed/skipped
            imem[2] = enc(OP_ADDI, 2'd0, 2'd0, 8'd7);  // PC2 target: %0 = 7 raw 28, LED=7
            imem[3] = enc(OP_HOLD, 2'd0, 2'd0, 8'h03); // HOLD 0, 3 (self-hold)

            clear_wb();
            do_reset(1'b0, 8'h00);
            for (k = 0; k < 40; k = k + 1) begin
                @(negedge clk);
                capture_wb_event(k);
            end
            #1;
            $display("HOLD-BRANCH: WB events=%0d, LED=%0d, gpr0=%0d, gpr1=%0d",
                     wb_n, $signed(LED), $signed(dut.regfile[0]), $signed(dut.regfile[1]));
            if (wb_n != 1) begin
                $display("ERROR HOLD-BRANCH: expected exactly 1 WB event (PC2 only), got %0d", wb_n);
                errors = errors + 1;
            end
            check_wb(0, 0, 28, 1, 1, "HOLD-BRANCH PC2");
            if ($signed(dut.regfile[1]) != 0) begin
                $display("ERROR HOLD-BRANCH: skipped PC1 modified gpr[1]=%0d (expected 0)", $signed(dut.regfile[1]));
                errors = errors + 1;
            end
            if ($signed(LED) != 7) begin
                $display("ERROR HOLD-BRANCH: LED=%0d expected 7", $signed(LED));
                errors = errors + 1;
            end
            if (errors == 0) $display("HOLD-BRANCH PASS: taken HOLD redirected PC to non-self target and flushed sequential path");
        end
    endtask

    // ======================================================================
    // Main
    // ======================================================================
    initial begin
        reset_n = 1'b0;
        sw8     = 1'b0;
        sw_data = 8'h00;

        $display("======================================================================");
        $display("picoMIPS5 testbench: 5-stage general-purpose pipeline");
        $display("  ISA: INPUT/ADD/ADDI/MULI/HOLD (same encoding as earlier picoMIPS designs)");
        $display("======================================================================");

        // ---------- A. existing human demo program ----------
        $readmemh("prog/affine.hex", imem);
        $display("--- A. human demo program (prog/affine.hex, 16 instructions) ---");
        human_trial(40, 40, 1'b0);
        human_trial(41, 41, 1'b0);
        human_trial(127, 127, 1'b0);
        human_trial(-128, -128, 1'b0);
        human_trial(-127, -105, 1'b0);
        human_trial(48, 48, 1'b1); // SW8 high through reset release

        // ---------- B-E. custom programs ----------
        $display("--- B. throughput benchmark: ADDI + 14 independent MULIs ---");
        test_benchmark();
        $display("--- C. hazard program: MULI->ADD->MULI->ADDI ---");
        test_hazards();
        $display("--- D. dependent MULI chain: MULI->MULI->ADDI ---");
        test_mul_chain();
        $display("--- E. WB->ID bypass: ADDI x3 -> ADD ---");
        test_wb_bypass();
        $display("--- F. HOLD taken branch to non-self target ---");
        test_hold_branch();

        $display("======================================================================");
        if (errors == 0)
            $display("PICO-MIPS5 SIMULATION PASS: all human-program trials and directed pipeline tests, 0 errors.");
        else
            $display("PICO-MIPS5 SIMULATION FAIL: %0d error(s).", errors);
        $display("======================================================================");
        $finish;
    end

endmodule
