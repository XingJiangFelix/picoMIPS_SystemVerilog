//-----------------------------------------------------------------------------
// alu.sv -- saturating adder for the Q9.2 datapath
//
// ADD / ADDI are the only operations that use this unit. MULI is handled by
// the two-stage shift-add multiplier in picoMIPS5.sv (EX partial sums, MEM
// final add/round), so there is no combinational multiplier on this path.
//
// The sum is computed with one extra bit and clamped to the signed W-bit
// range instead of wrapping around (the old 8-bit ALU silently wrapped).
//-----------------------------------------------------------------------------
`include "opcodes.sv"

module alu #(
    parameter int unsigned W = `DATA_W
) (
    input  logic signed [W-1:0] a,
    input  logic signed [W-1:0] b,
    output logic signed [W-1:0] result
);

    localparam logic signed [W-1:0] MAX_V = {1'b0, {(W-1){1'b1}}}; // +1023
    localparam logic signed [W-1:0] MIN_V = {1'b1, {(W-1){1'b0}}}; // -1024
    localparam logic signed [W:0]   MAX_E = {1'b0, MAX_V};
    localparam logic signed [W:0]   MIN_E = {1'b1, MIN_V};

    logic signed [W:0] sum;

    always_comb begin
        sum = {a[W-1], a} + {b[W-1], b}; // W+1 bit exact sum
        if (sum > MAX_E)
            result = MAX_V;
        else if (sum < MIN_E)
            result = MIN_V;
        else
            result = sum[W-1:0];
    end

endmodule
