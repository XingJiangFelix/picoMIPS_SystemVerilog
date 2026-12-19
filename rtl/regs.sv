//-----------------------------------------------------------------------------
// regs.sv -- 4 x W-bit general-purpose register file
//
// * Two combinational read ports (Rd, Rs) and one synchronous write port.
// * Synchronous active-low reset clears every register, so simulation starts
//   from a known state and the "clear %0" instruction is no longer needed.
// * W defaults to 11 (signed Q9.2); see opcodes.sv.
//-----------------------------------------------------------------------------
`include "opcodes.sv"

module regs #(
    parameter int unsigned W = `DATA_W
) (
    input  logic             clk,
    input  logic             reset_n,
    input  logic             we,
    input  logic [W-1:0]     wdata,
    input  logic [1:0]       rd_no,
    input  logic [1:0]       rs_no,
    output logic signed [W-1:0] rd,
    output logic signed [W-1:0] rs
);

    logic [W-1:0] regfile [0:3];

    always_ff @(posedge clk) begin
        if (!reset_n) begin
            for (int i = 0; i < 4; i++)
                regfile[i] <= '0;
        end else if (we) begin
            regfile[rd_no] <= wdata;
        end
    end

    assign rd = regfile[rd_no];
    assign rs = regfile[rs_no];

endmodule
