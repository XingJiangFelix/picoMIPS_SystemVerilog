//-----------------------------------------------------------------------------
// tick_gen.sv -- single-clock-domain instruction tick generator
//
// Replaces the old counter.sv, whose divider was commented out and which was
// never instantiated. The core is now clocked by the 50 MHz board clock and
// advances only when ce is high; this module produces a one-cycle ce pulse
// every DIV clocks.  50 MHz / 5,000,000 = 10 Hz exactly.
//
// No derived/gated clock is created: everything stays in the fast clock
// domain, so a single SDC clock constraint covers the whole design.
//-----------------------------------------------------------------------------
module tick_gen #(
    parameter int unsigned DIV = 5_000_000 // 50 MHz / 10 Hz
) (
    input  logic clk,
    input  logic reset_n, // synchronous active-low reset
    output logic tick
);

    localparam int unsigned CW = (DIV <= 2) ? 1 : $clog2(DIV);
    localparam logic [CW-1:0] CNT_MAX = CW'(DIV - 1);

    logic [CW-1:0] cnt;

    always_ff @(posedge clk) begin
        if (!reset_n)
            cnt <= '0;
        else if (cnt == CNT_MAX)
            cnt <= '0;
        else
            cnt <= cnt + 1'b1;
    end

    assign tick = (cnt == CNT_MAX);

endmodule
