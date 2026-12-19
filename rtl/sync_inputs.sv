//-----------------------------------------------------------------------------
// sync_inputs.sv -- input conditioning for the DE0 slide switches
//
// SW[7:0] (data)  : two-flop synchronizer per bit, sampled only after the
//                   handshake switch has been stable (see below).
// SW[8]   (hold)  : two-flop synchronizer followed by a debounce counter.
//                   The debounced level only changes after sync_ff2[8] has
//                   differed from the current state for 2^DEBOUNCE_LOG2
//                   clocks (19 -> 524,288 clocks = ~10.5 ms at 50 MHz).
//
// The handshake is level based, so a clean debounced level is enough; the
// bounce and metastability that could previously skip a HOLD state are gone.
//-----------------------------------------------------------------------------
module sync_inputs #(
    parameter int unsigned DEBOUNCE_LOG2 = 19 // ~10.5 ms at 50 MHz
) (
    input  logic       clk,
    input  logic       reset_n, // synchronous active-low reset (synchronized)
    input  logic [8:0] sw_in,   // raw SW[8:0]
    output logic [7:0] sw_data, // synchronized SW[7:0]
    output logic       sw8      // debounced SW[8]
);

    (* ASYNC_REG = "TRUE" *) logic [8:0] sync_ff1, sync_ff2;

    always_ff @(posedge clk) begin
        if (!reset_n) begin
            sync_ff1 <= '0;
            sync_ff2 <= '0;
        end else begin
            sync_ff1 <= sw_in;
            sync_ff2 <= sync_ff1;
        end
    end

    assign sw_data = sync_ff2[7:0];

    localparam int unsigned CW = (DEBOUNCE_LOG2 < 1) ? 1 : DEBOUNCE_LOG2;
    localparam logic [CW-1:0] DB_MAX = (1 << DEBOUNCE_LOG2) - 1;

    logic [CW-1:0] db_cnt;
    logic          sw8_state;

    always_ff @(posedge clk) begin
        if (!reset_n) begin
            db_cnt    <= '0;
            sw8_state <= 1'b0;
        end else if (sync_ff2[8] == sw8_state) begin
            db_cnt <= '0;
        end else if (db_cnt == DB_MAX) begin
            db_cnt    <= '0;
            sw8_state <= sync_ff2[8];
        end else begin
            db_cnt <= db_cnt + 1'b1;
        end
    end

    assign sw8 = sw8_state;

endmodule
