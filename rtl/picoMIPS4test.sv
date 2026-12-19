//-----------------------------------------------------------------------------
// picoMIPS4test.sv -- top level for the Altera DE0 FPGA
//
// Restores the board wrapper that was missing from the main branch (the old
// master branch had a picoMIPS4test that instantiated counter + picoMIPS).
// Everything now lives in one clock domain (fastclk = 50 MHz):
//
//   SW[9]  -> reset_sync    -> rst_n (async assert, sync deassert)
//   SW[8]  -> sync_inputs   -> sw8   (2-FF sync + ~10 ms debounce)
//   SW[7:0]-> sync_inputs   -> sw_data[7:0] (2-FF sync)
//   tick_gen (DIV=5,000,000)-> tick  (10 Hz clock enable for the core)
//   picoMIPS core           -> LED[7:0]
//
// Board usage:
//   1. SW[9] up (1) to release reset; LEDs read 00 until the first result.
//   2. Set SW[7:0] = x1, toggle SW[8] up.  (x1 captured on the rising level)
//   3. Toggle SW[8] down.
//   4. Set SW[7:0] = y1, toggle SW[8] up; then toggle SW[8] down.
//      x2 appears on LED[7:0] and is held.
//   5. Toggle SW[8] up: y2 is computed and held on LED[7:0].
//   6. Toggle SW[8] down: returns to PC0, ready for the next pair.
//
// For simulation the parameters can be reduced (e.g. TICK_DIV=8,
// DEBOUNCE_LOG2=3) to keep run times short; synthesis uses the defaults.
//-----------------------------------------------------------------------------
module picoMIPS4test #(
    parameter int unsigned TICK_DIV      = 5_000_000, // 50 MHz -> 10 Hz
    parameter int unsigned DEBOUNCE_LOG2 = 19         // ~10.5 ms at 50 MHz
) (
    input  logic       fastclk,     // 50 MHz DE0 clock
    input  logic [7:0] SW_DATA,     // DE0 SW[7:0]: data switches
    input  logic       SW_HANDSHAKE,// DE0 SW[8]:   handshake switch
    input  logic       SW_RESET_N,  // DE0 SW[9]:   reset, active low
    output logic [7:0] LED
);

    logic       rst_n;
    logic       tick;
    logic       sw8;
    logic [7:0] sw_data;

    reset_sync u_reset_sync (
        .clk    (fastclk),
        .arst_n (SW_RESET_N),
        .rst_n  (rst_n)
    );

    tick_gen #(.DIV(TICK_DIV)) u_tick (
        .clk     (fastclk),
        .reset_n (rst_n),
        .tick    (tick)
    );

    sync_inputs #(.DEBOUNCE_LOG2(DEBOUNCE_LOG2)) u_sync (
        .clk     (fastclk),
        .reset_n (rst_n),
        .sw_in   ({SW_HANDSHAKE, SW_DATA}),
        .sw_data (sw_data),
        .sw8     (sw8)
    );

    picoMIPS u_core (
        .clk     (fastclk),
        .reset_n (rst_n),
        .ce      (tick),
        .sw8     (sw8),
        .sw_data (sw_data),
        .LED     (LED)
    );

endmodule
