// folded_v8 V8-TANH controlled cell-tanh interpolation scheduling study.
// The exact interpolation product is registered before the frozen rshr(5)
// and node-add boundary.  The added datapath stage is offset by committing
// step_done on the final registered hidden-state edge, removing the redundant
// folded_v7 FINISH state without changing any arithmetic or external ordering.
`ifndef A2F_RECURRENT_SV
`define A2F_RECURRENT_SV

module a2f_recurrent (
    input  logic               clk,
    input  logic               rst_n,
    input  logic               start,
    input  logic               frame_start,
    input  logic signed [11:0] x        [0:47],
    input  logic signed [15:0] b_bias   [0:59],
    input  logic signed [11:0] h0       [0:19],
    input  logic signed [15:0] c0       [0:19],
    output logic               busy,
    output logic               step_done,
    output logic signed [25:0] accW  [0:59],
    output logic signed [24:0] accR  [0:59],
    output logic signed [15:0] pre   [0:59],
    output logic signed [11:0] i_out [0:19],
    output logic signed [11:0] g_out [0:19],
    output logic signed [11:0] o_out [0:19],
    output logic        [11:0] f_out [0:19],
    output logic signed [15:0] c_out [0:19],
    output logic signed [11:0] h_out [0:19],
    output logic signed [11:0] tanh_c_out [0:19]
);
  import a2f_math_pkg::*;

  logic signed [11:0] h_state [0:19];
  logic signed [15:0] c_state [0:19];
  logic signed [11:0] x_latched [0:47];
  logic signed [11:0] h_previous [0:19];
  logic signed [15:0] c_previous [0:19];

  logic mvm_start, mvm_busy, mvm_done;
  logic signed [15:0] mvm_pre [0:59];
  (* keep = "true", dont_touch = "true" *)
  logic signed [15:0] pre_reg [0:59];
  a2f_mvm_engine u_mvm (
      .clk(clk), .rst_n(rst_n), .start(mvm_start),
      .x(x_latched), .h_prev(h_previous), .b_bias(b_bias),
      .busy(mvm_busy), .done(mvm_done),
      .accW(accW), .accR(accR), .pre(mvm_pre));

  always_comb
    for (int row = 0; row < 60; row++) pre[row] = pre_reg[row];

  logic [9:0] sig_i_addr, sig_o_addr, tanh_g_addr, tanh_c_addr;
  logic [23:0] sig_i_pair, sig_o_pair, tanh_g_pair, tanh_c_pair;
  logic [5:0] rem_i_issue, rem_g_issue, rem_o_issue;
  logic [4:0] rem_c_issue;

  a2f_activation_rom u_activation_rom (
      .clk(clk),
      .sig_addr_a(sig_i_addr), .sig_addr_b(sig_o_addr),
      .tanh_addr_a(tanh_g_addr), .tanh_addr_b(tanh_c_addr),
      .sig_pair_a(sig_i_pair), .sig_pair_b(sig_o_pair),
      .tanh_pair_a(tanh_g_pair), .tanh_pair_b(tanh_c_pair));

  typedef enum logic [1:0] {IDLE, MVM_RUN, GATE_RUN, FINISH} state_t;
  state_t state;
  logic [5:0] gate_index;
  logic gate_issue;

  always_comb begin
    sig_i_addr = interp_pre_addr(pre[gate_index]);
    tanh_g_addr = interp_pre_addr(pre[20+gate_index]);
    sig_o_addr = interp_pre_addr(pre[40+gate_index]);
    rem_i_issue = interp_pre_rem(pre[gate_index]);
    rem_g_issue = interp_pre_rem(pre[20+gate_index]);
    rem_o_issue = interp_pre_rem(pre[40+gate_index]);
  end

  logic [5:0] index_addr;
  logic [5:0] rem_i_addr, rem_g_addr, rem_o_addr;
  logic valid_addr;

  // Exact interpolation product boundary.  Node/delta multiplication is
  // completed and registered before the unchanged rshr(6)+node addition.
  logic signed [11:0] interp_n0_i, interp_n0_g, interp_n0_o;
  logic signed [12:0] interp_delta_i, interp_delta_g, interp_delta_o;
  logic signed [6:0]  interp_rem_i, interp_rem_g, interp_rem_o;
  logic signed [19:0] interp_product_i, interp_product_g, interp_product_o;
  logic signed [11:0] interp_n0_i_reg, interp_n0_g_reg, interp_n0_o_reg;
  (* keep = "true", dont_touch = "true" *)
  logic signed [19:0] interp_product_i_reg, interp_product_g_reg,
                      interp_product_o_reg;
  logic signed [14:0] interp_fraction_i, interp_fraction_g,
                      interp_fraction_o;
  logic signed [15:0] interp_result_i, interp_result_g, interp_result_o;
  logic [5:0] index_interp;
  logic valid_interp;
  (* keep = "true", dont_touch = "true" *)
  logic signed [11:0] i_gate, g_gate, o_gate;
  logic [5:0] index_gate;
  logic valid_gate;
  logic signed [11:0] i_from_pair, g_from_pair, o_from_pair;
  always_comb begin
    interp_n0_i = $signed(sig_i_pair[11:0]);
    interp_n0_g = $signed(tanh_g_pair[11:0]);
    interp_n0_o = $signed(sig_o_pair[11:0]);
    interp_delta_i = $signed({sig_i_pair[23],sig_i_pair[23:12]})
                     - $signed({sig_i_pair[11],sig_i_pair[11:0]});
    interp_delta_g = $signed({tanh_g_pair[23],tanh_g_pair[23:12]})
                     - $signed({tanh_g_pair[11],tanh_g_pair[11:0]});
    interp_delta_o = $signed({sig_o_pair[23],sig_o_pair[23:12]})
                     - $signed({sig_o_pair[11],sig_o_pair[11:0]});
    interp_rem_i = $signed({1'b0,rem_i_addr});
    interp_rem_g = $signed({1'b0,rem_g_addr});
    interp_rem_o = $signed({1'b0,rem_o_addr});
    interp_product_i = interp_rem_i * interp_delta_i;
    interp_product_g = interp_rem_g * interp_delta_g;
    interp_product_o = interp_rem_o * interp_delta_o;

    interp_fraction_i = rshr_s20_6(interp_product_i_reg);
    interp_fraction_g = rshr_s20_6(interp_product_g_reg);
    interp_fraction_o = rshr_s20_6(interp_product_o_reg);
    interp_result_i = $signed({{4{interp_n0_i_reg[11]}},interp_n0_i_reg})
                      + $signed({interp_fraction_i[14],interp_fraction_i});
    interp_result_g = $signed({{4{interp_n0_g_reg[11]}},interp_n0_g_reg})
                      + $signed({interp_fraction_g[14],interp_fraction_g});
    interp_result_o = $signed({{4{interp_n0_o_reg[11]}},interp_n0_o_reg})
                      + $signed({interp_fraction_o[14],interp_fraction_o});
    i_from_pair = interp_result_i[11:0];
    g_from_pair = interp_result_g[11:0];
    o_from_pair = interp_result_o[11:0];
  end

  logic [11:0] forget_comb;
  logic signed [12:0] forget_signed;
  logic signed [28:0] forget_cell_product;
  logic signed [23:0] input_gate_product;
  logic signed [18:0] forget_cell_shifted;
  logic signed [13:0] input_gate_shifted;
  (* keep = "true", dont_touch = "true" *)
  logic signed [18:0] forget_term_reg;
  (* keep = "true", dont_touch = "true" *)
  logic signed [13:0] input_term_reg;
  logic signed [11:0] output_gate_term_reg;
  logic [5:0] index_term;
  logic valid_term;
  logic signed [19:0] cell_sum;
  logic signed [16:0] cell_s17;
  logic signed [15:0] cell_comb;
  always_comb begin
    forget_comb = 12'd2048 - i_gate;
    forget_signed = $signed({1'b0, forget_comb});
    forget_cell_product = forget_signed * c_previous[index_gate];
    input_gate_product = i_gate * g_gate;
    forget_cell_shifted = rshr_s29_11(forget_cell_product);
    input_gate_shifted = rshr_s24_11(input_gate_product);
    cell_sum = $signed({forget_term_reg[18], forget_term_reg})
             + $signed({{6{input_term_reg[13]}}, input_term_reg});
    cell_s17 = sat_s17_from_s20(cell_sum);
    cell_comb = sat_s16_from_s17(cell_s17);
  end

  // Frozen Stage-C boundary.  c_pipe_reg is captured one stage after the
  // independently rounded term registers, only after their exact s20 sum,
  // s17 saturation, and final s16 saturation have all completed.
  (* keep = "true", dont_touch = "true" *)
  logic signed [15:0] c_pipe_reg;
  logic signed [11:0] output_gate_c_reg;
  logic [5:0] index_c;
  logic valid_c;

  // Stage TA is purely address/remainder formation from the registered exact
  // cell integer.  The synchronous activation ROM samples tanh_c_addr on the
  // same valid_c clock edge used to advance the aligned metadata below.
  always_comb begin
    tanh_c_addr = interp_cell_addr(c_pipe_reg);
    rem_c_issue = interp_cell_rem(c_pipe_reg);
  end

  logic signed [11:0] output_gate_addr;
  logic [5:0] index_cell_addr;
  logic [4:0] rem_c_pipe;
  logic valid_cell_addr;

  // Stage TP: register the exact node/remainder interpolation product.  This
  // is the same physical arithmetic boundary already used by the gate
  // interpolation pipeline; no rounding has yet occurred.
  logic signed [11:0] interp_cell_n0;
  logic signed [12:0] interp_cell_delta;
  logic signed [6:0] interp_cell_rem_signed;
  logic signed [19:0] interp_cell_product;
  (* keep = "true", dont_touch = "true" *)
  logic signed [11:0] interp_cell_n0_reg;
  (* keep = "true", dont_touch = "true" *)
  logic signed [19:0] interp_cell_product_reg;
  logic signed [11:0] output_gate_pipe;
  logic [5:0] index_cell;
  logic valid_cell;

  // Frozen TC boundary: exact rshr(5)+node interpolation is completed before
  // tanh_c_reg, exactly as in folded_v7.
  logic signed [15:0] interp_cell_fraction;
  logic signed [16:0] interp_cell_result;
  logic signed [11:0] tanh_cell_value;
  (* keep = "true", dont_touch = "true" *)
  logic signed [11:0] tanh_c_reg;
  (* keep = "true", dont_touch = "true" *)
  logic signed [11:0] output_gate_tanh_reg;
  logic [5:0] index_tanh;
  logic valid_tanh;
  logic signed [23:0] hidden_product;
  logic signed [13:0] hidden_shifted;
  logic signed [11:0] hidden_comb;
  always_comb begin
    interp_cell_n0 = $signed(tanh_c_pair[11:0]);
    interp_cell_delta =
        $signed({tanh_c_pair[23],tanh_c_pair[23:12]})
        - $signed({tanh_c_pair[11],tanh_c_pair[11:0]});
    interp_cell_rem_signed = $signed({2'b00,rem_c_pipe});
    interp_cell_product = interp_cell_rem_signed * interp_cell_delta;
    interp_cell_fraction = rshr_s20_5(interp_cell_product_reg);
    interp_cell_result =
        $signed({{5{interp_cell_n0_reg[11]}},interp_cell_n0_reg})
        + $signed({interp_cell_fraction[15],interp_cell_fraction});
    tanh_cell_value = interp_cell_result[11:0];
    hidden_product = output_gate_tanh_reg * tanh_c_reg;
    hidden_shifted = rshr_s24_11(hidden_product);
    hidden_comb = sat_s12_from_s14(hidden_shifted);
  end

  logic busy_reg, done_reg;
  assign busy = busy_reg;
  assign step_done = done_reg;

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      state <= IDLE; mvm_start <= 1'b0; gate_index <= '0;
      gate_issue <= 1'b0; valid_addr <= 1'b0;
      valid_interp <= 1'b0; valid_gate <= 1'b0;
      valid_term <= 1'b0; valid_c <= 1'b0;
      valid_cell_addr <= 1'b0; valid_cell <= 1'b0; valid_tanh <= 1'b0;
      busy_reg <= 1'b0; done_reg <= 1'b0;
      index_addr <= '0; index_gate <= '0; index_term <= '0; index_c <= '0;
      index_cell_addr <= '0; index_cell <= '0;
      index_tanh <= '0;
      rem_i_addr <= '0; rem_g_addr <= '0; rem_o_addr <= '0;
      interp_n0_i_reg <= '0; interp_n0_g_reg <= '0;
      interp_n0_o_reg <= '0;
      interp_product_i_reg <= '0; interp_product_g_reg <= '0;
      interp_product_o_reg <= '0; index_interp <= '0;
      rem_c_pipe <= '0;
      interp_cell_n0_reg <= '0; interp_cell_product_reg <= '0;
      i_gate <= '0; g_gate <= '0; o_gate <= '0;
      forget_term_reg <= '0; input_term_reg <= '0;
      output_gate_term_reg <= '0;
      c_pipe_reg <= '0; output_gate_c_reg <= '0;
      output_gate_addr <= '0; output_gate_pipe <= '0;
      tanh_c_reg <= '0; output_gate_tanh_reg <= '0;
      for (int k = 0; k < 20; k++) begin
        h_state[k] <= '0; c_state[k] <= '0;
        i_out[k] <= '0; g_out[k] <= '0; o_out[k] <= '0;
        f_out[k] <= '0; c_out[k] <= '0; h_out[k] <= '0;
        tanh_c_out[k] <= '0;
      end
      for (int row = 0; row < 60; row++) pre_reg[row] <= '0;
    end else begin
      mvm_start <= 1'b0;
      done_reg <= 1'b0;

      index_addr <= gate_index;
      rem_i_addr <= rem_i_issue;
      rem_g_addr <= rem_g_issue;
      rem_o_addr <= rem_o_issue;
      valid_addr <= gate_issue;

      interp_n0_i_reg <= interp_n0_i;
      interp_n0_g_reg <= interp_n0_g;
      interp_n0_o_reg <= interp_n0_o;
      interp_product_i_reg <= interp_product_i;
      interp_product_g_reg <= interp_product_g;
      interp_product_o_reg <= interp_product_o;
      index_interp <= index_addr;
      valid_interp <= valid_addr;

      i_gate <= i_from_pair;
      g_gate <= g_from_pair;
      o_gate <= o_from_pair;
      index_gate <= index_interp;
      valid_gate <= valid_interp;

      // Stage T: register each complete exact rounded term independently.
      // No sum or saturation is moved across either frozen rshr boundary.
      forget_term_reg <= forget_cell_shifted;
      input_term_reg <= input_gate_shifted;
      output_gate_term_reg <= o_gate;
      index_term <= index_gate;
      valid_term <= valid_gate;
      if (valid_gate) begin
        i_out[index_gate] <= i_gate;
        g_out[index_gate] <= g_gate;
        o_out[index_gate] <= o_gate;
        f_out[index_gate] <= forget_comb;
      end

      // Stage C: exact sign-extended term sum and frozen s17/s16 saturations,
      // followed by the existing complete-c_new register boundary.
      c_pipe_reg <= cell_comb;
      output_gate_c_reg <= output_gate_term_reg;
      index_c <= index_term;
      valid_c <= valid_term;
      if (valid_c) begin
        c_out[index_c] <= c_pipe_reg;
        c_state[index_c] <= c_pipe_reg;
      end

      // Stage TA: issue the synchronous ROM address and align metadata.
      output_gate_addr <= output_gate_c_reg;
      index_cell_addr <= index_c;
      rem_c_pipe <= rem_c_issue;
      valid_cell_addr <= valid_c;

      // Stage TP: capture the exact unrounded interpolation product.
      interp_cell_n0_reg <= interp_cell_n0;
      interp_cell_product_reg <= interp_cell_product;
      output_gate_pipe <= output_gate_addr;
      index_cell <= index_cell_addr;
      valid_cell <= valid_cell_addr;

      // Stage TC: capture only after the complete frozen LUT interpolation.
      tanh_c_reg <= tanh_cell_value;
      output_gate_tanh_reg <= output_gate_pipe;
      index_tanh <= index_cell;
      valid_tanh <= valid_cell;
      if (valid_cell)
        tanh_c_out[index_cell] <= tanh_cell_value;

      // Stage H: unchanged multiply, round-half-up, and s12 saturation.
      if (valid_tanh) begin
        h_out[index_tanh] <= hidden_comb;
        h_state[index_tanh] <= hidden_comb;
      end

      case (state)
        IDLE: if (start) begin
          busy_reg <= 1'b1;
          for (int d = 0; d < 48; d++) x_latched[d] <= x[d];
          for (int k = 0; k < 20; k++) begin
            h_previous[k] <= frame_start ? h0[k] : h_state[k];
            c_previous[k] <= frame_start ? c0[k] : c_state[k];
          end
          mvm_start <= 1'b1;
          state <= MVM_RUN;
        end

        MVM_RUN: if (mvm_done) begin
          // Register the complete exact s16 preactivation before activation
          // address/remainder generation; the ROM issue schedule starts on
          // the following cycle, so this boundary adds no gate bubble.
          for (int row = 0; row < 60; row++) pre_reg[row] <= mvm_pre[row];
          gate_index <= 6'd0;
          gate_issue <= 1'b1;
          state <= GATE_RUN;
        end

        GATE_RUN: begin
          if (gate_issue) begin
            if (gate_index == 6'd19)
              gate_issue <= 1'b0;
            else
              gate_index <= gate_index + 6'd1;
          end
          // The final hidden value is committed by the Stage-H block on this
          // same edge.  Assert step_done here rather than spending the
          // following cycle in folded_v7's arithmetic-free FINISH state.
          if (valid_tanh && index_tanh == 6'd19) begin
            done_reg <= 1'b1;
            busy_reg <= 1'b0;
            state <= IDLE;
          end
        end
        default: state <= IDLE;
      endcase
    end
  end
endmodule

`endif
