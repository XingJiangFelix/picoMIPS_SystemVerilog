//-----------------------------------------------------------------------------
// picoMIPS.sv -- optimized picoMIPS core
//
// Architecture (unchanged at ISA level):
//   PC -> prog1 ROM -> decoder -> register file (4 x W) -> ALU / mul_unit
//   -> writeback mux -> register file / LED
//
// Key changes vs. the original coursework RTL (see docs/REVIEW.md):
//   F1  LED is a real flip-flop with reset, updated only on an ADDI commit.
//       No inferred latch, no power-up X, no transparent-period glitches.
//       Output convention (ADDI = OUT): ADDI is the architectural output
//       instruction; its rounded/saturated result is what gets registered
//       onto LED (decoder's led_we strobe). The program deliberately ends
//       each output with ADDI. See README "Output convention".
//   F3  Datapath is signed Q9.2 (W=11, two fractional bits). All values in
//       the program are exact multiples of 0.25, so both products and both
//       sums are exact; only the final LED conversion rounds (half up) and
//       saturates to int8. No truncation bias, no 8-bit wrap-around.
//   F4  Register file and LED are reset; the redundant clear instruction and
//       the unreliable "MULI %0,%0,0 clears X" trick are gone.
//   F5  sw8 / sw_data / reset_n are conditioned inputs (see sync_inputs.sv
//       and reset_sync.sv in the top level); the core itself is purely
//       synchronous to clk.
//   F6  MULI runs on a sequential shift-add multiplier (8 fast-clock steps).
//       The single-cycle critical path is now just a saturating 11-bit add.
//   F8  Clean, fully assigned combinational blocks; real W/FRAC parameters.
//
// Clocking: the core runs on the free-running 50 MHz board clock and advances
// one instruction step on every cycle where ce=1 (the 10 Hz tick). During a
// multiply ce is ignored while busy; the core commits the result and advances
// the PC on the mul_done edge.
//-----------------------------------------------------------------------------
`include "opcodes.sv"

module picoMIPS #(
    parameter int unsigned W    = `DATA_W,
    parameter int unsigned FRAC = `FRAC_B
) (
    input  logic             clk,
    input  logic             reset_n, // synchronous active-low reset (synchronized)
    input  logic             ce,      // instruction tick (clock enable)
    input  logic             sw8,     // debounced handshake input
    input  logic [7:0]       sw_data, // synchronized SW[7:0]
    output logic [7:0]       LED      // registered, rounded, saturated output
);

    localparam int unsigned Psize = 4; // 16-instruction program: PC wraps 15 -> 0
    localparam int unsigned Isize = 15;

    // ------------------------------------------------------------------
    // Instruction fetch
    // ------------------------------------------------------------------
    logic [Psize-1:0] PCout;
    logic [Isize-1:0] I;

    prog1 #(.Psize(Psize), .Isize(Isize)) u_prog (
        .address (PCout),
        .I       (I)
    );

    logic [2:0]        opcode;
    logic [1:0]        rd_no, rs_no;
    logic [7:0]        imm8;
    logic signed [7:0] coeff;

    assign opcode = I[14:12];
    assign rd_no  = I[11:10];
    assign rs_no  = I[9:8];
    assign imm8   = I[7:0];
    assign coeff  = imm8; // Q0.7 coefficient / signed immediate bit pattern

    // ------------------------------------------------------------------
    // Decode
    // ------------------------------------------------------------------
    logic dec_pc_inc, dec_reg_we, dec_op_b_imm, dec_wr_sw, dec_is_mul, dec_led_we;

    decoder u_dec (
        .opcode    (opcode),
        .sw8       (sw8),
        .hold_pol  (I[7]),
        .pc_inc    (dec_pc_inc),
        .reg_we    (dec_reg_we),
        .op_b_imm  (dec_op_b_imm),
        .wr_sw     (dec_wr_sw),
        .is_mul    (dec_is_mul),
        .led_we    (dec_led_we)
    );

    // ------------------------------------------------------------------
    // Register file (two combinational read ports)
    // ------------------------------------------------------------------
    logic signed [W-1:0] Rd, Rs;
    logic [W-1:0] reg_wdata;
    logic         reg_we;

    regs #(.W(W)) u_regs (
        .clk     (clk),
        .reset_n (reset_n),
        .we      (reg_we),
        .wdata   (reg_wdata),
        .rd_no   (rd_no),
        .rs_no   (rs_no),
        .rd      (Rd),
        .rs      (Rs)
    );

    // ------------------------------------------------------------------
    // Operand formatting for the adder
    //   immediate fields are signed integers; convert them to Q format by
    //   sign-extending to W bits and shifting left by FRAC.
    // ------------------------------------------------------------------
    logic signed [W-1:0] imm_q;
    logic signed [W-1:0] sw_q;
    logic signed [W-1:0] operand_b;

    assign imm_q     = $signed({{(W-8){imm8[7]}}, imm8}) <<< FRAC;
    assign sw_q      = $signed({{(W-8){sw_data[7]}}, sw_data}) <<< FRAC;
    assign operand_b = dec_op_b_imm ? imm_q : Rd;

    // ------------------------------------------------------------------
    // Saturating adder (ADD / ADDI)
    // ------------------------------------------------------------------
    logic signed [W-1:0] alu_result;

    alu #(.W(W)) u_alu (
        .a      (Rs),
        .b      (operand_b),
        .result (alu_result)
    );

    // ------------------------------------------------------------------
    // Iterative shift-add multiplier (MULI)
    // ------------------------------------------------------------------
    logic                mul_start, mul_busy, mul_done;
    logic signed [W-1:0] mul_result;

    assign mul_start = ce && !mul_busy && dec_is_mul;

    mul_unit #(.W(W)) u_mul (
        .clk     (clk),
        .reset_n (reset_n),
        .start   (mul_start),
        .a       (Rs),
        .coeff   (coeff),
        .busy    (mul_busy),
        .done    (mul_done),
        .result  (mul_result)
    );

    // ------------------------------------------------------------------
    // Commit / writeback control
    //   normal_exec : a non-multiply instruction commits on this clock edge
    //   mul_done    : final multiply iteration commits its result
    //   mul launch / busy cycles : PC and GPRs hold their state
    // ------------------------------------------------------------------
    logic normal_exec;
    assign normal_exec = ce && !mul_busy;

    always_comb begin
        reg_we    = 1'b0;
        reg_wdata = '0; // keep the write bus quiet when no register is written
        if (mul_done) begin
            reg_we    = 1'b1;
            reg_wdata = mul_result;
        end else if (normal_exec && !dec_is_mul && dec_reg_we) begin
            reg_we    = 1'b1;
            reg_wdata = dec_wr_sw ? sw_q : alu_result;
        end
    end


    logic             pc_ce, pc_inc;
    logic [Psize-1:0] branch_addr;

    assign branch_addr = I[Psize-1:0];

    always_comb begin
        pc_ce  = 1'b0;
        pc_inc = 1'b1;
        if (mul_done) begin
            pc_ce  = 1'b1;
            pc_inc = 1'b1; // MULI always falls through to PC+1 when done
        end else if (normal_exec && !dec_is_mul) begin
            pc_ce  = 1'b1;
            pc_inc = dec_pc_inc;
        end
    end

    pc #(.Psize(Psize)) u_pc (
        .clk         (clk),
        .reset_n     (reset_n),
        .ce          (pc_ce),
        .pc_inc      (pc_inc),
        .branch_addr (branch_addr),
        .pc_out      (PCout)
    );

    // ------------------------------------------------------------------
    // LED output register
    //   * updated only when an ADDI commits (normal_exec && dec_led_we)
    //   * Q9.2 -> rounded integer (half up): (q + 2^(FRAC-1)) >>> FRAC
    //   * saturated to signed 8-bit [-128, 127]
    // ------------------------------------------------------------------
    function automatic logic [7:0] q_to_led(input logic signed [W-1:0] q);
        logic signed [15:0] t;
        begin
            t = {{(16-W){q[W-1]}}, q};
            t = (t + (16'sd1 <<< (FRAC-1))) >>> FRAC;
            if (t > 16'sd127)
                q_to_led = 8'h7F; // +127
            else if (t < -16'sd128)
                q_to_led = 8'h80; // -128
            else
                q_to_led = t[7:0];
        end
    endfunction

    // ADDI = OUT convention: the LED write strobe is the decoder's led_we
    // (asserted only for ADDI), qualified by an actual non-multiply commit.
    logic led_update;
    assign led_update = normal_exec && !dec_is_mul && dec_led_we;

    always_ff @(posedge clk) begin
        if (!reset_n)
            LED <= 8'h00;
        else if (led_update)
            LED <= q_to_led(alu_result);
    end

endmodule
