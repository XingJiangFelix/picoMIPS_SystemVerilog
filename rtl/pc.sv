//-----------------------------------------------------------------------------
// pc.sv -- program counter with synchronous reset and clock enable
//
// * reset_n is a synchronous active-low reset; it is deasserted synchronously
//   by reset_sync in the top level.
// * The whole register only updates when ce is high. In the DE0 top level
//   ce is the 10 Hz tick; during an iterative multiply the core holds ce low.
// * pc_inc = 1 : sequential PC+1
//   pc_inc = 0 : absolute branch / hold, PC <= branch_addr
//-----------------------------------------------------------------------------
module pc #(
    parameter int unsigned Psize = 4
) (
    input  logic             clk,
    input  logic             reset_n,
    input  logic             ce,
    input  logic             pc_inc,
    input  logic [Psize-1:0] branch_addr,
    output logic [Psize-1:0] pc_out
);

    always_ff @(posedge clk) begin
        if (!reset_n)
            pc_out <= '0;
        else if (ce)
            pc_out <= pc_inc ? (pc_out + 1'b1) : branch_addr;
    end

endmodule
