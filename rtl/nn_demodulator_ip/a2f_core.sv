// a2f_core.sv  (A2 folded_v7 Track A)
// The folded_v2 macro-pipeline and transaction contract are unchanged.  The
// recurrent and pipelined LN/FC stages overlap; downstream waiting is explicit
// and measured so an increased LN/FC latency cannot silently drop work.
`ifndef A2F_CORE_SV
`define A2F_CORE_SV
module a2f_core (
    input  logic               clk,
    input  logic               rst_n,
    input  logic               in_valid,
    output logic               in_ready,
    input  logic               frame_start,
    input  logic signed [11:0] x [0:47],
    output logic               rec_v,
    output logic               out_valid,
    output logic        [1:0]  decision,
    output logic [31:0]        cnt_in,
    output logic [31:0]        cnt_dec,
    output logic [31:0]        cnt_downstream_stall
);
  logic signed [15:0] bias [0:59], gamma [0:19], beta [0:19];
  logic signed [11:0] fc_weight [0:3][0:19], h0 [0:19];
  logic signed [31:0] fc_bias [0:3];
  logic signed [15:0] c0 [0:19];
  a2f_model_mem u_model (
      .b(bias),.ln_gamma(gamma),.ln_beta(beta),.fcW(fc_weight),
      .fcb(fc_bias),.h0(h0),.c0(c0));

  logic rec_start, rec_busy, rec_done;
  logic frame_start_latched;
  logic signed [11:0] x_latched [0:47];
  logic signed [25:0] recurrent_accW [0:59];
  logic signed [24:0] recurrent_accR [0:59];
  logic signed [15:0] recurrent_pre [0:59];
  logic signed [11:0] recurrent_i [0:19], recurrent_g [0:19];
  logic signed [11:0] recurrent_o [0:19], recurrent_h [0:19];
  logic signed [11:0] recurrent_tanh_c [0:19];
  logic [11:0] recurrent_f [0:19];
  logic signed [15:0] recurrent_c [0:19];
  a2f_recurrent u_rec (
      .clk(clk),.rst_n(rst_n),.start(rec_start),
      .frame_start(frame_start_latched),.x(x_latched),
      .b_bias(bias),.h0(h0),.c0(c0),.busy(rec_busy),.step_done(rec_done),
      .accW(recurrent_accW),.accR(recurrent_accR),.pre(recurrent_pre),
      .i_out(recurrent_i),.g_out(recurrent_g),.o_out(recurrent_o),
      .f_out(recurrent_f),.c_out(recurrent_c),.h_out(recurrent_h),
      .tanh_c_out(recurrent_tanh_c));

  logic lnfc_start, lnfc_busy, lnfc_done;
  logic signed [15:0] layernorm_output [0:19];
  logic signed [29:0] fc_logits [0:3];
  logic [1:0] decision_internal;
  a2f_ln_fc u_lnfc (
      .clk(clk),.rst_n(rst_n),.job_start(lnfc_start),.h_in(recurrent_h),
      .ln_gamma(gamma),.ln_beta(beta),.fcW(fc_weight),.fcb(fc_bias),
      .busy(lnfc_busy),.job_done(lnfc_done),.ln_out(layernorm_output),
      .logits(fc_logits),.decision(decision_internal));

  typedef enum logic [2:0] {ACCEPT, RECURRENT_RUN, WAIT_DOWNSTREAM,
                            HANDOFF_GAP} state_t;
  state_t state;
  assign in_ready = (state == ACCEPT);
  assign rec_v = rec_done;
  assign out_valid = lnfc_done;
  assign decision = decision_internal;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      state <= ACCEPT; rec_start <= 1'b0; lnfc_start <= 1'b0;
      frame_start_latched <= 1'b0;
      cnt_in <= '0; cnt_dec <= '0; cnt_downstream_stall <= '0;
      for (int d = 0; d < 48; d++) x_latched[d] <= '0;
    end else begin
      rec_start <= 1'b0;
      lnfc_start <= 1'b0;
      case (state)
        ACCEPT: if (in_valid) begin
          for (int d = 0; d < 48; d++) x_latched[d] <= x[d];
          frame_start_latched <= frame_start;
          rec_start <= 1'b1;
          cnt_in <= cnt_in + 32'd1;
          state <= RECURRENT_RUN;
        end

        RECURRENT_RUN: if (rec_done) begin
          if (lnfc_busy) begin
            cnt_downstream_stall <= cnt_downstream_stall + 32'd1;
            state <= WAIT_DOWNSTREAM;
          end else begin
            lnfc_start <= 1'b1;
            state <= HANDOFF_GAP;
          end
        end

        WAIT_DOWNSTREAM: begin
          if (lnfc_busy)
            cnt_downstream_stall <= cnt_downstream_stall + 32'd1;
          else begin
            lnfc_start <= 1'b1;
            state <= HANDOFF_GAP;
          end
        end

        HANDOFF_GAP: state <= ACCEPT;
        default: state <= ACCEPT;
      endcase
      if (lnfc_done) cnt_dec <= cnt_dec + 32'd1;
    end
  end
endmodule
`endif
