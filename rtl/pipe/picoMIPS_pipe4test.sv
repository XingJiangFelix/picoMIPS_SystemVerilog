//-----------------------------------------------------------------------------
// picoMIPS_pipe4test.sv -- DE0 top wrapper for the pipelined streaming engine
//
// The pipeline runs at the full 50 MHz board clock and produces one 8-bit
// result on every clock after fill. Slide switches cannot supply a new byte
// every 20 ns, so this wrapper contains a built-in streaming stimulus source:
//
//   cnt[0]      : phase: 0 -> x, 1 -> y
//   cnt[16:1]   : pair index 0..65535 -> x = pair[7:0], y = pair[15:8]
//
// in_valid is tied high, so the pipeline continuously sweeps all 65,536
// signed (x,y) pairs and emits x2, y2 alternately, one result per clock.
//
// LED[7:0] is only a slow human-readable monitor: it latches out_data on a
// 10 Hz tick (TICK_DIV=5,000,000 at 50 MHz). The real one-result-per-clock
// throughput is verified in simulation (tb/tb_picoMIPS_pipe.sv) and would be
// observed on hardware with SignalTap / a logic analyzer on out_data/out_valid.
//-----------------------------------------------------------------------------
module picoMIPS_pipe4test #(
    parameter int unsigned TICK_DIV = 5_000_000 // 50 MHz -> 10 Hz LED sample
) (
    input  logic       fastclk,     // 50 MHz DE0 clock
    input  logic       SW_RESET_N,  // DE0 SW[9]: reset, active low
    output logic [9:0] LED          // slow monitor: [7:0] data, [8] sel, [9] valid seen
);

    logic rst_n;
    logic tick;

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

    // ------------------------------------------------------------------
    // Built-in exhaustive streaming source: x,y alternating, all pairs
    // ------------------------------------------------------------------
    logic [16:0] cnt;
    logic        in_valid;
    logic signed [7:0] in_data;

    always_ff @(posedge fastclk) begin
        if (!rst_n)
            cnt <= '0;
        else
            cnt <= cnt + 17'd1;
    end

    // cnt[0]=0 -> low byte of pair index is x; cnt[0]=1 -> high byte is y
    assign in_data  = cnt[0] ? $signed(cnt[16:9]) : $signed(cnt[8:1]);
    assign in_valid = 1'b1;

    // ------------------------------------------------------------------
    // Pipeline
    // ------------------------------------------------------------------
    logic              out_valid;
    logic signed [7:0] out_data;
    logic              out_sel; // 0=x2, 1=y2

    picoMIPS_pipe u_pipe (
        .clk       (fastclk),
        .reset_n   (rst_n),
        .in_valid  (in_valid),
        .in_data   (in_data),
        .out_valid (out_valid),
        .out_data  (out_data),
        .out_sel   (out_sel)
    );

    // ------------------------------------------------------------------
    // Slow LED monitor: latch one result per 10 Hz tick
    //   LED[7:0] : signed result (x2 or y2)
    //   LED[8]   : out_sel of the sampled result (0=x2, 1=y2)
    //   LED[9]   : sticky "output stream has been valid" indicator
    // ------------------------------------------------------------------
    always_ff @(posedge fastclk) begin
        if (!rst_n)
            LED <= 10'h000;
        else if (tick && out_valid) begin
            LED[7:0] <= out_data;
            LED[8]   <= out_sel;
            LED[9]   <= 1'b1;
        end
    end

endmodule
