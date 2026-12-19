//-----------------------------------------------------------------------------
// tb_picoMIPS.sv -- self-checking testbench for the optimized picoMIPS core
//
// Instantiates the core directly with ce=1 (one instruction step per clock)
// and drives the already-conditioned sw8 / sw_data inputs. The full top level
// (tick generator, synchronizers, debounce, reset synchronizer) is covered
// separately by tb_picoMIPS4test.sv.
//
// Expected arithmetic (Q9.2 datapath, exact for the demo coefficients):
//   x2 =  0.75*x1 + 0.5*y1 + 20   -> rounded integer, saturated to int8
//   y2 = -0.5*x1  + 0.75*y1 - 20  -> rounded integer, saturated to int8
// In Q2 raw units: raw_x2 = 3*x + 2*y + 80, raw_y2 = -2*x + 3*y - 80,
// LED = sat8( round_half_up(raw / 4) ).
//-----------------------------------------------------------------------------
`timescale 1ns/1ps

module tb_picoMIPS;

    logic       clk;
    logic       reset_n;
    logic       ce;
    logic       sw8;
    logic [7:0] sw_data;
    wire  [7:0] LED;

    picoMIPS dut (
        .clk     (clk),
        .reset_n (reset_n),
        .ce      (ce),
        .sw8     (sw8),
        .sw_data (sw_data),
        .LED     (LED)
    );

    initial clk = 1'b0;
    always #5 clk = ~clk; // 10 ns period

    // ------------------------------------------------------------------
    // Machine-readable commit trace for tb/iss.py (per-instruction compare)
    //
    // At every rising edge where the core commits an instruction, capture the
    // pre-edge PC/opcode/register-write/LED-write strobes; at the following
    // falling edge (after state and LED have settled) print one TRACE line.
    // Reset is reported as TRACE_RESET so the ISS can mirror the register/LED
    // clear. The trace is purely observational; it does not drive the DUT.
    //
    // Format:
    //   TRACE pc=<0..15> op=<0..7> rd=<0..3> we=<0|1> wdata=<signed> \
    //         led_we=<0|1> led=<signed> sw8=<0|1> data=<signed raw SW[7:0]>
    // `data` lets the ISS independently predict INPUT's writeback value;
    // `sw8` lets it resolve HOLD branch decisions.
    // ------------------------------------------------------------------
    logic               tr_reset;
    logic               tr_valid;
    logic [3:0]         tr_pc;
    logic [2:0]         tr_op;
    logic [1:0]         tr_rd;
    logic               tr_we;
    logic signed [10:0] tr_wdata;
    logic               tr_ledwe;
    logic               tr_sw8;
    logic signed [7:0]  tr_data;

    always @(posedge clk) begin
        tr_reset <= ~reset_n;
        tr_valid <= reset_n && dut.pc_ce;
        tr_pc    <= dut.PCout;
        tr_op    <= dut.opcode;
        tr_rd    <= dut.rd_no;
        tr_we    <= dut.reg_we;
        tr_wdata <= $signed(dut.reg_wdata);
        tr_ledwe <= dut.led_update;
        tr_sw8   <= dut.sw8;
        tr_data  <= $signed(dut.sw_data);
    end

    always @(negedge clk) begin
        if (tr_reset)
            $display("TRACE_RESET");
        else if (tr_valid)
            $display("TRACE pc=%0d op=%0d rd=%0d we=%0d wdata=%0d led_we=%0d led=%0d sw8=%0d data=%0d",
                     tr_pc, tr_op, tr_rd, tr_we, $signed(tr_wdata), tr_ledwe, $signed(LED), tr_sw8, tr_data);
    end

    integer errors = 0;
    integer trials = 0;

    // ------------------------------------------------------------------
    // Golden arithmetic (integer model of the fixed-point datapath)
    // ------------------------------------------------------------------
    function automatic integer round_div4(input integer num);
        // round-to-nearest, ties toward +infinity, matching (num + 2) >>> 2
        integer t;
        begin
            t = num + 2;
            if (t >= 0)
                round_div4 = t / 4;
            else
                round_div4 = -((-t + 3) / 4);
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

    // ------------------------------------------------------------------
    // Helpers
    // ------------------------------------------------------------------
    task automatic wait_pc(input logic [4:0] target, input integer maxcyc, input string where);
        integer c;
        begin
            c = 0;
            while ((dut.PCout !== target) && (c < maxcyc)) begin
                @(posedge clk); #1;
                c = c + 1;
            end
            if (dut.PCout !== target) begin
                $display("ERROR t=%0t %s: timeout waiting for PC=%0d (PC=%b)", $time, where, target, dut.PCout);
                errors = errors + 1;
            end
        end
    endtask

    task automatic expect_led(input integer exp, input string where);
        integer got;
        begin
            got = $signed(LED);
            if (got !== exp) begin
                $display("ERROR t=%0t %s: LED=%0d (0x%02h) expected %0d", $time, where, got, LED, exp);
                errors = errors + 1;
            end
        end
    endtask

    task automatic expect_reg(input integer idx, input integer exp, input string where);
        integer got;
        begin
            got = $signed(dut.u_regs.regfile[idx]);
            if (got !== exp) begin
                $display("ERROR t=%0t %s: gpr[%0d]=%0d expected %0d", $time, where, idx, got, exp);
                errors = errors + 1;
            end
        end
    endtask

    // Reset the core and leave it at PC=0 with a clean state.
    task automatic do_reset(input logic sw8_val, input logic [7:0] data);
        begin
            @(negedge clk);
            reset_n = 1'b0;
            sw8     = sw8_val;
            sw_data = data;
            ce      = 1'b1;
            repeat (3) @(posedge clk);
            #1;
            if (dut.PCout !== 5'd0 || LED !== 8'h00) begin
                $display("ERROR t=%0t reset: PC=%b LED=%h (expected 0 / 00)", $time, dut.PCout, LED);
                errors = errors + 1;
            end
            expect_reg(0, 0, "reset");
            expect_reg(1, 0, "reset");
            expect_reg(2, 0, "reset");
            expect_reg(3, 0, "reset");
            @(negedge clk);
            reset_n = 1'b1;
            #1;
        end
    endtask

    // One complete x1,y1 -> x2,y2 trial with reset first.
    // high_release=1: SW8 is already high when reset is released and x1 is
    // already on the data switches; the core must still sample x1 correctly.
    task automatic run_trial(input integer x, input integer y, input logic high_release);
        integer ex2, ey2;
        integer r_x, r_y;
        begin
            trials = trials + 1;
            ex2 = exp_x2(x, y);
            ey2 = exp_y2(x, y);
            r_x = raw_x2(x, y);
            r_y = raw_y2(x, y);
            $display("TRIAL %0d: x1=%0d y1=%0d  expect x2=%0d (raw %0d) y2=%0d (raw %0d)%s",
                     trials, x, y, ex2, r_x, ey2, r_y, high_release ? "  [SW8 high through reset]" : "");

            if (high_release) begin
                do_reset(1'b1, x[7:0]);
                wait_pc(5'd2, 20, "high-release: x1 capture");
                expect_reg(0, 4 * x, "high-release: gpr[0] must equal x1 in Q2");
                expect_reg(1, 0, "high-release: gpr[1] still reset");
            end else begin
                do_reset(1'b0, 8'h00);
                wait_pc(5'd0, 5, "idle at PC0");
                // --- load x1: SW8 rises with x1 on the data switches ---
                @(negedge clk);
                sw_data = x[7:0];
                sw8     = 1'b1;
                wait_pc(5'd2, 20, "x1 capture");
                expect_reg(0, 4 * x, "gpr[0] must equal x1 in Q2");
                expect_reg(1, 0, "gpr[1] still reset");
            end
            // both paths converge at PC2, SW8 still high

            // --- commit x1: SW8 falls ---
            @(negedge clk);
            sw8 = 1'b0;
            wait_pc(5'd3, 20, "x1 commit -> PC3");

            // --- load y1: SW8 rises with y1 on the data switches ---
            @(negedge clk);
            sw_data = y[7:0];
            sw8     = 1'b1;
            wait_pc(5'd5, 20, "y1 capture");
            expect_reg(1, 4 * y, "gpr[1] must equal y1 in Q2");
            expect_reg(0, 4 * x, "gpr[0] must still equal x1 in Q2");

            // --- commit y1: SW8 falls; x2 is computed and held at PC10 ---
            @(negedge clk);
            sw8 = 1'b0;
            wait_pc(5'd10, 120, "x2 ready at PC10");
            expect_led(ex2, "x2 LED at PC10");
            expect_reg(2, r_x, "gpr[2] raw Q2 x2");
            expect_reg(3, 2 * y, "gpr[3] raw Q2 (0.5*y1)");

            // HOLD dwell: PC and LED must not move while SW8 stays low
            repeat (4) begin
                @(posedge clk); #1;
                if (dut.PCout !== 5'd10 || $signed(LED) !== ex2) begin
                    $display("ERROR t=%0t x2 HOLD dwell: PC=%0d LED=%0d", $time, dut.PCout, $signed(LED));
                    errors = errors + 1;
                end
            end

            // --- release x2: SW8 rises; y2 is computed and held at PC15 ---
            @(negedge clk);
            sw8 = 1'b1;
            wait_pc(5'd15, 120, "y2 ready at PC15");
            expect_led(ey2, "y2 LED at PC15");
            expect_reg(2, r_y, "gpr[2] raw Q2 y2");
            expect_reg(3, 3 * y, "gpr[3] raw Q2 (0.75*y1)");

            // HOLD dwell: PC and LED must not move while SW8 stays high
            repeat (3) begin
                @(posedge clk); #1;
                if (dut.PCout !== 5'd15 || $signed(LED) !== ey2) begin
                    $display("ERROR t=%0t y2 HOLD dwell: PC=%0d LED=%0d", $time, dut.PCout, $signed(LED));
                    errors = errors + 1;
                end
            end

            // --- release y2: SW8 falls; 4-bit PC increments and wraps PC15 -> PC0 ---
            @(negedge clk);
            sw8 = 1'b0;
            wait_pc(5'd0, 20, "wrap back to PC0");
            expect_led(ey2, "LED retains y2 after wrap");
            if (dut.u_mul.busy !== 1'b0) begin
                $display("ERROR t=%0t multiplier still busy after wrap", $time);
                errors = errors + 1;
            end
            $display("TRIAL %0d PASS: x1=%0d y1=%0d -> x2=%0d y2=%0d", trials, x, y, ex2, ey2);
        end
    endtask

    // ------------------------------------------------------------------
    // Main
    // ------------------------------------------------------------------
    initial begin
        reset_n = 1'b0;
        ce      = 1'b1;
        sw8     = 1'b0;
        sw_data = 8'h00;

        $display("======================================================================");
        $display("picoMIPS optimized-core simulation (Q9.2, rounded + saturated)");
        $display("clk period 10 ns; ce=1 per clock; SW8/SW_DATA driven as conditioned inputs");
        $display("======================================================================");

        // Basic / exact cases
        run_trial(40, 40, 1'b0);
        run_trial(48, 48, 1'b0);
        run_trial(0, 0, 1'b0);
        // Fractional cases: old RTL was low by up to 1.25; new RTL rounds
        run_trial(41, 41, 1'b0);
        run_trial(1, 1, 1'b0);
        run_trial(10, 20, 1'b0);
        run_trial(20, 10, 1'b0);
        run_trial(3, 5, 1'b0);
        run_trial(7, 9, 1'b0);
        run_trial(-1, -1, 1'b0);
        // Saturation cases (old RTL wrapped to the opposite sign)
        run_trial(127, 127, 1'b0);
        run_trial(100, 100, 1'b0);
        run_trial(127, -128, 1'b0);
        run_trial(-128, 127, 1'b0);
        run_trial(-128, -128, 1'b0);
        run_trial(100, -100, 1'b0);
        run_trial(-100, 100, 1'b0);
        // Boundary cases that the old floor-truncating ALU flipped to +127
        run_trial(-127, -105, 1'b0);
        run_trial(-126, -107, 1'b0);
        // Near the positive limit where rounding/saturation matters
        run_trial(85, 85, 1'b0);
        run_trial(86, 86, 1'b0);

        // SW8 already high when reset is released
        run_trial(40, 40, 1'b1);
        run_trial(-128, 127, 1'b1);

        // ------------------------------------------------------------------
        // Reset in the middle of a multiply: state must clear and recover.
        // ------------------------------------------------------------------
        $display("----------------------------------------------------------------------");
        $display("MID-MULTIPLY RESET TEST");
        do_reset(1'b0, 8'h00);
        @(negedge clk); sw_data = 8'd60; sw8 = 1'b1;
        wait_pc(5'd2, 20, "mid-reset: x1 capture");
        @(negedge clk); sw8 = 1'b0;
        wait_pc(5'd3, 20, "mid-reset: PC3");
        @(negedge clk); sw_data = 8'd60; sw8 = 1'b1;
        wait_pc(5'd5, 20, "mid-reset: y1 capture");
        @(negedge clk); sw8 = 1'b0;
        wait_pc(5'd7, 120, "mid-reset: at PC7");
        @(posedge clk); #1; // launch the second multiply and let it run one iteration
        if (dut.PCout !== 5'd7 || dut.u_mul.busy !== 1'b1) begin
            $display("ERROR t=%0t expected multiplier busy at PC7", $time);
            errors = errors + 1;
        end
        // Assert reset while busy
        @(negedge clk);
        reset_n = 1'b0;
        repeat (2) @(posedge clk);
        #1;
        if (dut.PCout !== 5'd0 || LED !== 8'h00 || dut.u_mul.busy !== 1'b0) begin
            $display("ERROR t=%0t mid-multiply reset failed: PC=%b LED=%h busy=%b", $time, dut.PCout, LED, dut.u_mul.busy);
            errors = errors + 1;
        end
        expect_reg(0, 0, "mid-multiply reset");
        expect_reg(1, 0, "mid-multiply reset");
        expect_reg(2, 0, "mid-multiply reset");
        expect_reg(3, 0, "mid-multiply reset");
        @(negedge clk);
        reset_n = 1'b1;
        // Run a full trial afterwards to prove clean recovery (uses fresh reset).
        run_trial(41, 41, 1'b0);

        $display("======================================================================");
        if (errors == 0)
            $display("SIMULATION PASS: %0d trials, 0 errors (rounded+saturated Q9.2 model).", trials);
        else
            $display("SIMULATION FAIL: %0d error(s) over %0d trials.", errors, trials);
        $display("======================================================================");
        $finish;
    end

endmodule
