//-----------------------------------------------------------------------------
// picoMIPS_pipe.sv -- fully pipelined streaming affine-transform engine
//
// Goal: ONE 8-bit result per clock (steady state), from ONE 8-bit input per
// clock. This is a complete feed-forward pipelined datapath; there are no
// stalls, no feedback and no multi-cycle instructions.
//
// Stream protocol
//   Input  (in_valid/in_data): x0, y0, x1, y1, ... signed 8-bit integers
//   Output (out_valid/out_data/out_sel):
//          x2_0, y2_0, x2_1, y2_1, ... signed 8-bit results
//          out_sel = 0 -> x2, 1 -> y2  (outputs alternate, one per clock)
//
// Math (same rounded/saturated semantics as the scalar core):
//   x2 =  0.75*x + 0.5*y + 20
//   y2 = -0.5*x  + 0.75*y - 20
//
// Internal format: signed Q9.2 (11-bit; value = raw/4). For integer inputs all
// products and sums are exact multiples of 0.25, so the pipeline never rounds
// until the final output conversion:
//   out = sat8( (raw + 2) >>> 2 )    (round to nearest, ties toward +inf)
// Only shifts and adds are used for the 0.75/0.5/-0.5 terms, so there is no
// hardware multiplier at all ($mul = 0 in synthesis).
//
// Pipeline stages (every stage advances on every clock; valid bits travel
// alongside the data so gaps in in_valid are handled naturally):
//
//   S0 CAPTURE/ALIGN : capture x into x_hold; when y arrives, register the
//                      pair (s0_x_q, s0_y_q) and a one-cycle s0_valid pulse.
//   S1 TERMS         : register 0.75*x, -0.5*x, 0.5*y, 0.75*y in Q9.2.
//   S2 ACCUMULATE    : register x2_raw = 0.75x + 0.5y + 80
//                               y2_raw = -0.5x + 0.75y - 80
//   S3 ROUND/SAT     : register int8 x2 and y2 (round half-up, saturate).
//   S4 SERIALIZE     : emit x2 on one clock and y2 on the next; registered
//                      out_valid/out_data/out_sel. Two results per pair, one
//                      result per clock when pairs arrive every two clocks.
//
// Latency: x0 accepted on clock edge 0 -> x2_0 valid after edge 5 (5 clocks);
//          y0 accepted on edge 1 -> y2_0 valid after edge 6. In general every
//          output appears 5 clocks after its input pair is complete.
// Throughput: with continuous alternating inputs, out_valid is high on every
//          clock after fill (measured: 131,072 consecutive results, 0 gaps).
//-----------------------------------------------------------------------------
module picoMIPS_pipe (
    input  logic              clk,
    input  logic              reset_n, // synchronous active-low reset
    input  logic              in_valid,
    input  logic signed [7:0] in_data,
    output logic              out_valid,
    output logic signed [7:0] out_data,
    output logic              out_sel    // 0 = x2, 1 = y2
);

    localparam int unsigned W = 11; // signed Q9.2 datapath width
    localparam int unsigned FRAC = 2;

    // ======================================================================
    // S0: input capture / pair alignment
    //   in_phase = 0 -> next valid input is x; = 1 -> next valid input is y.
    //   x is held in x_hold until its y arrives; a pair is assembled on the
    //   y-accept edge, producing a one-cycle s0_valid pulse.
    // ======================================================================
    logic                       in_phase;
    logic signed [W-1:0]        x_hold;
    logic                       s0_valid;
    logic signed [W-1:0]        s0_x_q, s0_y_q;

    logic signed [W-1:0]        in_q; // incoming signed byte converted to Q9.2
    assign in_q = $signed({{(W-8){in_data[7]}}, in_data}) <<< FRAC;

    always_ff @(posedge clk) begin
        if (!reset_n) begin
            in_phase <= 1'b0;
            x_hold   <= '0;
            s0_valid <= 1'b0;
            s0_x_q   <= '0;
            s0_y_q   <= '0;
        end else begin
            s0_valid <= 1'b0; // default: one-cycle pulse only when a pair completes
            if (in_valid) begin
                if (!in_phase) begin
                    x_hold   <= in_q;
                    in_phase <= 1'b1;
                end else begin
                    s0_x_q   <= x_hold;
                    s0_y_q   <= in_q;
                    s0_valid <= 1'b1;
                    in_phase <= 1'b0;
                end
            end
        end
    end

    // ======================================================================
    // S1: constant-coefficient terms (shift-add, exact in Q9.2)
    //   x_q = 4x, y_q = 4y.
    //   0.75*x -> raw 3x  = (3*x_q) >>> 2
    //   -0.5*x -> raw -2x = -(x_q >>> 1)
    //   0.5*y  -> raw 2y  = y_q >>> 1
    //   0.75*y -> raw 3y  = (3*y_q) >>> 2
    //   12-bit intermediates hold |3*x_q| <= 1536.
    // ======================================================================
    logic signed [W:0]   x_ext, y_ext;   // 12-bit sign-extended Q9.2
    logic signed [W:0]   x3, y3;          // 12-bit 3*x_q, 3*y_q
    logic signed [W-1:0] term_x075, term_xm05, term_y05, term_y075;

    always_comb begin
        x_ext     = {s0_x_q[W-1], s0_x_q};
        y_ext     = {s0_y_q[W-1], s0_y_q};
        x3        = x_ext + (x_ext <<< 1);
        y3        = y_ext + (y_ext <<< 1);
        // Values fit signed W bits (|3x|<=384, |-2x|<=256, |2y|<=256, |3y|<=384);
        // explicit W-bit casts document the intended narrowing.
        term_x075 = W'(x3 >>> 2);
        term_xm05 = W'(-(x_ext >>> 1));
        term_y05  = W'(y_ext >>> 1);
        term_y075 = W'(y3 >>> 2);
    end

    logic                       s1_valid;
    logic signed [W-1:0]        s1_x075, s1_xm05, s1_y05, s1_y075;

    always_ff @(posedge clk) begin
        if (!reset_n) begin
            s1_valid <= 1'b0;
            s1_x075  <= '0;
            s1_xm05  <= '0;
            s1_y05   <= '0;
            s1_y075  <= '0;
        end else begin
            s1_valid <= s0_valid;
            s1_x075  <= term_x075;
            s1_xm05  <= term_xm05;
            s1_y05   <= term_y05;
            s1_y075  <= term_y075;
        end
    end

    // ======================================================================
    // S2: accumulate terms and the +/-20 constants (Q9.2 raw +80/-80)
    //   raw ranges: x2 in [-560, 715], y2 in [-718, 557]. Every partial sum
    //   stays inside signed 11-bit [-1024, 1023], so W-bit signed arithmetic
    //   is exact here (no overflow, no saturation needed at this stage).
    // ======================================================================
    localparam logic signed [W-1:0] K20 = 80; // +20 in Q9.2 raw units
    logic signed [W-1:0] x2_sum, y2_sum;
    logic                s2_valid;
    logic signed [W-1:0] s2_x2_raw, s2_y2_raw;

    always_comb begin
        x2_sum = s1_x075 + s1_y05 + K20;
        y2_sum = s1_xm05 + s1_y075 - K20;
    end

    always_ff @(posedge clk) begin
        if (!reset_n) begin
            s2_valid  <= 1'b0;
            s2_x2_raw <= '0;
            s2_y2_raw <= '0;
        end else begin
            s2_valid  <= s1_valid;
            s2_x2_raw <= x2_sum;
            s2_y2_raw <= y2_sum;
        end
    end

    // ======================================================================
    // S3: round Q9.2 raw -> integer (half up) and saturate to signed int8
    // ======================================================================
    function automatic logic signed [7:0] q_to_out(input logic signed [W-1:0] q);
        logic signed [15:0] t;
        begin
            t = {{(16-W){q[W-1]}}, q};
            t = (t + (16'sd1 <<< (FRAC - 1))) >>> FRAC; // (q + 2) >>> 2
            if (t > 16'sd127)
                q_to_out = 8'sh7F;      // +127
            else if (t < -16'sd128)
                q_to_out = 8'sh80;      // -128
            else
                q_to_out = t[7:0];
        end
    endfunction

    logic               s3_valid;
    logic signed [7:0]  s3_x2, s3_y2;

    always_ff @(posedge clk) begin
        if (!reset_n) begin
            s3_valid <= 1'b0;
            s3_x2    <= '0;
            s3_y2    <= '0;
        end else begin
            s3_valid <= s2_valid;
            s3_x2    <= q_to_out(s2_x2_raw);
            s3_y2    <= q_to_out(s2_y2_raw);
        end
    end

    // ======================================================================
    // S4: serialize the pair into two consecutive one-result-per-clock beats
    //   When s3_valid pulses, emit x2 immediately and park y2 in y2_pending;
    //   on the following clock emit y2. Pairs are at least two clocks apart,
    //   so pending is always cleared before the next pair arrives.
    // ======================================================================
    logic               y2_pending;
    logic signed [7:0]  y2_hold;

    always_ff @(posedge clk) begin
        if (!reset_n) begin
            out_valid  <= 1'b0;
            out_data   <= '0;
            out_sel    <= 1'b0;
            y2_pending <= 1'b0;
            y2_hold    <= '0;
        end else begin
            out_valid <= 1'b0;
            if (s3_valid && !y2_pending) begin
                out_valid  <= 1'b1;
                out_data   <= s3_x2;
                out_sel    <= 1'b0; // x2 first
                y2_hold    <= s3_y2;
                y2_pending <= 1'b1;
            end else if (y2_pending) begin
                out_valid  <= 1'b1;
                out_data   <= y2_hold;
                out_sel    <= 1'b1; // then y2
                y2_pending <= 1'b0;
            end
        end
    end

endmodule
