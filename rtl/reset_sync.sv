//-----------------------------------------------------------------------------
// reset_sync.sv -- reset synchronizer: asynchronous assertion, synchronous
// deassertion. SW[9] is a mechanical switch; releasing it near a clock edge
// could otherwise violate recovery/removal timing. Two flops guarantee that
// rst_n only rises cleanly on a fast-clock edge, and stay low for at least
// two clock edges after SW[9] is released.
//-----------------------------------------------------------------------------
module reset_sync (
    input  logic clk,
    input  logic arst_n, // raw active-low reset (SW[9])
    output logic rst_n   // synchronized active-low reset for the core
);

    (* ASYNC_REG = "TRUE" *) logic [1:0] sync_ff;

    always_ff @(posedge clk or negedge arst_n) begin
        if (!arst_n)
            sync_ff <= 2'b00;
        else
            sync_ff <= {sync_ff[0], 1'b1};
    end

    assign rst_n = sync_ff[1];

endmodule
