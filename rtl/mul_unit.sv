//-----------------------------------------------------------------------------
// mul_unit.sv -- iterative shift-add multiplier for MULI
//
// Replaces the combinational 8x8 array multiplier that used to sit on the
// single-cycle critical path. One multiply now takes 8 fast-clock iterations
// (160 ns at 50 MHz) and is completely invisible at the 10 Hz instruction
// tick. Latency is reported through busy/done; the core writes the register
// and advances the PC on the done edge.
//
// Semantics (unchanged ISA):
//   a      : signed W-bit Q(W-1-FRAC).FRAC register value
//   coeff  : signed 8-bit Q0.7 coefficient (0x60=+0.75, 0x40=+0.5, 0xC0=-0.5)
//   result : round(a * coeff / 128) in the same Q format, saturated to W bits
//
// Implementation: multiply the magnitudes with an 8-step shift-add loop,
// then restore the sign and round to nearest (ties toward +infinity):
//   result_raw = (signed_product + 64) >>> 7
//-----------------------------------------------------------------------------
`include "opcodes.sv"

module mul_unit #(
    parameter int unsigned W = `DATA_W
) (
    input  logic                 clk,
    input  logic                 reset_n,
    input  logic                 start,  // pulse: launch a multiply (only when !busy)
    input  logic signed [W-1:0]  a,
    input  logic signed [7:0]    coeff,
    output logic                 busy,
    output logic                 done,   // high during the final iteration; result valid
    output logic signed [W-1:0]  result
);

    // Unsigned magnitude accumulator: |a| <= 2^(W-1), |coeff| <= 2^7, so the
    // largest product is 2^(W+6), which fits in W+7 unsigned bits.
    localparam int unsigned AW = W + 7;

    localparam logic signed [W-1:0]   MAX_V = {1'b0, {(W-1){1'b1}}};
    localparam logic signed [W-1:0]   MIN_V = {1'b1, {(W-1){1'b0}}};
    localparam logic signed [AW:0]    MAX_E = (1 <<< (W-1)) - 1;
    localparam logic signed [AW:0]    MIN_E = -(1 <<< (W-1));
    localparam logic signed [AW:0]    RND   = 64; // half of 2^7

    // Magnitude and sign of the operands (combinational, sampled on start).
    logic [W-1:0] a_u, mag_a;
    logic [7:0]   coeff_u, neg_c, mag_b;
    logic         sign_in;

    assign a_u     = a;
    assign coeff_u = coeff;
    assign mag_a   = a[W-1]     ? (~a_u + {{(W-1){1'b0}}, 1'b1}) : a_u;
    assign neg_c   = ~coeff_u + 8'd1;
    assign mag_b   = coeff[7]   ? neg_c : coeff_u;
    assign sign_in = a[W-1] ^ coeff[7];

    logic              busy_q;
    logic [AW-1:0]     acc, mcand;
    logic [7:0]        mplier;
    logic [2:0]        cnt;
    logic              sign_q;

    logic [AW-1:0]     acc_next;
    assign acc_next = acc + (mplier[0] ? mcand : {AW{1'b0}});

    // One iteration per fast clock: test mplier[0], accumulate, shift.
    always_ff @(posedge clk) begin
        if (!reset_n) begin
            busy_q  <= 1'b0;
            acc     <= '0;
            mcand   <= '0;
            mplier  <= '0;
            cnt     <= 3'd0;
            sign_q  <= 1'b0;
        end else if (start && !busy_q) begin
            busy_q  <= 1'b1;
            acc     <= '0;
            mcand   <= {{(AW-W){1'b0}}, mag_a};
            mplier  <= mag_b;
            cnt     <= 3'd0;
            sign_q  <= sign_in;
        end else if (busy_q) begin
            if (cnt == 3'd7) begin
                busy_q <= 1'b0;      // final iteration: result taken by core
            end else begin
                acc    <= acc_next;
                mcand  <= mcand << 1;
                mplier <= mplier >> 1;
                cnt    <= cnt + 3'd1;
            end
        end
    end

    assign busy = busy_q;
    assign done = busy_q && (cnt == 3'd7);

    // Final sign restoration, rounding and saturation (combinational on the
    // last iteration's acc_next).
    logic signed [AW:0] prod_s, rounded;

    always_comb begin
        if (sign_q)
            prod_s = -$signed({1'b0, acc_next});
        else
            prod_s =  $signed({1'b0, acc_next});

        rounded = (prod_s + RND) >>> 7;

        if (rounded > MAX_E)
            result = MAX_V;
        else if (rounded < MIN_E)
            result = MIN_V;
        else
            result = rounded[W-1:0];
    end

endmodule
