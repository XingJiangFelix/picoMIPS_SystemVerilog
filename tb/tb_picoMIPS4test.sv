//-----------------------------------------------------------------------------
// tb_picoMIPS4test.sv -- board-level testbench for the DE0 top wrapper
//
// Exercises the complete path: reset synchronizer, 2-FF input synchronizers,
// SW8 debounce counter, tick generator, picoMIPS core and LED register.
// The dividers are scaled down for simulation:
//   TICK_DIV = 8        -> one instruction tick every 8 fast clocks
//   DEBOUNCE_LOG2 = 3   -> SW8 must be stable for 8 fast clocks
// The structure is identical to the synthesis defaults (5,000,000 / 19).
//-----------------------------------------------------------------------------
`timescale 1ns/1ps

module tb_picoMIPS4test;

    logic       clk;
    logic [7:0] sw_data;
    logic       sw_hs;    // raw SW[8]
    logic       sw_rst_n; // raw SW[9]
    wire  [7:0] LED;

    // Synthesis defaults are TICK_DIV=5_000_000, DEBOUNCE_LOG2=19.
    // Scaled values keep this board-level simulation short.
    localparam int unsigned TICK_DIV_SIM      = 8;
    localparam int unsigned DEBOUNCE_LOG2_SIM = 3;

    picoMIPS4test #(
        .TICK_DIV      (TICK_DIV_SIM),
        .DEBOUNCE_LOG2 (DEBOUNCE_LOG2_SIM)
    ) dut (
        .fastclk      (clk),
        .SW_DATA      (sw_data),
        .SW_HANDSHAKE (sw_hs),
        .SW_RESET_N   (sw_rst_n),
        .LED          (LED)
    );

    initial clk = 1'b0;
    always #5 clk = ~clk; // 10 ns period in simulation

    integer errors = 0;
    integer trials = 0;

    // ---------------- golden arithmetic --------------------------------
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

    function automatic integer exp_x2(input integer x, input integer y);
        exp_x2 = clamp8(round_div4(3 * x + 2 * y + 80));
    endfunction

    function automatic integer exp_y2(input integer x, input integer y);
        exp_y2 = clamp8(round_div4(-2 * x + 3 * y - 80));
    endfunction

    task automatic wait_pc(input logic [4:0] target, input integer maxcyc, input string where);
        integer c;
        begin
            c = 0;
            while ((dut.u_core.PCout !== target) && (c < maxcyc)) begin
                @(posedge clk); #1;
                c = c + 1;
            end
            if (dut.u_core.PCout !== target) begin
                $display("ERROR t=%0t %s: timeout waiting for PC=%0d (PC=%0d, sw8=%b, tick=%b)",
                         $time, where, target, dut.u_core.PCout, dut.sw8, dut.tick);
                errors = errors + 1;
            end
        end
    endtask

    task automatic expect_led(input integer exp, input string where);
        integer got;
        begin
            got = $signed(LED);
            if (got !== exp) begin
                $display("ERROR t=%0t %s: LED=%0d expected %0d", $time, where, got, exp);
                errors = errors + 1;
            end
        end
    endtask

    task automatic pulse_reset;
        begin
            @(negedge clk);
            sw_rst_n = 1'b0;
            sw_hs    = 1'b0;
            sw_data  = 8'h00;
            repeat (6) @(posedge clk);
            #1;
            if (LED !== 8'h00 || dut.u_core.PCout !== 5'd0) begin
                $display("ERROR t=%0t reset: LED=%h PC=%0d", $time, LED, dut.u_core.PCout);
                errors = errors + 1;
            end
            @(negedge clk);
            sw_rst_n = 1'b1;
            repeat (4) @(posedge clk);
            #1;
        end
    endtask

    task automatic run_top_trial(input integer x, input integer y, input logic high_release);
        integer ex2, ey2;
        begin
            trials = trials + 1;
            ex2 = exp_x2(x, y);
            ey2 = exp_y2(x, y);
            $display("TOP TRIAL %0d: x1=%0d y1=%0d expect x2=%0d y2=%0d%s",
                     trials, x, y, ex2, ey2, high_release ? " [SW8 already high at reset release]" : "");

            if (high_release) begin
                // Assert reset with SW8 already high and x1 on the data switches.
                @(negedge clk);
                sw_rst_n = 1'b0;
                sw_hs    = 1'b1;
                sw_data  = x[7:0];
                repeat (6) @(posedge clk);
                @(negedge clk);
                sw_rst_n = 1'b1;
                // Debounce needs (2 sync + 8) clocks; then HOLD0 passes at a tick.
                wait_pc(5'd2, 300, "high-release: x1 captured");
                if ($signed(dut.u_core.u_regs.regfile[0]) !== 4 * x) begin
                    $display("ERROR t=%0t high-release gpr[0]=%0d expected %0d", $time,
                             $signed(dut.u_core.u_regs.regfile[0]), 4 * x);
                    errors = errors + 1;
                end
            end else begin
                pulse_reset();
                // --- present x1 and raise SW8 ---
                @(negedge clk);
                sw_data = x[7:0];
                sw_hs   = 1'b1;
                wait_pc(5'd2, 300, "x1 captured");
                if ($signed(dut.u_core.u_regs.regfile[0]) !== 4 * x) begin
                    $display("ERROR t=%0t gpr[0]=%0d expected %0d", $time,
                             $signed(dut.u_core.u_regs.regfile[0]), 4 * x);
                    errors = errors + 1;
                end
            end

            // --- lower SW8: wait for debounce + tick, PC -> 3 ---
            @(negedge clk);
            sw_hs = 1'b0;
            wait_pc(5'd3, 300, "PC3 after x1 commit");

            // --- present y1 and raise SW8 ---
            @(negedge clk);
            sw_data = y[7:0];
            sw_hs   = 1'b1;
            wait_pc(5'd5, 300, "y1 captured");
            if ($signed(dut.u_core.u_regs.regfile[1]) !== 4 * y) begin
                $display("ERROR t=%0t gpr[1]=%0d expected %0d", $time,
                         $signed(dut.u_core.u_regs.regfile[1]), 4 * y);
                errors = errors + 1;
            end

            // --- lower SW8: run to x2 result at PC10 ---
            @(negedge clk);
            sw_hs = 1'b0;
            wait_pc(5'd10, 600, "x2 result at PC10");
            expect_led(ex2, "top-level x2");
            // hold a few ticks: PC and LED must stay
            repeat (3 * TICK_DIV_SIM) @(posedge clk);
            #1;
            if (dut.u_core.PCout !== 5'd10 || $signed(LED) !== ex2) begin
                $display("ERROR t=%0t top x2 hold failed: PC=%0d LED=%0d", $time, dut.u_core.PCout, $signed(LED));
                errors = errors + 1;
            end

            // --- raise SW8: compute y2 at PC15 ---
            @(negedge clk);
            sw_hs = 1'b1;
            wait_pc(5'd15, 600, "y2 result at PC15");
            expect_led(ey2, "top-level y2");
            repeat (3 * TICK_DIV_SIM) @(posedge clk);
            #1;
            if (dut.u_core.PCout !== 5'd15 || $signed(LED) !== ey2) begin
                $display("ERROR t=%0t top y2 hold failed: PC=%0d LED=%0d", $time, dut.u_core.PCout, $signed(LED));
                errors = errors + 1;
            end

            // --- lower SW8: wrap back to PC0, LED retains y2 ---
            @(negedge clk);
            sw_hs = 1'b0;
            wait_pc(5'd0, 300, "wrap to PC0");
            expect_led(ey2, "top-level LED retains y2 after wrap");
            $display("TOP TRIAL %0d PASS: x1=%0d y1=%0d -> x2=%0d y2=%0d", trials, x, y, ex2, ey2);
        end
    endtask

    initial begin
        sw_rst_n = 1'b0;
        sw_hs    = 1'b0;
        sw_data  = 8'h00;

        $display("======================================================================");
        $display("picoMIPS4test board-level simulation (scaled TICK_DIV=%0d, DEBOUNCE_LOG2=%0d)",
                 TICK_DIV_SIM, DEBOUNCE_LOG2_SIM);
        $display("======================================================================");

        // --- 1. Debounce / glitch-rejection check ---------------------------
        pulse_reset();
        // A short SW8 pulse (4 fast clocks) is shorter than the 8-clock debounce
        // window; it must NOT be seen as a handshake edge.
        @(negedge clk); sw_hs = 1'b1;
        repeat (4) @(posedge clk);
        @(negedge clk); sw_hs = 1'b0;
        repeat (60) @(posedge clk);
        #1;
        if (dut.u_core.PCout !== 5'd0 || dut.sw8 !== 1'b0) begin
            $display("ERROR t=%0t glitch was not rejected: PC=%0d sw8=%b", $time, dut.u_core.PCout, dut.sw8);
            errors = errors + 1;
        end else begin
            $display("GLITCH TEST PASS: 4-clock SW8 pulse ignored (debounce=%0d clocks)", 1 << DEBOUNCE_LOG2_SIM);
        end

        // --- 2. Normal trials -------------------------------------------------
        run_top_trial(40, 40, 1'b0);
        run_top_trial(41, 41, 1'b0);
        run_top_trial(127, 127, 1'b0);
        run_top_trial(-128, -128, 1'b0);

        // --- 3. SW8 held high through reset release ---------------------------
        run_top_trial(48, 48, 1'b1);
        run_top_trial(-128, 127, 1'b1);

        $display("======================================================================");
        if (errors == 0)
            $display("TOP-LEVEL SIMULATION PASS: %0d trials, 0 errors.", trials);
        else
            $display("TOP-LEVEL SIMULATION FAIL: %0d error(s).", errors);
        $display("======================================================================");
        $finish;
    end

endmodule
