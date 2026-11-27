// folded_v8 V8-LN controlled LayerNorm timing-register study.
//
// Frozen arithmetic is unchanged.  Center and normalize operands are
// prefetched into explicitly aligned registers while the prior channel is
// processed.  The gamma multiply is registered only after the frozen rshr(14)
// boundary.  That additional pipeline beat is offset by presenting job_done
// during the already-registered decision's EMIT cycle instead of one edge
// later.  Thus no arithmetic is moved across a register and no LN job-service
// cycle is added.
`ifndef A2F_LN_FC_SV
`define A2F_LN_FC_SV
module a2f_ln_fc (
    input  logic               clk,
    input  logic               rst_n,
    input  logic               job_start,
    input  logic signed [11:0] h_in     [0:19],
    input  logic signed [15:0] ln_gamma [0:19],
    input  logic signed [15:0] ln_beta  [0:19],
    input  logic signed [11:0] fcW      [0:3][0:19],
    input  logic signed [31:0] fcb      [0:3],
    output logic               busy,
    output logic               job_done,
    output logic signed [15:0] ln_out   [0:19],
    output logic signed [29:0] logits   [0:3],
    output logic        [1:0]  decision
);
  import a2f_math_pkg::*;

  typedef enum logic [3:0] {
    IDLE, MEAN_SUM, MEAN_DIV_START, MEAN_DIV_WAIT,
    CENTER_VARIANCE, VARIANCE_FLUSH, VAR_DIV_START, VAR_DIV_WAIT,
    SQRT_START, SQRT_WAIT, RECIP_START, RECIP_WAIT,
    NORMALIZE_FC, FORM_LOGITS, ARGMAX, EMIT
  } state_t;
  state_t state;

  logic signed [11:0] h_latched [0:19];
  logic signed [12:0] centered [0:19];
  logic signed [11:0] mean_reg;
  logic [30:0] variance_sum;
  logic [29:0] variance_reg;
  logic [19:0] sigma_reg;
  logic [21:0] inverse_sigma;
  logic [4:0] channel_index;
  logic signed [29:0] fc_accumulator [0:3];

  logic signed [12:0] sum2 [0:9];
  logic signed [13:0] sum4 [0:4];
  logic signed [14:0] sum8_a, sum8_b;
  logic signed [15:0] sum16;
  logic signed [16:0] sum20;
  logic signed [16:0] sum_h_reg;
  always_comb begin
    for (int p = 0; p < 10; p++)
      sum2[p] = $signed({h_latched[2*p][11],h_latched[2*p]})
                + $signed({h_latched[2*p+1][11],h_latched[2*p+1]});
    for (int p = 0; p < 5; p++) begin
      if (p < 4)
        sum4[p] = $signed({sum2[2*p][12],sum2[2*p]})
                  + $signed({sum2[2*p+1][12],sum2[2*p+1]});
      else
        sum4[p] = $signed({sum2[8][12],sum2[8]})
                  + $signed({sum2[9][12],sum2[9]});
    end
    sum8_a = $signed({sum4[0][13],sum4[0]})
             + $signed({sum4[1][13],sum4[1]});
    sum8_b = $signed({sum4[2][13],sum4[2]})
             + $signed({sum4[3][13],sum4[3]});
    sum16 = $signed({sum8_a[14],sum8_a})
            + $signed({sum8_b[14],sum8_b});
    sum20 = $signed({sum16[15],sum16})
            + $signed({{3{sum4[4][13]}},sum4[4]});
  end

  logic div20_start, div20_signed_mode, div20_busy, div20_done;
  logic signed [29:0] div20_quotient;
  assign div20_start = (state == MEAN_DIV_START) || (state == VAR_DIV_START);
  assign div20_signed_mode = (state == MEAN_DIV_START);
  a2f_div20_exact u_div20 (
      .clk(clk), .rst_n(rst_n), .start(div20_start),
      .signed_mode(div20_signed_mode), .signed_n(sum_h_reg),
      .unsigned_n(variance_sum), .busy(div20_busy), .done(div20_done),
      .quotient(div20_quotient));

  // Center operand prefetch.  Channel 0 is primed on the exact mean-divide
  // completion edge; subsequent centers are formed while the previous center
  // is squared.  This replaces index->mux->subtract->multiply with two
  // registered intervals without adding a CENTER_VARIANCE cycle.
  logic signed [12:0] centered_prefetch;
  (* keep = "true", dont_touch = "true" *)
  logic signed [12:0] centered_operand_reg;
  logic [4:0] centered_operand_index;
  logic centered_operand_valid;
  always_comb begin
    centered_prefetch = $signed({h_latched[channel_index][11],
                                  h_latched[channel_index]})
                         - $signed({mean_reg[11],mean_reg});
  end

  logic signed [25:0] centered_square_signed;
  logic [24:0] centered_square;
  (* keep = "true", dont_touch = "true" *)
  logic [24:0] centered_square_reg;
  logic variance_square_valid;
  always_comb begin
    centered_square_signed = centered_operand_reg * centered_operand_reg;
    centered_square = centered_square_signed[24:0];
  end

  logic sqrt_start, sqrt_busy, sqrt_done;
  logic [30:0] sqrt_value;
  logic [19:0] sqrt_root;
  assign sqrt_start = (state == SQRT_START);
  assign sqrt_value = {1'b0,variance_reg} + 31'd42;
  a2f_seq_isqrt u_sqrt (
      .clk(clk),.rst_n(rst_n),.start(sqrt_start),.value(sqrt_value),
      .busy(sqrt_busy),.done(sqrt_done),.root(sqrt_root));

  logic reciprocal_start, reciprocal_busy, reciprocal_done;
  logic [23:0] reciprocal_numerator, reciprocal_denominator;
  logic [23:0] reciprocal_quotient;
  assign reciprocal_start = (state == RECIP_START);
  assign reciprocal_numerator = 24'd8388608 + {4'd0,sigma_reg[19:1]};
  assign reciprocal_denominator = {4'd0,sigma_reg};
  a2f_seq_udiv #(.WIDTH(24)) u_reciprocal (
      .clk(clk),.rst_n(rst_n),.start(reciprocal_start),
      .numerator(reciprocal_numerator),.denominator(reciprocal_denominator),
      .busy(reciprocal_busy),.done(reciprocal_done),
      .quotient(reciprocal_quotient));

  // Normalize operand prefetch.  Channel 0 is primed on reciprocal_done;
  // every NORMALIZE_FC beat consumes one registered operand and primes the
  // next.  normalize_issuing remains the contractual 20-beat issue marker.
  logic normalize_issuing;
  logic [4:0] normalize_issue_index;
  logic signed [12:0] centered_n_operand_reg;
  logic signed [22:0] inverse_sigma_n_operand_reg;
  logic signed [15:0] gamma_operand_reg, beta_operand_reg;
  logic [4:0] normalize_operand_index;
  logic normalize_operand_valid;
  assign normalize_issuing = normalize_operand_valid;

  logic signed [35:0] normalize_product;
  logic signed [25:0] normalize_shifted;
  logic signed [19:0] normalized_value;
  logic n_stage_valid;
  logic [4:0] n_stage_index;
  (* keep = "true", dont_touch = "true" *)
  logic signed [19:0] normalized_reg;
  logic signed [15:0] gamma_n_reg;
  logic signed [15:0] beta_n_reg;
  always_comb begin
    normalize_product = centered_n_operand_reg
                        * inverse_sigma_n_operand_reg;
    normalize_shifted = rshr_s36_11(normalize_product);
    normalized_value = sat_s20_from_s26(normalize_shifted);
  end

  // Stage G1 ends at the frozen gamma-product rshr(14) boundary.
  logic signed [35:0] gamma_product;
  logic signed [22:0] gamma_shifted;
  logic gamma_round_valid;
  logic [4:0] gamma_round_index;
  (* keep = "true", dont_touch = "true" *)
  logic signed [22:0] gamma_shifted_reg;
  logic signed [15:0] beta_g_reg;
  always_comb begin
    gamma_product = normalized_reg * gamma_n_reg;
    gamma_shifted = rshr_s36_14(gamma_product);
  end

  // Stage G2 performs the unchanged beta addition and exact s16 saturation.
  logic signed [23:0] ln_sum;
  logic signed [15:0] ln_value;
  logic g_stage_valid;
  logic [4:0] g_stage_index;
  (* keep = "true", dont_touch = "true" *)
  logic signed [15:0] ln_reg;
  always_comb begin
    ln_sum = $signed({gamma_shifted_reg[22],gamma_shifted_reg})
             + $signed({{8{beta_g_reg[15]}},beta_g_reg});
    ln_value = sat_s16_from_s24(ln_sum);
  end

  logic signed [27:0] fc_product [0:3];
  always_comb begin
    for (int cls = 0; cls < 4; cls++)
      fc_product[cls] = fcW[cls][g_stage_index] * ln_reg;
  end

  logic signed [32:0] logit_raw [0:3];
  logic signed [29:0] logit_comb [0:3];
  (* keep = "true", dont_touch = "true" *)
  logic signed [29:0] logit_reg [0:3];
  logic [1:0] argmax_tree_comb;
  logic logit_reg_valid, decision_reg_valid;
  always_comb begin
    for (int cls = 0; cls < 4; cls++) begin
      logit_raw[cls] = $signed({{3{fc_accumulator[cls][29]}},
                                fc_accumulator[cls]})
                       + $signed({fcb[cls][31],fcb[cls]});
      logit_comb[cls] = sat_s30_from_s33(logit_raw[cls]);
    end
  end

  a2f_argmax4_exact u_argmax (
      .logit(logit_reg), .winner(argmax_tree_comb));

  assign logit_reg_valid = (state == ARGMAX);
  assign decision_reg_valid = (state == EMIT);
  always_comb begin
    for (int cls = 0; cls < 4; cls++) logits[cls] = logit_reg[cls];
  end

  logic busy_reg;
  assign busy = busy_reg;
  // During EMIT, decision is already a complete registered value.  Presenting
  // valid in this cycle removes the otherwise redundant extra done edge.
  assign job_done = (state == EMIT);

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      state <= IDLE; busy_reg <= 1'b0;
      mean_reg <= '0; sum_h_reg <= '0; variance_sum <= '0;
      centered_operand_reg <= '0; centered_operand_index <= '0;
      centered_operand_valid <= 1'b0;
      centered_square_reg <= '0; variance_square_valid <= 1'b0;
      variance_reg <= '0; sigma_reg <= 20'd1; inverse_sigma <= '0;
      channel_index <= '0; decision <= '0;
      normalize_issue_index <= '0; normalize_operand_index <= '0;
      normalize_operand_valid <= 1'b0;
      centered_n_operand_reg <= '0; inverse_sigma_n_operand_reg <= '0;
      gamma_operand_reg <= '0; beta_operand_reg <= '0;
      n_stage_valid <= 1'b0; n_stage_index <= '0; normalized_reg <= '0;
      gamma_n_reg <= '0; beta_n_reg <= '0;
      gamma_round_valid <= 1'b0; gamma_round_index <= '0;
      gamma_shifted_reg <= '0; beta_g_reg <= '0;
      g_stage_valid <= 1'b0; g_stage_index <= '0; ln_reg <= '0;
      for (int k = 0; k < 20; k++) begin
        h_latched[k] <= '0; centered[k] <= '0; ln_out[k] <= '0;
      end
      for (int cls = 0; cls < 4; cls++) begin
        fc_accumulator[cls] <= '0; logit_reg[cls] <= '0;
      end
    end else begin
      case (state)
        IDLE: if (job_start) begin
          for (int k = 0; k < 20; k++) h_latched[k] <= h_in[k];
          busy_reg <= 1'b1;
          state <= MEAN_SUM;
        end

        MEAN_SUM: begin
          sum_h_reg <= sum20;
          state <= MEAN_DIV_START;
        end
        MEAN_DIV_START: state <= MEAN_DIV_WAIT;
        MEAN_DIV_WAIT: if (div20_done) begin
          mean_reg <= div20_quotient[11:0];
          variance_sum <= '0;
          variance_square_valid <= 1'b0;
          centered_operand_reg <=
              $signed({h_latched[0][11],h_latched[0]})
              - $signed({div20_quotient[11],div20_quotient[11:0]});
          centered_operand_index <= 5'd0;
          centered_operand_valid <= 1'b1;
          channel_index <= 5'd1;
          state <= CENTER_VARIANCE;
        end

        CENTER_VARIANCE: begin
          if (centered_operand_valid) begin
            centered[centered_operand_index] <= centered_operand_reg;
            centered_square_reg <= centered_square;
            variance_square_valid <= 1'b1;
            if (centered_operand_index == 5'd19) begin
              centered_operand_valid <= 1'b0;
              state <= VARIANCE_FLUSH;
            end else begin
              centered_operand_reg <= centered_prefetch;
              centered_operand_index <= channel_index;
              if (channel_index < 5'd19)
                channel_index <= channel_index + 5'd1;
            end
          end
          if (variance_square_valid)
            variance_sum <= variance_sum + {{6{1'b0}},centered_square_reg};
        end
        VARIANCE_FLUSH: begin
          variance_sum <= variance_sum + {{6{1'b0}},centered_square_reg};
          variance_square_valid <= 1'b0;
          state <= VAR_DIV_START;
        end
        VAR_DIV_START: state <= VAR_DIV_WAIT;
        VAR_DIV_WAIT: if (div20_done) begin
          variance_reg <= div20_quotient[29:0];
          state <= SQRT_START;
        end

        SQRT_START: state <= SQRT_WAIT;
        SQRT_WAIT: if (sqrt_done) begin
          if (sqrt_root == 0) sigma_reg <= 20'd1;
          else                sigma_reg <= sqrt_root;
          state <= RECIP_START;
        end

        RECIP_START: state <= RECIP_WAIT;
        RECIP_WAIT: if (reciprocal_done) begin
          inverse_sigma <= reciprocal_quotient[21:0];
          centered_n_operand_reg <= centered[0];
          inverse_sigma_n_operand_reg <=
              $signed({1'b0,reciprocal_quotient[21:0]});
          gamma_operand_reg <= ln_gamma[0];
          beta_operand_reg <= ln_beta[0];
          normalize_operand_index <= 5'd0;
          normalize_issue_index <= 5'd1;
          normalize_operand_valid <= 1'b1;
          n_stage_valid <= 1'b0;
          gamma_round_valid <= 1'b0;
          g_stage_valid <= 1'b0;
          for (int cls = 0; cls < 4; cls++) fc_accumulator[cls] <= '0;
          state <= NORMALIZE_FC;
        end

        NORMALIZE_FC: begin
          n_stage_valid <= normalize_operand_valid;
          if (normalize_operand_valid) begin
            normalized_reg <= normalized_value;
            n_stage_index <= normalize_operand_index;
            gamma_n_reg <= gamma_operand_reg;
            beta_n_reg <= beta_operand_reg;
            if (normalize_operand_index == 5'd19) begin
              normalize_operand_valid <= 1'b0;
            end else begin
              centered_n_operand_reg <= centered[normalize_issue_index];
              gamma_operand_reg <= ln_gamma[normalize_issue_index];
              beta_operand_reg <= ln_beta[normalize_issue_index];
              normalize_operand_index <= normalize_issue_index;
              if (normalize_issue_index < 5'd19)
                normalize_issue_index <= normalize_issue_index + 5'd1;
            end
          end

          gamma_round_valid <= n_stage_valid;
          if (n_stage_valid) begin
            gamma_shifted_reg <= gamma_shifted;
            beta_g_reg <= beta_n_reg;
            gamma_round_index <= n_stage_index;
          end

          g_stage_valid <= gamma_round_valid;
          if (gamma_round_valid) begin
            ln_reg <= ln_value;
            g_stage_index <= gamma_round_index;
            ln_out[gamma_round_index] <= ln_value;
          end

          if (g_stage_valid) begin
            for (int cls = 0; cls < 4; cls++)
              fc_accumulator[cls] <= fc_accumulator[cls]
                  + {{2{fc_product[cls][27]}},fc_product[cls]};
            if (g_stage_index == 5'd19)
              state <= FORM_LOGITS;
          end
        end

        FORM_LOGITS: begin
          for (int cls = 0; cls < 4; cls++)
            logit_reg[cls] <= logit_comb[cls];
          state <= ARGMAX;
        end
        ARGMAX: begin
          decision <= argmax_tree_comb;
          busy_reg <= 1'b0;
          state <= EMIT;
        end
        EMIT: begin
          if (job_start) begin
            for (int k = 0; k < 20; k++) h_latched[k] <= h_in[k];
            busy_reg <= 1'b1;
            state <= MEAN_SUM;
          end else begin
            state <= IDLE;
          end
        end
        default: state <= IDLE;
      endcase
    end
  end
endmodule
`endif
