// tb_cfo_corrector_nco.sv
// Self-checking testbench for the first RTL candidate of the pre-SRRC CFO
// corrector / NCO.  Every expected value comes from the frozen qualification
// oracle (artifacts/nco_fixed_point_golden/, converted by gen_sim_vectors.py).
// Comparison is BIT-EXACT; no tolerance is used anywhere.
//
// Packed vector word (163 bits), MSB..LSB:
//   cmd_valid(1) cmd_inc(36) fs(1) fe(1) in_i(12) in_q(12)
//   exp_phase(36) exp_cos(18) exp_sin(18) exp_out_i(14) exp_out_q(14)
`timescale 1ns/1ps

module tb_cfo_corrector_nco;

  localparam int P_BITS   = 36;
  localparam int IN_BITS  = 12;
  localparam int OUT_BITS = 14;
  localparam int AMP_BITS = 18;
  localparam int MAXN     = 20000;
  localparam string VDIR  =
    "./scripts/cfo_corrector_nco/sim_vectors";

  logic [162:0] vec [0:MAXN-1];

  function automatic logic v_cmdv(int k); return vec[k][162]; endfunction
  function automatic logic signed [P_BITS-1:0] v_cmdi(int k); return vec[k][161:126]; endfunction
  function automatic logic v_fs(int k); return vec[k][125]; endfunction
  function automatic logic v_fe(int k); return vec[k][124]; endfunction
  function automatic logic signed [IN_BITS-1:0]  v_ini(int k); return vec[k][123:112]; endfunction
  function automatic logic signed [IN_BITS-1:0]  v_inq(int k); return vec[k][111:100]; endfunction
  function automatic logic [P_BITS-1:0]          v_ph (int k); return vec[k][99:64];   endfunction
  function automatic logic signed [AMP_BITS-1:0] v_cos(int k); return vec[k][63:46];   endfunction
  function automatic logic signed [AMP_BITS-1:0] v_sin(int k); return vec[k][45:28];   endfunction
  function automatic logic signed [OUT_BITS-1:0] v_oi (int k); return vec[k][27:14];   endfunction
  function automatic logic signed [OUT_BITS-1:0] v_oq (int k); return vec[k][13:0];    endfunction

  logic clk = 0, rst_n;
  logic signed [P_BITS-1:0] cmd_increment;
  logic cmd_valid;
  logic s_valid, s_ready, s_frame_start, s_frame_end;
  logic signed [IN_BITS-1:0] s_i, s_q;
  logic m_valid, m_ready, m_frame_start, m_frame_end;
  logic signed [OUT_BITS-1:0] m_i, m_q;
  logic [P_BITS-1:0] phase_code_o;
  logic signed [P_BITS-1:0] active_increment_o;

  cfo_corrector_nco dut (
    .clk(clk), .rst_n(rst_n),
    .cmd_increment(cmd_increment), .cmd_valid(cmd_valid),
    .s_valid(s_valid), .s_ready(s_ready), .s_i(s_i), .s_q(s_q),
    .s_frame_start(s_frame_start), .s_frame_end(s_frame_end),
    .m_valid(m_valid), .m_ready(m_ready), .m_i(m_i), .m_q(m_q),
    .m_frame_start(m_frame_start), .m_frame_end(m_frame_end),
    .phase_code_o(phase_code_o), .active_increment_o(active_increment_o));

  always #5 clk = ~clk;

  int n_samples, in_chk, ph_chk, out_chk;
  int err_phase, err_cos, err_sin, err_out, err_assert;
  int in_fired, out_fired, total_err;
  bit checking;

  logic [P_BITS-1:0] phase_prev;
  logic signed [P_BITS-1:0] act_prev;
  logic fire_prev, cmdv_prev, mv_prev, mr_prev;
  logic signed [OUT_BITS-1:0] mi_prev, mq_prev;

  always @(posedge clk) begin
    if (rst_n) begin
      if (!fire_prev && (phase_code_o !== phase_prev)) begin
        $display("  ASSERT FAIL: phase advanced without sample_fire"); err_assert++;
      end
      if (!fire_prev && !cmdv_prev && (active_increment_o !== act_prev)) begin
        $display("  ASSERT FAIL: increment changed without command or sample"); err_assert++;
      end
      if (mv_prev && !mr_prev && m_valid && ((m_i !== mi_prev) || (m_q !== mq_prev))) begin
        $display("  ASSERT FAIL: output changed while valid && !ready"); err_assert++;
      end
      if (m_valid && ($isunknown(m_i) || $isunknown(m_q))) begin
        $display("  ASSERT FAIL: X escaped to output"); err_assert++;
      end
    end
    phase_prev <= phase_code_o; act_prev <= active_increment_o;
    fire_prev  <= (s_valid && s_ready); cmdv_prev <= cmd_valid;
    mv_prev <= m_valid; mr_prev <= m_ready; mi_prev <= m_i; mq_prev <= m_q;
  end

  // Checked at the clock edge: registers still hold their pre-edge values and
  // TB-driven signals were set on the preceding negedge -> no race.
  always @(posedge clk) if (rst_n && checking) begin
    if (s_valid && s_ready) begin
      if (phase_code_o !== v_ph(in_chk)) begin
        if (err_phase < 5) $display("  MM phase[%0d] got %h exp %h",
                                    in_chk, phase_code_o, v_ph(in_chk));
        err_phase++;
      end
      in_chk++; in_fired++;
    end
    if (dut.v2 && dut.pipe_en) begin
      if (dut.cos2 !== v_cos(ph_chk)) begin
        if (err_cos < 5) $display("  MM cos[%0d] got %0d exp %0d", ph_chk, dut.cos2, v_cos(ph_chk));
        err_cos++;
      end
      if (dut.sin2 !== v_sin(ph_chk)) begin
        if (err_sin < 5) $display("  MM sin[%0d] got %0d exp %0d", ph_chk, dut.sin2, v_sin(ph_chk));
        err_sin++;
      end
      ph_chk++;
    end
    if (m_valid && m_ready) begin
      if ((m_i !== v_oi(out_chk)) || (m_q !== v_oq(out_chk))) begin
        if (err_out < 5) $display("  MM out[%0d] got (%0d,%0d) exp (%0d,%0d)",
                                  out_chk, m_i, m_q, v_oi(out_chk), v_oq(out_chk));
        err_out++;
      end
      out_chk++; out_fired++;
    end
  end

  task automatic do_reset();
    checking = 0;
    rst_n = 0; s_valid = 0; cmd_valid = 0; m_ready = 1;
    s_i = 0; s_q = 0; s_frame_start = 0; s_frame_end = 0; cmd_increment = 0;
    repeat (4) @(negedge clk);
    rst_n = 1;
    @(negedge clk);
    in_chk = 0; ph_chk = 0; out_chk = 0; in_fired = 0; out_fired = 0;
    err_phase = 0; err_cos = 0; err_sin = 0; err_out = 0;
    checking = 1;
  endtask

  task automatic run_vec(input string fname, input int n, input int mode, input string label);
    int idx; bit cmd_done; int longstall; bit fired, cmd_now;
    $readmemh($sformatf("%s/%s", VDIR, fname), vec);   // xsim: brace-concat of a string task arg silently fails
    n_samples = n;
    do_reset();
    idx = 0; cmd_done = 0; longstall = 0;
    while (out_chk < n) begin
      @(negedge clk);
      if (longstall > 0) begin m_ready = 0; longstall--; end
      else if (mode == 2 || mode == 3) m_ready = ($urandom_range(99) < 70);
      else m_ready = 1;
      if (mode == 3 && ($urandom_range(1999) == 0)) longstall = 300;
      if (idx < n) begin
        if ((mode == 1 || mode == 3) && ($urandom_range(99) < 25)) begin
          s_valid = 0; cmd_valid = 0;
        end else begin
          s_valid = 1;
          s_i = v_ini(idx); s_q = v_inq(idx);
          s_frame_start = v_fs(idx); s_frame_end = v_fe(idx);
          cmd_valid     = v_cmdv(idx) && !cmd_done;
          cmd_increment = v_cmdi(idx);
        end
      end else begin
        s_valid = 0; cmd_valid = 0; s_i = '0; s_q = '0;
        s_frame_start = 0; s_frame_end = 0;
      end
      #1;                              // let the combinational ready settle
      fired = s_valid && s_ready;
      cmd_now = cmd_valid;
      @(posedge clk);
      if (fired) begin idx++; cmd_done = 0; end
      else if (cmd_now) cmd_done = 1;
    end
    checking = 0;
    $display("  %-30s n=%0d in=%0d out=%0d | ph=%0d cos=%0d sin=%0d out=%0d asrt=%0d  %s",
             label, n, in_fired, out_fired, err_phase, err_cos, err_sin, err_out, err_assert,
             (err_phase+err_cos+err_sin+err_out == 0 && in_fired == n && out_fired == n)
               ? "PASS" : "FAIL");
    total_err += err_phase + err_cos + err_sin + err_out;
    if (in_fired != n || out_fired != n) total_err++;
  endtask

  task automatic marker_test();
    logic [P_BITS-1:0] ph_before; logic signed [P_BITS-1:0] inc_before;
    do_reset(); checking = 0;
    @(negedge clk); cmd_valid = 1; cmd_increment = 36'sd83902857; s_valid = 0;
    @(posedge clk);
    @(negedge clk); cmd_valid = 0;
    repeat (20) begin
      @(negedge clk); s_valid = 1; s_i = 1000; s_q = -500; m_ready = 1;
      @(posedge clk);
    end
    @(negedge clk); s_valid = 0;
    @(posedge clk);
    ph_before = phase_code_o; inc_before = active_increment_o;
    @(negedge clk); s_frame_start = 1; s_frame_end = 1; s_valid = 0;
    repeat (5) @(posedge clk);
    @(negedge clk); s_frame_start = 0; s_frame_end = 0;
    @(posedge clk);
    if (phase_code_o !== ph_before || active_increment_o !== inc_before) begin
      $display("  frame markers                  FAIL (markers disturbed NCO state)");
      total_err++;
    end else
      $display("  frame markers                  PASS (no effect on phase or increment)");
  endtask

  task automatic reset_test();
    int idx; bit fired;
    $readmemh($sformatf("%s/frame_004.mem", VDIR), vec);
    do_reset();
    idx = 0;
    while (idx < 500) begin
      @(negedge clk);
      m_ready = 1; s_valid = 1;
      s_i = v_ini(idx); s_q = v_inq(idx);
      cmd_valid = v_cmdv(idx) && (idx == 0);
      cmd_increment = v_cmdi(idx);
      #1;
      fired = s_ready;
      @(posedge clk);
      if (fired) idx++;
    end
    @(negedge clk); s_valid = 0; cmd_valid = 0;
    do_reset(); checking = 0;
    if (phase_code_o !== '0 || active_increment_o !== '0 || m_valid !== 1'b0) begin
      $display("  mid-stream reset               FAIL phase=%h inc=%h m_valid=%b",
               phase_code_o, active_increment_o, m_valid);
      total_err++;
    end else
      $display("  mid-stream reset               PASS (phase/increment cleared, pipe empty)");
  endtask

  initial begin
    total_err = 0; err_assert = 0;
    $display("");
    $display("==== CFO_CORRECTOR_NCO : bit-true replay vs frozen oracle ====");
    run_vec("frame_000.mem", 18687, 0, "frame_000 cfo=-49990");
    run_vec("frame_001.mem", 18663, 0, "frame_001 cfo=-24995");
    run_vec("frame_002.mem", 18681, 0, "frame_002 cfo=0 (pass-through)");
    run_vec("frame_003.mem", 18673, 0, "frame_003 cfo=+24995");
    run_vec("frame_004.mem", 18676, 0, "frame_004 cfo=+49990");
    run_vec("frame_005.mem", 18686, 0, "frame_005 cfo=+37507.5");
    $display("");
    $display("==== continuous control events / edge cases ====");
    run_vec("continuous.mem", 8000, 0, "continuous A-G events");
    run_vec("edge.mem",        117, 0, "edge/saturation");
    run_vec("wrap.mem",       4000, 0, "phase wraparound");
    $display("");
    $display("==== randomized ready/valid stalls ====");
    run_vec("continuous.mem", 8000, 1, "continuous src-stall");
    run_vec("continuous.mem", 8000, 2, "continuous sink-stall");
    run_vec("continuous.mem", 8000, 3, "continuous both+long");
    run_vec("frame_005.mem", 18686, 3, "frame_005 both+long");
    run_vec("edge.mem",        117, 3, "edge both+long");
    $display("");
    $display("==== state isolation ====");
    marker_test();
    reset_test();
    $display("");
    if (total_err == 0 && err_assert == 0)
      $display("CFO_NCO_RESULT: PASS  (bit-exact vs frozen oracle, all tests)");
    else
      $display("CFO_NCO_RESULT: FAIL  (errors=%0d asserts=%0d)", total_err, err_assert);
    $display("");
    $finish;
  end

  initial begin
    #900000000;
    $display("CFO_NCO_RESULT: FAIL (timeout) out_chk=%0d", out_chk);
    $finish;
  end
endmodule
