//-----------------------------------------------------------------------------
// prog1.sv -- program ROM for the affine-transform demo
//
// 17 instructions (was 18). The old PC=0 "MULI %0,%0,0" clear instruction was
// removed: X*0 is still X in 4-state simulation and the register file is now
// reset properly, so the instruction was dead weight. HOLD targets were
// re-indexed accordingly.
//
// Program:  x2 =  0.75*x1 + 0.5*y1 + 20
//           y2 = -0.5*x1  + 0.75*y1 - 20
//
// Instruction fields: {opcode[2:0], Rd[1:0], Rs[1:0], imm8[7:0]}
// HOLD imm8          : {a, 2'b00, target[4:0]}; holds while a == sw8, else PC+1.
//
// Handshake (SW8 = debounced SW[8], SW[7:0] = data):
//   PC0  HOLD a=0 ->0   wait for SW8=1, then PC1
//   PC1  INPUT %0       capture x1 = SW[7:0]
//   PC2  HOLD a=1 ->2   wait for SW8=0
//   PC3  HOLD a=0 ->3   wait for SW8=1, then PC4
//   PC4  INPUT %1       capture y1 = SW[7:0]
//   PC5  HOLD a=1 ->5   wait for SW8=0
//   PC6..9              compute x2, LED <= x2 on PC9 (ADDI)
//   PC10 HOLD a=0 ->10  hold x2 on LED, wait for SW8=1 to continue
//   PC11..14            compute y2, LED <= y2 on PC14 (ADDI)
//   PC15 HOLD a=1 ->15  hold y2 on LED, wait for SW8=0
//   PC16 HOLD a=0 ->0   SW8=0 -> restart at PC0
//-----------------------------------------------------------------------------
`include "opcodes.sv"

module prog1 #(
    parameter int unsigned Psize = 5,
    parameter int unsigned Isize = 15
) (
    input  logic [Psize-1:0] address,
    output logic [Isize-1:0] I
);

    // HOLD helper: a = polarity bit, target = 5-bit branch address
    // {opcode, 2'b00, 2'b00, a, 2'b00, target}
    localparam logic [14:0] HOLD0_0  = {`OP_HOLD, 2'd0, 2'd0, 1'b0, 2'b00, 5'd0};
    localparam logic [14:0] HOLD1_2  = {`OP_HOLD, 2'd0, 2'd0, 1'b1, 2'b00, 5'd2};
    localparam logic [14:0] HOLD0_3  = {`OP_HOLD, 2'd0, 2'd0, 1'b0, 2'b00, 5'd3};
    localparam logic [14:0] HOLD1_5  = {`OP_HOLD, 2'd0, 2'd0, 1'b1, 2'b00, 5'd5};
    localparam logic [14:0] HOLD0_10 = {`OP_HOLD, 2'd0, 2'd0, 1'b0, 2'b00, 5'd10};
    localparam logic [14:0] HOLD1_15 = {`OP_HOLD, 2'd0, 2'd0, 1'b1, 2'b00, 5'd15};

    // Data-processing instructions: {opcode, Rd, Rs, imm8}
    localparam logic [14:0] INPUT_0  = {`OP_INPUT, 2'd0, 2'd0, 8'h00}; // %0 <- SW[7:0]
    localparam logic [14:0] INPUT_1  = {`OP_INPUT, 2'd1, 2'd0, 8'h00}; // %1 <- SW[7:0]
    localparam logic [14:0] MUL_75   = {`OP_MULI,  2'd2, 2'd0, 8'h60}; // %2 = %0 * 0.75
    localparam logic [14:0] MUL_50   = {`OP_MULI,  2'd3, 2'd1, 8'h40}; // %3 = %1 * 0.50
    localparam logic [14:0] ADD_23   = {`OP_ADD,   2'd2, 2'd3, 8'h00}; // %2 = %2 + %3
    localparam logic [14:0] ADDI_20  = {`OP_ADDI,  2'd2, 2'd2, 8'h14}; // %2 = %2 + 20
    localparam logic [14:0] MUL_M50  = {`OP_MULI,  2'd2, 2'd0, 8'hC0}; // %2 = %0 * -0.5
    localparam logic [14:0] MUL_75B  = {`OP_MULI,  2'd3, 2'd1, 8'h60}; // %3 = %1 * 0.75
    localparam logic [14:0] ADD_23B  = {`OP_ADD,   2'd2, 2'd3, 8'h00}; // %2 = %2 + %3
    localparam logic [14:0] ADDI_M20 = {`OP_ADDI,  2'd2, 2'd2, 8'hEC}; // %2 = %2 - 20

    always_comb begin
        case (address)
            5'd0:    I = HOLD0_0;
            5'd1:    I = INPUT_0;
            5'd2:    I = HOLD1_2;
            5'd3:    I = HOLD0_3;
            5'd4:    I = INPUT_1;
            5'd5:    I = HOLD1_5;
            5'd6:    I = MUL_75;
            5'd7:    I = MUL_50;
            5'd8:    I = ADD_23;
            5'd9:    I = ADDI_20;
            5'd10:   I = HOLD0_10;
            5'd11:   I = MUL_M50;
            5'd12:   I = MUL_75B;
            5'd13:   I = ADD_23B;
            5'd14:   I = ADDI_M20;
            5'd15:   I = HOLD1_15;
            5'd16:   I = HOLD0_0;
            default: I = HOLD0_0; // unused addresses: safe HOLD-0 at PC0
        endcase
    end

endmodule
