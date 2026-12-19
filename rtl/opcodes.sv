//-----------------------------------------------------------------------------
// opcodes.sv -- instruction encoding constants for picoMIPS
//
// Instruction word: 15 bits
//   [14:12] opcode
//   [11:10] Rd   (destination register, 0..3)
//   [ 9: 8] Rs   (source register, 0..3)
//   [ 7: 0] imm8 (Q0.7 coefficient for MULI, signed integer for ADDI/INPUT,
//                or {a, 2'b00, target[4:0]} for HOLD)
//
// Guarded include file: safe to `include from several modules.
// (Kept as macros rather than a SystemVerilog package so the design also
//  elaborates with Yosys 0.72, whose package/import support is incomplete.)
//-----------------------------------------------------------------------------
`ifndef PICOMIPS_OPCODES_SV
`define PICOMIPS_OPCODES_SV

// 3-bit opcodes
`define OP_INPUT 3'b000
`define OP_ADD   3'b001
`define OP_ADDI  3'b010
`define OP_MULI  3'b011
`define OP_HOLD  3'b100

// Datapath fixed-point format: signed 11-bit Q9.2 (two fractional bits).
// Every value reachable in the demo program is an exact multiple of 0.25,
// so Q9.2 carries it with no intermediate rounding; only the final LED
// conversion rounds (to nearest, ties away from zero via +half then >>>).
`define DATA_W   11
`define FRAC_B   2

`endif // PICOMIPS_OPCODES_SV
