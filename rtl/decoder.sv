//-----------------------------------------------------------------------------
// decoder.sv -- combinational instruction decoder
//
// The decoder is intentionally free of latches: every output gets a default
// assignment before the case statement.
//-----------------------------------------------------------------------------
`include "opcodes.sv"

module decoder (
    input  logic [2:0] opcode,   // I[14:12]
    input  logic       sw8,      // debounced handshake switch SW[8]
    input  logic       hold_pol, // I[7]: HOLD polarity bit
    output logic       pc_inc,   // 1: PC+1 on commit, 0: PC <= branch target
    output logic       reg_we,   // register-file write enable
    output logic       op_b_imm, // 1: operand B = immediate, 0: operand B = Rd
    output logic       wr_sw,    // 1: writeback data = SW[7:0], 0: ALU result
    output logic       is_mul,   // MULI: use the sequential multiplier
    output logic       is_addi   // ADDI: commit the rounded result to LED
);

    always_comb begin
        // Defaults implement NOP for reserved opcodes.
        pc_inc   = 1'b1;
        reg_we   = 1'b0;
        op_b_imm = 1'b0;
        wr_sw    = 1'b0;
        is_mul   = 1'b0;
        is_addi  = 1'b0;

        case (opcode)
            `OP_INPUT: begin
                reg_we = 1'b1;
                wr_sw  = 1'b1;
            end

            `OP_ADD: begin
                reg_we = 1'b1;
            end

            `OP_ADDI: begin
                reg_we   = 1'b1;
                op_b_imm = 1'b1;
                is_addi  = 1'b1;
            end

            `OP_MULI: begin
                reg_we   = 1'b1;
                op_b_imm = 1'b1;
                is_mul   = 1'b1;
            end

            `OP_HOLD: begin
                // Verified handshake: the instruction at PC stays put while
                // hold_pol == sw8; when they differ PC simply increments.
                if (hold_pol == sw8)
                    pc_inc = 1'b0;
            end

            default: ; // 101/110/111: reserved, behave as NOP
        endcase
    end

endmodule
