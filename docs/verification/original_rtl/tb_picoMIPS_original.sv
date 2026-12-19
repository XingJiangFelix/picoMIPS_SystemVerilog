// tb_picoMIPS.sv -- self-checking, handshake-driving testbench for picoMIPS.
// Drives SW[9] (active-low reset), SW[8] (handshake switch), SW[7:0] (data),
// emulates a human toggling SW8 as the HOLD instructions require, and records
// the LED and the internal registers.
//
// Handshake implemented (as decoded from prog1.sv / decoder.sv):
//   PC=1  HOLD a=0 -> advances only while SW8=1      (wait for x1)
//   PC=2  INPUT %0  -> captures SW[7:0] on posedge
//   PC=3  HOLD a=1 -> advances only while SW8=0      (commit x1)
//   PC=4  HOLD a=0 -> advances only while SW8=1      (wait for y1)
//   PC=5  INPUT %1  -> captures SW[7:0] on posedge
//   PC=6  HOLD a=1 -> advances only while SW8=0      (commit y1)
//   PC=7..10 compute x2; LED (opcode==ADDI at PC=10) shows x2
//   PC=11 HOLD a=0 -> advances only while SW8=1      (release x2)
//   PC=12..15 compute y2; LED (opcode==ADDI at PC=15) shows y2
//   PC=16 HOLD a=1 -> advances only while SW8=0      (release y2)
//   PC=17 HOLD a=0, target 0 -> SW8=0 branches back to 0; SW8=1 would fall through
`timescale 1ns/1ps

module tb_picoMIPS;

  logic        clk;
  logic [9:0]  SW;
  wire  [7:0]  LED;

  picoMIPS dut (.clk(clk), .SW(SW), .LED(LED));

  initial clk = 1'b0;
  always #5 clk = ~clk;          // 10 ns period

  integer errors;
  integer t;

  // ---------------------------------------------------------------
  // expected-value model: the hardware does
  //   MULI: full 16-bit signed product, keep bits [14:7]  == floor(p/128)
  //   ADD/ADDI: 8-bit wrap-around
  // This is the *mathematical prediction of this RTL's arithmetic*, not
  // the ideal real-valued formula; both are printed for comparison.
  // ---------------------------------------------------------------
  function automatic integer floor_div128(input integer p);
    begin
      if (p >= 0) floor_div128 = p / 128;
      else        floor_div128 = - ((-p + 127) / 128);
    end
  endfunction

  function automatic [7:0] model_x2(input integer x, input integer y);
    integer v;
    begin
      v = floor_div128(x * 96) + floor_div128(y * 64) + 20;
      model_x2 = v & 255;
    end
  endfunction

  function automatic [7:0] model_y2(input integer x, input integer y);
    integer v;
    begin
      v = floor_div128(x * -64) + floor_div128(y * 96) - 20;
      model_y2 = v & 255;
    end
  endfunction

  // ---------------------------------------------------------------
  // low-level driving helpers
  // ---------------------------------------------------------------
  task automatic wait_pc(input logic [4:0] target, input integer maxcyc, input string where);
    integer c;
    begin
      c = 0;
      while ((dut.PCout !== target) && (c < maxcyc)) begin
        @(posedge clk); #1;
        c = c + 1;
      end
      if (dut.PCout !== target) begin
        $display("ERROR t=%0t %s: timeout waiting for PC=%0d (PC=%b), SW=%b",
                 $time, where, target, dut.PCout, SW);
        errors = errors + 1;
      end
    end
  endtask

  task automatic check_led(input [7:0] expected, input string where);
    begin
      if (LED !== expected) begin
        $display("ERROR t=%0t %s: LED=%b (%0d) expected %b (%0d)", $time, where,
                 LED, LED, expected, expected);
        errors = errors + 1;
      end
    end
  endtask

  // Dwell at a HOLD state for a few rising edges with the blocking value on
  // SW8, and verify the PC really stays there (this is what a human does).
  task automatic dwell_pc(input logic [4:0] target, input integer cycles, input string where);
    integer c;
    begin
      for (c = 0; c < cycles; c = c + 1) begin
        @(posedge clk); #1;
        if (dut.PCout !== target) begin
          $display("ERROR t=%0t %s: PC left HOLD state %0d -> %b while SW8 should block it (SW=%b)",
                   $time, where, target, dut.PCout, SW);
          errors = errors + 1;
        end
      end
      $display("  [hold] PC stayed at %0d for %0d extra clock edge(s) with SW8=%b (SW=%b)", target, cycles, SW[8], SW);
    end
  endtask

  // Run one full x1,y1 -> x2,y2 trial.  If high_at_release=1, SW8 is held
  // high while reset is released and x1 is already on SW[7:0]; the PC then
  // runs 0->1->2->3 with no pause at PC=1.
  task automatic run_trial(
      input integer trial_no,
      input logic [7:0] x,
      input logic [7:0] y,
      input logic high_at_release,
      input integer do_reset
    );
    reg signed [7:0] sx, sy;
    reg [7:0] exp_x2, exp_y2;
    reg [7:0] led_x2, led_y2;
    reg [7:0] reg_x2, reg_y2;
    real ideal_x2, ideal_y2;
    begin
      sx = x; sy = y;
      exp_x2 = model_x2(sx, sy);
      exp_y2 = model_y2(sx, sy);
      // exact real-valued formula (for comparison only; the RTL truncates)
      ideal_x2 = (3.0 * sx + 2.0 * sy) / 4.0 + 20.0;
      ideal_y2 = (-2.0 * sx + 3.0 * sy) / 4.0 - 20.0;

      if (do_reset) begin
        // Assert reset (SW9=0) at a falling edge; hold for two rising edges.
        @(negedge clk);
        SW = {1'b0, high_at_release, (high_at_release ? x : 8'h00)};
        repeat (2) @(posedge clk);
        #1;
        if (dut.PCout !== 5'd0) begin
          $display("ERROR t=%0t reset: PCout=%b, expected 0", $time, dut.PCout);
          errors = errors + 1;
        end
        // Release reset at the next falling edge. SW8/data are as requested.
        @(negedge clk);
        SW = {1'b1, high_at_release, (high_at_release ? x : 8'h00)};
      end

      if (high_at_release) begin
        // PC: 0 (MULI) -> 1 -> 2 (INPUT %0) -> 3 (HOLD1); SW8 stays high so it holds.
        wait_pc(3, 20, "high-release -> PC=3");
        #1;
        if (dut.gpr.gpr[0] !== x) begin
          $display("ERROR t=%0t high-release: gpr[0]=%b expected x1=%b", $time, dut.gpr.gpr[0], x);
          errors = errors + 1;
        end
        $display("  [high-release] SW8 held high: PC=3 reached, gpr[0]=%b (x1=%b) sampled without pause at PC=1", dut.gpr.gpr[0], x);
        dwell_pc(3, 2, "high-release PC=3 HOLD1");
        // Drop SW8=0: PC 3->4 (HOLD0 holds at 4 because SW8=0). y1 must be on SW when we raise SW8.
        @(negedge clk); SW = {1'b1, 1'b0, x};
        wait_pc(4, 20, "high-release -> PC=4");
        dwell_pc(4, 2, "high-release PC=4 HOLD0");
      end else begin
        // Release with SW8=0 and x1 on the switches.
        wait_pc(1, 20, "low-release -> PC=1");
        dwell_pc(1, 3, "PC=1 HOLD0 waiting for SW8=1");
        // PC=1 HOLD0 with SW8=0 holds.  Raise SW8=1 with x1 on SW[7:0].
        @(negedge clk); SW = {1'b1, 1'b1, x};
        wait_pc(3, 20, "x1 -> PC=3");
        #1;
        if (dut.gpr.gpr[0] !== x) begin
          $display("ERROR t=%0t gpr[0]=%b expected x1=%b", $time, dut.gpr.gpr[0], x);
          errors = errors + 1;
        end
        dwell_pc(3, 2, "PC=3 HOLD1 waiting for SW8=0");
        // PC=3 HOLD1 with SW8=1 holds.  Drop SW8=0 to commit x1 and move to PC=4.
        @(negedge clk); SW = {1'b1, 1'b0, x};
        wait_pc(4, 20, "commit x1 -> PC=4");
        dwell_pc(4, 2, "PC=4 HOLD0 waiting for SW8=1");
      end

      // PC=4 HOLD0 with SW8=0 holds.  Raise SW8=1 with y1 on SW[7:0].
      @(negedge clk); SW = {1'b1, 1'b1, y};
      wait_pc(6, 20, "y1 -> PC=6");
      #1;
      if (dut.gpr.gpr[1] !== y) begin
        $display("ERROR t=%0t gpr[1]=%b expected y1=%b", $time, dut.gpr.gpr[1], y);
        errors = errors + 1;
      end
      $display("  x1=%0d (0x%02h) y1=%0d (0x%02h): gpr[0]=%b gpr[1]=%b", sx, x, sy, y, dut.gpr.gpr[0], dut.gpr.gpr[1]);
      dwell_pc(6, 2, "PC=6 HOLD1 waiting for SW8=0");

      // Drop SW8=0 at PC=6 (HOLD1) and let PC run 6->7->8->9->10->11 with SW8=0.
      // PC=11 is HOLD0 and holds while SW8=0, so LED retains the x2 shown at PC=10.
      @(negedge clk); SW = {1'b1, 1'b0, y};
      wait_pc(11, 40, "x2 display -> PC=11");
      #1;
      dwell_pc(11, 3, "PC=11 HOLD0 waiting for SW8=1; LED must retain x2");
      led_x2 = LED;
      reg_x2 = dut.gpr.gpr[2];
      $display("  x2: LED=%b 0x%02h (%0d signed)  gpr[2]=%b 0x%02h (%0d signed) | model(floor)=%0d (0x%02h) | ideal real formula=%0.2f",
               led_x2, led_x2, $signed(led_x2), reg_x2, reg_x2, $signed(reg_x2),
               exp_x2, exp_x2, ideal_x2);
      if (led_x2 !== exp_x2) begin
        $display("ERROR t=%0t x2: LED=%0d expected model %0d", $time, led_x2, exp_x2);
        errors = errors + 1;
      end
      if (reg_x2 !== exp_x2) begin
        $display("ERROR t=%0t x2: gpr[2]=%0d expected model %0d", $time, reg_x2, exp_x2);
        errors = errors + 1;
      end
      if (led_x2 !== reg_x2) begin
        $display("ERROR t=%0t x2: LED (%0d) != gpr[2] (%0d) -- stale/latched LED", $time, led_x2, reg_x2);
        errors = errors + 1;
      end

      // Raise SW8=1 at PC=11 (HOLD0 passes); run 11->12->...->16 with SW8=1.
      // PC=16 HOLD1 holds while SW8=1.  LED shows y2 set at PC=15.
      @(negedge clk); SW = {1'b1, 1'b1, y};
      wait_pc(16, 40, "y2 display -> PC=16");
      #1;
      dwell_pc(16, 2, "PC=16 HOLD1 waiting for SW8=0; LED must retain y2");
      led_y2 = LED;
      reg_y2 = dut.gpr.gpr[2];
      $display("  y2: LED=%b 0x%02h (%0d signed)  gpr[2]=%b 0x%02h (%0d signed) | model(floor)=%0d (0x%02h) | ideal real formula=%0.2f",
               led_y2, led_y2, $signed(led_y2), reg_y2, reg_y2, $signed(reg_y2),
               exp_y2, exp_y2, ideal_y2);
      if (led_y2 !== exp_y2) begin
        $display("ERROR t=%0t y2: LED=%0d expected model %0d", $time, led_y2, exp_y2);
        errors = errors + 1;
      end
      if (reg_y2 !== exp_y2) begin
        $display("ERROR t=%0t y2: gpr[2]=%0d expected model %0d", $time, reg_y2, exp_y2);
        errors = errors + 1;
      end
      if (led_y2 !== reg_y2) begin
        $display("ERROR t=%0t y2: LED (%0d) != gpr[2] (%0d) -- stale/latched LED", $time, led_y2, reg_y2);
        errors = errors + 1;
      end

      // Drop SW8=0 at PC=16 (HOLD1 passes) -> PC=17 (HOLD0, target 0).
      // With SW8=0 PC=17 branches to 0, then 0->1 and HOLD0 with SW8=0 holds at 1.
      // LED must retain y2 the whole time (no ADDI executed).
      @(negedge clk); SW = {1'b1, 1'b0, y};
      wait_pc(17, 10, "release y2 -> PC=17");
      #1;
      check_led(exp_y2, "LED at PC=17 (retained y2)");
      wait_pc(1, 10, "wrap to 0 -> PC=1");
      #1;
      check_led(exp_y2, "LED at PC=1 after wrap (retained y2)");
      $display("  wrap: PC=17 --SW8=0--> PC=0 -> PC=1; LED retained %0d (y2) after wrap; ready for next pair at PC=1", exp_y2);

      $display("TRIAL %0d RESULT: x1=%0d y1=%0d -> x2=%0d (0x%02h) y2=%0d (0x%02h)%s",
               trial_no, sx, sy, led_x2, led_x2, led_y2, led_y2,
               (high_at_release ? " [SW8 high through reset release]" : ""));
      $display("----------------------------------------------------------------------");
    end
  endtask

  // ---------------------------------------------------------------
  // main sequence
  // ---------------------------------------------------------------
  integer n;
  integer xv, yv;
  logic [7:0] xb, yb;
  integer xv_arr  [0:9];
  integer yv_arr  [0:9];
  integer high_arr[0:9];

  initial begin
    errors = 0;
    SW = 10'b0000000000;

    $display("======================================================================");
    $display("picoMIPS simulation -- tb_picoMIPS.sv");
    $display("clk period 10 ns; reset SW[9] active low; handshake switch SW[8]; data SW[7:0]");
    $display("======================================================================");

    // ---------- Probe 1: power-up / before first ADDI ----------
    #1;
    $display("PROBE0 t=%0t (before first clock edge): PCout=%b LED=%b gpr[0]=%b gpr[1]=%b gpr[2]=%b gpr[3]=%b",
             $time, dut.PCout, LED, dut.gpr.gpr[0], dut.gpr.gpr[1], dut.gpr.gpr[2], dut.gpr.gpr[3]);
    @(posedge clk); #1;
    $display("PROBE1 t=%0t after first posedge with SW9=0: PCout=%b LED=%b gpr[0]=%b",
             $time, dut.PCout, LED, dut.gpr.gpr[0]);
    @(posedge clk); #1;
    $display("PROBE2 t=%0t after reset held: PCout=%b LED=%b gpr[0]=%b",
             $time, dut.PCout, LED, dut.gpr.gpr[0]);
    // Release reset with SW8=0, x=0 on switches. PC=0 MULI %0,%0,0 executes at next posedge.
    @(negedge clk); SW = {1'b1, 1'b0, 8'h00};
    @(posedge clk); #1;
    $display("PROBE3 t=%0t after instruction 0 (MULI %%0,%%0,0) at PC=0 -> PCout=%0d: gpr[0]=%b LED=%b (LED not yet driven by an ADDI)",
             $time, dut.PCout, dut.gpr.gpr[0], LED);
    if (dut.gpr.gpr[0] !== 8'hxx) begin
      $display("NOTE t=%0t gpr[0] after MULI %%0,%%0,0 is %b (expected X in 4-state RTL simulation)", $time, dut.gpr.gpr[0]);
    end
    if (LED !== 8'hxx) begin
      $display("NOTE t=%0t LED before first ADDI is %b (expected X in 4-state RTL simulation)", $time, LED);
    end

    // ---------- Test vectors ----------
    // (40,40), (48,48), (41,41), (1,1), (127,127), (-128,-128),
    // (-128,127), (100,-100), (0,0), plus two high-at-release runs.
    xv_arr[0]=40;  yv_arr[0]=40;  high_arr[0]=0;
    xv_arr[1]=48;  yv_arr[1]=48;  high_arr[1]=0;
    xv_arr[2]=41;  yv_arr[2]=41;  high_arr[2]=0;
    xv_arr[3]=1;   yv_arr[3]=1;   high_arr[3]=0;
    xv_arr[4]=127; yv_arr[4]=127; high_arr[4]=0;
    xv_arr[5]=-128;yv_arr[5]=-128;high_arr[5]=0;
    xv_arr[6]=-128;yv_arr[6]=127; high_arr[6]=0;
    xv_arr[7]=100; yv_arr[7]=-100;high_arr[7]=0;
    xv_arr[8]=0;   yv_arr[8]=0;   high_arr[8]=0;
    xv_arr[9]=40;  yv_arr[9]=40;  high_arr[9]=1;

    $display("");
    $display("TRIALS (handshake: SW8 low at reset release; data on SW[7:0] before each INPUT):");
    $display("----------------------------------------------------------------------");
    for (n = 0; n < 10; n = n + 1) begin
      xv = xv_arr[n]; yv = yv_arr[n];
      xb = xv[7:0]; yb = yv[7:0];
      run_trial(n + 1, xb, yb, high_arr[n][0], 1'b1);
    end

    // ---------- Second high-at-release run: (-128,127) ----------
    $display("TRIALS (extra high-at-release run):");
    $display("----------------------------------------------------------------------");
    run_trial(11, 8'h80, 8'h7F, 1'b1, 1'b1);

    $display("======================================================================");
    if (errors == 0)
      $display("SIMULATION PASS: all checked values matched the floor-truncation RTL model.");
    else
      $display("SIMULATION FINISHED with %0d ERROR(S).", errors);
    $display("Total errors: %0d", errors);
    $display("======================================================================");
    $finish;
  end

  // global watchdog
  initial begin
    #200000;
    $display("ERROR: global timeout at t=%0t", $time);
    $finish;
  end

endmodule
