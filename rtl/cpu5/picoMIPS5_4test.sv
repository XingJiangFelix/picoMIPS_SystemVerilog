//-----------------------------------------------------------------------------
// picoMIPS5_4test.sv -- DE0 top wrapper for the 5-stage pipelined picoMIPS CPU
//
// Same board interface and switch semantics as the scalar picoMIPS4test:
//   SW[9]   -> SW_RESET_N  : reset, active low, synchronized release
//   SW[8]   -> SW_HANDSHAKE: debounced handshake (HOLD polarity compare)
//   SW[7:0] -> SW_DATA     : synchronized signed data switches
//   LED[7:0]                : registered result (ADDI = OUT convention)
//
// The CPU executes the same 16-instruction program ROM (prog1.sv, generated
// from prog/affine.asm) at the full 50 MHz clock. HOLD is resolved in ID and
// self-polls every two clocks, so the human handshake behaves like the scalar
// demo while the compute section runs at one instruction per clock (pipelin-
// ed). Only the slow human interaction paces the demo, not the datapath.
//-----------------------------------------------------------------------------
module picoMIPS5_4test #(
    parameter int unsigned DEBOUNCE_LOG2 = 19 // ~10.5 ms at 50 MHz
) (
    input  logic       fastclk,
    input  logic [7:0] SW_DATA,
    input  logic       SW_HANDSHAKE,
    input  logic       SW_RESET_N,
    output logic [7:0] LED
);

    logic       rst_n;
    logic       sw8;
    logic [7:0] sw_data;
    logic [3:0] imem_addr;
    logic [14:0] imem_instr;

    reset_sync u_reset_sync (
        .clk    (fastclk),
        .arst_n (SW_RESET_N),
        .rst_n  (rst_n)
    );

    sync_inputs #(.DEBOUNCE_LOG2(DEBOUNCE_LOG2)) u_sync (
        .clk     (fastclk),
        .reset_n (rst_n),
        .sw_in   ({SW_HANDSHAKE, SW_DATA}),
        .sw_data (sw_data),
        .sw8     (sw8)
    );

    picoMIPS5 #(.Psize(4), .Isize(15)) u_cpu (
        .clk        (fastclk),
        .reset_n    (rst_n),
        .sw8        (sw8),
        .sw_data    (sw_data),
        .imem_addr  (imem_addr),
        .imem_instr (imem_instr),
        .LED        (LED)
    );

    prog1 #(.Psize(4), .Isize(15)) u_prog (
        .address (imem_addr),
        .I       (imem_instr)
    );

endmodule
