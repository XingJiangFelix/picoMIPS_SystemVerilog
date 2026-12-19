//-----------------------------------------------------------------------------
// tb_picoMIPS_pipe.sv -- exhaustive self-checking testbench for the pipelined
// streaming affine engine (picoMIPS_pipe)
//
// Drives the complete signed 8-bit input space as one continuous stream:
//   x0,y0,x1,y1,... for all 65,536 (x,y) pairs  (131,072 input clocks)
// and checks every output beat:
//   x2_0,y2_0,x2_1,y2_1,...  (131,072 results)
//
// Checks:
//   * every out_valid beat carries the correctly rounded + saturated result
//     (golden integer model below, identical to the scalar core's behavior);
//   * out_sel alternates 0 (x2) / 1 (y2);
//   * after the first valid output, out_valid is high on EVERY clock and the
//     131,072 results are contiguous (no bubbles) -> one result per clock;
//   * no extra outputs after the stream is drained.
//
// This single continuous run also acts as a throughput proof: out_valid span
// equals the number of results (131,072 clocks for 131,072 results).
//-----------------------------------------------------------------------------
`timescale 1ns/1ps

module tb_picoMIPS_pipe;

    logic              clk;
    logic              reset_n;
    logic              in_valid;
    logic signed [7:0] in_data;
    wire               out_valid;
    wire  signed [7:0] out_data;
    wire               out_sel;

    picoMIPS_pipe dut (
        .clk       (clk),
        .reset_n   (reset_n),
        .in_valid  (in_valid),
        .in_data   (in_data),
        .out_valid (out_valid),
        .out_data  (out_data),
        .out_sel   (out_sel)
    );

    initial clk = 1'b0;
    always #5 clk = ~clk; // 10 ns period

    localparam integer NP    = 65536; // signed 8-bit x,y pairs
    localparam integer NIN   = 2 * NP; // x,y alternating input beats
    localparam integer TOTAL = 2 * NP; // x2,y2 alternating output beats

    integer errors = 0;
    integer out_count = 0;
    integer cycle = 0;
    integer first_out_cycle = -1;
    integer last_out_cycle  = -1;
    integer i, pin, xin, yin, pair_out, exp_val;

    // Golden integer model: Q2 raw sums, round half-up (ties toward +inf),
    // saturate to signed 8-bit (exactly the scalar core's output rounding).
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

    // Sample one clock after the rising edge (outputs settled).
    task automatic sample_output;
        begin
            if (out_valid === 1'b1) begin
                if (out_count >= TOTAL) begin
                    $display("ERROR cycle %0d: unexpected extra output %0d (out_sel=%b)", cycle, $signed(out_data), out_sel);
                    errors = errors + 1;
                end else begin
                    pair_out = out_count >> 1;
                    xin = pair_out / 256 - 128;
                    yin = pair_out % 256 - 128;
                    exp_val = (out_count & 1) ? exp_y2(xin, yin) : exp_x2(xin, yin);

                    if ($signed(out_data) != exp_val) begin
                        if (errors < 20)
                            $display("ERROR cycle %0d result #%0d (pair %0d x=%0d y=%0d, %s): out_data=%0d expected %0d",
                                     cycle, out_count, pair_out, xin, yin,
                                     (out_count & 1) ? "y2" : "x2", $signed(out_data), exp_val);
                        errors = errors + 1;
                    end
                    if (out_sel !== (out_count & 1)) begin
                        if (errors < 20)
                            $display("ERROR cycle %0d result #%0d: out_sel=%b expected %0d", cycle, out_count, out_sel, out_count & 1);
                        errors = errors + 1;
                    end

                    if (first_out_cycle < 0)
                        first_out_cycle = cycle;
                    else if (cycle != last_out_cycle + 1) begin
                        $display("ERROR cycle %0d: bubble in output stream (previous output at cycle %0d)", cycle, last_out_cycle);
                        errors = errors + 1;
                    end
                    last_out_cycle = cycle;
                    out_count = out_count + 1;
                end
            end else if (out_valid !== 1'b0) begin
                $display("ERROR cycle %0d: out_valid is X/Z", cycle);
                errors = errors + 1;
            end else if (first_out_cycle >= 0 && out_count < TOTAL) begin
                $display("ERROR cycle %0d: out_valid dropped early at result #%0d", cycle, out_count);
                errors = errors + 1;
            end
        end
    endtask

    initial begin
        reset_n  = 1'b0;
        in_valid = 1'b0;
        in_data  = 8'h00;

        $display("======================================================================");
        $display("picoMIPS_pipe exhaustive streaming simulation");
        $display("  input : x0,y0,x1,y1,... all 65,536 signed 8-bit pairs (%0d beats)", NIN);
        $display("  output: x2_0,y2_0,x2_1,y2_1,... (%0d results), expect 1 result/clock", TOTAL);
        $display("======================================================================");

        repeat (4) @(posedge clk);
        @(negedge clk);
        reset_n = 1'b1;

        cycle = 0;
        // Present one input beat per clock. The extra 24 cycles after the last
        // input drain the pipeline and check that no extra outputs appear.
        for (i = 0; i < NIN + 24; i = i + 1) begin
            @(negedge clk);
            if (i < NIN) begin
                pin = i >> 1;
                xin = pin / 256 - 128;
                yin = pin % 256 - 128;
                in_valid = 1'b1;
                in_data  = (i & 1) ? yin[7:0] : xin[7:0];
            end else begin
                in_valid = 1'b0;
                in_data  = 8'h00;
            end
            @(posedge clk);
            #1;
            cycle = cycle + 1;
            sample_output();
        end

        $display("----------------------------------------------------------------------");
        if (out_count != TOTAL) begin
            $display("ERROR: received %0d results, expected %0d", out_count, TOTAL);
            errors = errors + 1;
        end
        if (first_out_cycle < 0) begin
            $display("ERROR: no outputs observed");
            errors = errors + 1;
        end else begin
            $display("First result (x2_0) at sampled cycle %0d; last result at cycle %0d", first_out_cycle, last_out_cycle);
            $display("Output span = %0d clocks for %0d results (latency from x0 capture = %0d clocks)",
                     last_out_cycle - first_out_cycle + 1, out_count, first_out_cycle - 1);
        end
        $display("======================================================================");
        if (errors == 0)
            $display("PIPE SIMULATION PASS: %0d pairs -> %0d results, 1 result/clock, 0 errors.", NP, out_count);
        else
            $display("PIPE SIMULATION FAIL: %0d error(s), %0d/%0d results.", errors, out_count, TOTAL);
        $display("======================================================================");
        $finish;
    end

endmodule
