//-----------------------------------------------------------------------------
// picoMIPS5.sv -- general-purpose picoMIPS CPU with a classic 5-stage pipeline
//                 IF -> ID -> EX -> MEM -> WB
//
// * Same ISA, instruction encoding, rounded/saturated Q9.2 datapath and
//   LED/ADDI=OUT convention as the earlier picoMIPS designs.
//   All five opcodes INPUT/ADD/ADDI/MULI/HOLD are supported:
//     - HOLD is resolved in ID as a conditional branch: while a==sw8 it
//       redirects PC to target (self-target = hold, polling every 2 clocks);
//       when a!=sw8 it falls through as a no-op.
// * Full forwarding: EX/MEM -> EX, MEM/WB -> EX, and MEM/WB -> ID (write-back
//   bypass for the register read in the same cycle as WB).
// * Hazard detection/stall: a consumer immediately after MULI waits one cycle
//   because the multiplier result is only final at the end of MEM. All other
//   dependencies are covered by forwarding without stalling.
// * Pipelined multiplier, initiation interval = 1: a new MULI can enter EX on
//   every clock. EX computes two partial sums (low nibble / high nibble of
//   the signed Q0.7 coefficient, shift-add only, no `*`); MEM adds them and
//   rounds/saturates. Back-to-back independent MULIs therefore stream at one
//   multiply per clock; MULI -> dependent consumer costs exactly one bubble.
// * Instruction memory is external (imem_addr / imem_instr), so the same core
//   runs the existing 16-instruction human demo ROM (prog1.sv) or any test
//   program supplied by a testbench / benchmark ROM.
//
// Latency (no stalls): IF->WB = 5 clocks; branch/HOLD is resolved in ID.
// Throughput: 1 instruction/clock when there are no MULI-use hazards or
// taken HOLD redirects. MULI issue rate: 1/clock (II=1).
//-----------------------------------------------------------------------------
`include "opcodes.sv"

module picoMIPS5 #(
    parameter int unsigned Psize = 4,              // 16-entry instruction address (existing demo)
    parameter int unsigned Isize = 15,
    parameter int unsigned W     = `DATA_W,        // 11-bit signed Q9.2
    parameter int unsigned FRAC  = `FRAC_B
) (
    input  logic                 clk,
    input  logic                 reset_n,     // synchronous active-low reset
    // --- conditioned external inputs (synchronized / debounced by the top) ---
    input  logic                 sw8,         // debounced handshake SW[8]
    input  logic [7:0]           sw_data,     // synchronized SW[7:0]
    // --- instruction fetch interface ---
    output logic [Psize-1:0]     imem_addr,
    input  logic [Isize-1:0]     imem_instr,
    // --- result display (ADDI = OUT convention) ---
    output logic [7:0]           LED
);

    localparam int unsigned MW = 19; // signed product width: 11-bit a * 8-bit coeff

    // ======================================================================
    // Pipeline registers
    // ======================================================================
    // IF
    logic [Psize-1:0] pc;

    // IF/ID
    logic                 if_id_valid;
    logic [Isize-1:0]     if_id_instr;

    // ID/EX
    logic                 id_ex_valid;
    logic                 id_ex_is_mul, id_ex_reg_we, id_ex_led_we;
    logic                 id_ex_op_b_imm, id_ex_wr_sw;
    logic [1:0]           id_ex_rs_no, id_ex_rd_no;
    logic signed [W-1:0]  id_ex_rs_val, id_ex_rd_val;
    logic signed [W-1:0]  id_ex_sw_q;
    logic [7:0]           id_ex_imm8;

    // EX/MEM
    logic                 ex_mem_valid;
    logic                 ex_mem_is_mul, ex_mem_reg_we, ex_mem_led_we;
    logic [1:0]           ex_mem_rd;
    logic signed [W-1:0]  ex_mem_result;      // ALU / INPUT result for non-MULI
    logic signed [MW-1:0] ex_mem_mul_lo;      // MULI partial sums from EX
    logic signed [MW-1:0] ex_mem_mul_hi;

    // MEM/WB
    logic                 mem_wb_valid;
    logic                 mem_wb_reg_we, mem_wb_led_we;
    logic [1:0]           mem_wb_rd;
    logic signed [W-1:0]  mem_wb_result;

    // ======================================================================
    // IF: instruction fetch
    // ======================================================================
    assign imem_addr = pc;

    // ======================================================================
    // ID: decode, register read with WB->ID bypass, HOLD resolution,
    //     hazard detection
    // ======================================================================
    logic [2:0] id_opcode;
    logic [1:0] id_rd_no, id_rs_no;
    logic [7:0] id_imm8;
    assign id_opcode = if_id_instr[14:12];
    assign id_rd_no  = if_id_instr[11:10];
    assign id_rs_no  = if_id_instr[9:8];
    assign id_imm8   = if_id_instr[7:0];

    logic dec_pc_inc, dec_reg_we, dec_op_b_imm, dec_wr_sw, dec_is_mul, dec_led_we;

    decoder u_dec (
        .opcode   (id_opcode),
        .sw8      (sw8),
        .hold_pol (if_id_instr[7]),
        .pc_inc   (dec_pc_inc),
        .reg_we   (dec_reg_we),
        .op_b_imm (dec_op_b_imm),
        .wr_sw    (dec_wr_sw),
        .is_mul   (dec_is_mul),
        .led_we   (dec_led_we)
    );

    logic id_is_hold, id_hold_taken;
    assign id_is_hold    = (id_opcode == `OP_HOLD);
    // decoder's pc_inc is 0 only when HOLD is taken (hold_pol == sw8)
    assign id_hold_taken = if_id_valid && id_is_hold && !dec_pc_inc;

    logic id_uses_rs, id_uses_rd;
    assign id_uses_rs = (id_opcode == `OP_ADD) || (id_opcode == `OP_ADDI) || (id_opcode == `OP_MULI);
    assign id_uses_rd = (id_opcode == `OP_ADD);

    // MULI in EX: result is not ready for the next instruction's EX stage.
    // Detect the one-instruction RAW distance and stall the consumer in ID.
    logic mul_use_hazard, stall;
    assign mul_use_hazard = if_id_valid && id_ex_valid && id_ex_is_mul &&
                            ((id_uses_rs && (id_rs_no == id_ex_rd_no)) ||
                             (id_uses_rd && (id_rd_no == id_ex_rd_no)));
    assign stall = mul_use_hazard;

    // Register file: 2 combinational read ports (ID) + 1 write port (WB).
    // Read addresses come from ID; the write address comes from WB, so the
    // write port uses its own address (the scalar `regs` module shares one
    // address port and is therefore not reused here).
    logic signed [W-1:0] regfile [0:3];
    logic signed [W-1:0] rf_rd, rf_rs;
    logic                wb_we;
    logic [1:0]          wb_rd;
    logic signed [W-1:0] wb_wdata;

    assign wb_we    = mem_wb_valid && mem_wb_reg_we;
    assign wb_wdata = mem_wb_result;
    assign wb_rd    = mem_wb_rd;

    always_ff @(posedge clk) begin
        if (!reset_n) begin
            for (int i = 0; i < 4; i++)
                regfile[i] <= '0;
        end else if (wb_we) begin
            regfile[wb_rd] <= wb_wdata;
        end
    end

    assign rf_rd = regfile[id_rd_no];
    assign rf_rs = regfile[id_rs_no];

    // WB->ID bypass: if the instruction now in WB writes a register that ID
    // reads, forward the WB result instead of the not-yet-updated regfile.
    logic wb_fwd_rs, wb_fwd_rd;
    logic signed [W-1:0] id_rs_val, id_rd_val;
    assign wb_fwd_rs = mem_wb_valid && mem_wb_reg_we && (mem_wb_rd == id_rs_no);
    assign wb_fwd_rd = mem_wb_valid && mem_wb_reg_we && (mem_wb_rd == id_rd_no);
    assign id_rs_val = wb_fwd_rs ? mem_wb_result : rf_rs;
    assign id_rd_val = wb_fwd_rd ? mem_wb_result : rf_rd;

    // INPUT data converted to Q9.2 at ID (sampled when INPUT is in ID)
    logic signed [W-1:0] id_sw_q;
    assign id_sw_q = $signed({{(W-8){sw_data[7]}}, sw_data}) <<< FRAC;

    // ======================================================================
    // EX: operand forwarding, ALU, multiplier stage 1 (partial sums)
    // ======================================================================
    logic signed [W-1:0] fwd_rs, fwd_rd;
    always_comb begin
        fwd_rs = id_ex_rs_val;
        if (ex_mem_valid && ex_mem_reg_we && !ex_mem_is_mul && (ex_mem_rd == id_ex_rs_no))
            fwd_rs = ex_mem_result;
        else if (mem_wb_valid && mem_wb_reg_we && (mem_wb_rd == id_ex_rs_no))
            fwd_rs = mem_wb_result;

        fwd_rd = id_ex_rd_val;
        if (ex_mem_valid && ex_mem_reg_we && !ex_mem_is_mul && (ex_mem_rd == id_ex_rd_no))
            fwd_rd = ex_mem_result;
        else if (mem_wb_valid && mem_wb_reg_we && (mem_wb_rd == id_ex_rd_no))
            fwd_rd = mem_wb_result;
    end

    // Immediate integer -> Q9.2, and ALU saturating add for ADD/ADDI
    logic signed [W-1:0] imm_q, op_b, alu_result;
    assign imm_q = $signed({{(W-8){id_ex_imm8[7]}}, id_ex_imm8}) <<< FRAC;
    assign op_b  = id_ex_op_b_imm ? imm_q : fwd_rd;

    alu #(.W(W)) u_alu (
        .a      (fwd_rs),
        .b      (op_b),
        .result (alu_result)
    );

    // Non-multiply EX result: INPUT uses sampled switch data; ADD/ADDI use ALU.
    logic signed [W-1:0] ex_result;
    always_comb begin
        if (id_ex_wr_sw)
            ex_result = id_ex_sw_q;
        else
            ex_result = alu_result;
    end

    // ---- Pipelined multiplier stage 1 (EX): two partial sums -------------
    //   a is signed Q9.2 raw (11-bit); coeff is signed Q0.7 (8-bit).
    //   product = a*coeff = sum_{i=0..6} b_i*(a<<i) - b_7*(a<<7)
    //   Split into low nibble (bits 0..3) and high nibble (bits 4..7).
    //   No `*` operator: only masked shifts and additions, so synthesis
    //   infers adders rather than a hard multiplier.
    // -----------------------------------------------------------------------
    logic signed [MW-1:0] a_ext;
    logic signed [MW-1:0] t0, t1, t2, t3, t4, t5, t6, t7;
    logic signed [MW-1:0] mul_p_lo, mul_p_hi;

    assign a_ext = {{(MW-W){fwd_rs[W-1]}}, fwd_rs};

    always_comb begin
        t0 = id_ex_imm8[0] ?  a_ext         : '0;
        t1 = id_ex_imm8[1] ? (a_ext <<< 1)  : '0;
        t2 = id_ex_imm8[2] ? (a_ext <<< 2)  : '0;
        t3 = id_ex_imm8[3] ? (a_ext <<< 3)  : '0;
        t4 = id_ex_imm8[4] ? (a_ext <<< 4)  : '0;
        t5 = id_ex_imm8[5] ? (a_ext <<< 5)  : '0;
        t6 = id_ex_imm8[6] ? (a_ext <<< 6)  : '0;
        t7 = id_ex_imm8[7] ? -(a_ext <<< 7) : '0; // two's-complement sign bit weight -128
        mul_p_lo = t0 + t1 + t2 + t3;
        mul_p_hi = t4 + t5 + t6 + t7;
    end

    // ======================================================================
    // MEM: multiplier stage 2 (add partial sums, round half-up, saturate)
    // ======================================================================
    function automatic logic signed [W-1:0] mul_round_sat(input logic signed [MW-1:0] prod);
        localparam logic signed [MW-1:0] RND = 64;
        localparam logic signed [W-1:0]  MAXV = {1'b0, {(W-1){1'b1}}};
        localparam logic signed [W-1:0]  MINV = {1'b1, {(W-1){1'b0}}};
        localparam logic signed [MW-1:0] MAXE = {{(MW-W){MAXV[W-1]}}, MAXV};
        localparam logic signed [MW-1:0] MINE = {{(MW-W){MINV[W-1]}}, MINV};
        logic signed [MW-1:0] r;
        begin
            r = (prod + RND) >>> 7;
            if (r > MAXE)
                mul_round_sat = MAXV;
            else if (r < MINE)
                mul_round_sat = MINV;
            else
                mul_round_sat = r[W-1:0];
        end
    endfunction

    logic signed [MW-1:0] mul_prod;
    logic signed [W-1:0]  mul_value, mem_result;
    assign mul_prod  = ex_mem_mul_lo + ex_mem_mul_hi;
    assign mul_value = mul_round_sat(mul_prod);
    assign mem_result = ex_mem_is_mul ? mul_value : ex_mem_result;

    // ======================================================================
    // WB: output conversion (ADDI = OUT), LED register, register write
    // ======================================================================
    function automatic logic [7:0] q_to_led(input logic signed [W-1:0] q);
        logic signed [15:0] t;
        begin
            t = {{(16-W){q[W-1]}}, q};
            t = (t + (16'sd1 <<< (FRAC - 1))) >>> FRAC;
            if (t > 16'sd127)
                q_to_led = 8'h7F;
            else if (t < -16'sd128)
                q_to_led = 8'h80;
            else
                q_to_led = t[7:0];
        end
    endfunction

    always_ff @(posedge clk) begin
        if (!reset_n)
            LED <= 8'h00;
        else if (mem_wb_valid && mem_wb_led_we)
            LED <= q_to_led(mem_wb_result);
    end

    // ======================================================================
    // Sequential: IF / ID / EX-MEM / MEM-WB pipeline registers
    // ======================================================================
    // PC + IF/ID + ID/EX (fetch control, HOLD redirect, hazard stall)
    always_ff @(posedge clk) begin
        if (!reset_n) begin
            pc            <= '0;
            if_id_valid   <= 1'b0;
            if_id_instr   <= '0;
            id_ex_valid   <= 1'b0;
            id_ex_is_mul  <= 1'b0;
            id_ex_reg_we  <= 1'b0;
            id_ex_led_we  <= 1'b0;
            id_ex_op_b_imm<= 1'b0;
            id_ex_wr_sw   <= 1'b0;
            id_ex_rs_no   <= 2'd0;
            id_ex_rd_no   <= 2'd0;
            id_ex_rs_val  <= '0;
            id_ex_rd_val  <= '0;
            id_ex_sw_q    <= '0;
            id_ex_imm8    <= 8'h00;
        end else if (id_hold_taken) begin
            // HOLD condition true (a==sw8): branch to target, flush IF/ID
            // and inject a bubble into EX. Self-target holds/polls the HOLD.
            pc          <= if_id_instr[Psize-1:0];
            if_id_valid <= 1'b0;
            id_ex_valid <= 1'b0;
        end else if (stall) begin
            // MULI in EX + dependent in ID: hold PC/IF-ID, bubble EX.
            id_ex_valid <= 1'b0;
        end else begin
            // Normal fetch: current PC instruction enters IF/ID, PC+1.
            if_id_valid <= 1'b1;
            if_id_instr <= imem_instr;
            pc          <= pc + 1'b1;

            // ID/EX: HOLD (not taken) and bubbles do not enter EX.
            if (if_id_valid && !id_is_hold) begin
                id_ex_valid    <= 1'b1;
                id_ex_is_mul   <= dec_is_mul;
                id_ex_reg_we   <= dec_reg_we;
                id_ex_led_we   <= dec_led_we;
                id_ex_op_b_imm <= dec_op_b_imm;
                id_ex_wr_sw    <= dec_wr_sw;
                id_ex_rs_no    <= id_rs_no;
                id_ex_rd_no    <= id_rd_no;
                id_ex_rs_val   <= id_rs_val;
                id_ex_rd_val   <= id_rd_val;
                id_ex_sw_q     <= id_sw_q;
                id_ex_imm8     <= id_imm8;
            end else begin
                id_ex_valid <= 1'b0;
            end
        end
    end

    // EX -> MEM
    always_ff @(posedge clk) begin
        if (!reset_n) begin
            ex_mem_valid  <= 1'b0;
            ex_mem_is_mul <= 1'b0;
            ex_mem_reg_we <= 1'b0;
            ex_mem_led_we <= 1'b0;
            ex_mem_rd     <= 2'd0;
            ex_mem_result <= '0;
            ex_mem_mul_lo <= '0;
            ex_mem_mul_hi <= '0;
        end else begin
            ex_mem_valid  <= id_ex_valid;
            ex_mem_is_mul <= id_ex_valid && id_ex_is_mul;
            ex_mem_reg_we <= id_ex_valid && id_ex_reg_we;
            ex_mem_led_we <= id_ex_valid && id_ex_led_we;
            ex_mem_rd     <= id_ex_rd_no;
            if (id_ex_valid && id_ex_is_mul) begin
                ex_mem_mul_lo <= mul_p_lo;
                ex_mem_mul_hi <= mul_p_hi;
                ex_mem_result <= '0;
            end else begin
                ex_mem_mul_lo <= '0;
                ex_mem_mul_hi <= '0;
                ex_mem_result <= ex_result;
            end
        end
    end

    // MEM -> WB
    always_ff @(posedge clk) begin
        if (!reset_n) begin
            mem_wb_valid   <= 1'b0;
            mem_wb_reg_we  <= 1'b0;
            mem_wb_led_we  <= 1'b0;
            mem_wb_rd      <= 2'd0;
            mem_wb_result  <= '0;
        end else begin
            mem_wb_valid  <= ex_mem_valid;
            mem_wb_reg_we <= ex_mem_valid && ex_mem_reg_we;
            mem_wb_led_we <= ex_mem_valid && ex_mem_led_we;
            mem_wb_rd     <= ex_mem_rd;
            mem_wb_result <= mem_result;
        end
    end

endmodule
