// tb_stage5_full_chain
//
//   UNCORRECTED raw s12 IQ
//     -> stage5_raw_replay_adapter   (NEW: real source samples only, one transfer/frame)
//     -> cfo_corrector_nco           (UNCHANGED rtl/frontend, Gate A)
//     -> stage5_flush_inserter       (NEW: s14->s16 + the 256-zero SRRC flush)
//     -> phase0_decimator            (UNCHANGED Stage-4 source)
//     -> srrc_ovsr32_q16             (UNCHANGED Stage-4 source)
//     -> srrc_to_agc_adapter         (UNCHANGED Stage-4 source)
//     -> causal_agc                  (UNCHANGED Stage-3 source)
//     -> d48_window_builder          (UNCHANGED Stage-2 source)
//     -> s12_f8_quantizer            (UNCHANGED Stage-2 source, IN_FRAC=25)
//     -> NN_DEMODULATOR              (frozen A2 IP)
//     -> stage1_decision_adapter     (UNCHANGED Stage-1 source)
//
// PRIMARY criterion: parity against the STAGE-5 integrated bit-true golden.  Stage-4's
// CRCs are a DIFFERENT ordering (rotate-then-quantize vs quantize-then-rotate) and are
// deliberately not required here.
`timescale 1ns/1ps
`default_nettype none

module tb_stage5_full_chain;
  localparam int NFRAME = 6;
  localparam int SRC [0:NFRAME-1] = '{18687, 18663, 18681, 18673, 18676, 18686};
  localparam int DECIM [0:NFRAME-1] = '{4736, 4730, 4735, 4733, 4733, 4736};
  localparam longint INC [0:NFRAME-1] = '{
      -64'sd111825737, -64'sd55912869, 64'sd0,
       64'sd55912869,  64'sd111825737, 64'sd83902857};
  localparam logic [31:0] EXP_NCO_CRC [0:NFRAME-1] = '{
      32'h50A59254, 32'h1B0EBD82, 32'h3A19E7EB,
      32'hE0DB7CF4, 32'h71FE2BE1, 32'h2E09BB45};
  localparam logic [31:0] EXP_SRRC_CRC [0:NFRAME-1] = '{
      32'h374F9CB9, 32'h2546816D, 32'h18388F6F,
      32'hBAE4746F, 32'h12133709, 32'h34ACB56F};
  localparam logic [31:0] EXP_AGC_CRC [0:NFRAME-1] = '{
      32'h000ADE1E, 32'hD57F2D75, 32'hFC064F3C,
      32'h912D27DB, 32'hB9B7B067, 32'h57353746};
  localparam logic [31:0] EXP_F8_CRC [0:NFRAME-1] = '{
      32'h59C0FD05, 32'h3A06CABC, 32'h24BB1745,
      32'h38C36AC7, 32'hE1DB6919, 32'h84EB7BC3};
  localparam int FLUSH     = 256;
  localparam int NSRC      = 112066;
  localparam int NNCO      = NSRC;
  localparam int NDEC      = 28403;
  localparam int NVEC      = 3060;
  localparam int NFEAT     = 146880;
  localparam int OUT_FRAC  = 25;

  logic aclk = 0, aresetn = 0;
  always #5 aclk = ~aclk;

  logic [31:0] repw [0:NSRC-1];
  logic [15:0] expn [0:2*NNCO-1];
  logic [15:0] exps [0:2*NDEC-1];
  logic [31:0] expa [0:2*NDEC-1];
  logic [15:0] expf [0:NFEAT-1];
  logic [1:0]  expd [0:NVEC-1];

  logic [31:0] dma_data; logic dma_valid, dma_last; wire dma_ready;
  logic frame_arm, acq_arm, nco_replay_reset;

  // ---- NEW: uncorrected raw replay -------------------------------------
  wire signed [11:0] r_i, r_q; wire r_valid, r_ready, r_fs, r_fe; wire fir_rst;
  wire [31:0] ad_in, ad_src, ad_arm, ad_absmax; wire ad_s12err;
  stage5_raw_replay_adapter u_rep (
    .aclk(aclk), .aresetn(aresetn), .frame_arm(frame_arm),
    .s_axis_tdata(dma_data), .s_axis_tkeep(4'hF), .s_axis_tvalid(dma_valid),
    .s_axis_tready(dma_ready), .s_axis_tlast(dma_last),
    .m_i(r_i), .m_q(r_q), .m_valid(r_valid), .m_ready(r_ready),
    .m_frame_start(r_fs), .m_frame_end(r_fe), .fir_reset(fir_rst),
    .status_in_words(ad_in), .status_source_samples(ad_src),
    .status_frames_armed(ad_arm), .status_max_abs_input(ad_absmax),
    .status_s12_range_error(ad_s12err));

  // ---- NEW: atomic 36-bit command transport ----------------------------
  logic [31:0] ctrl_lo, ctrl_hi; logic ctrl_apply;
  wire signed [35:0] cmd_inc; wire cmd_valid;
  wire signed [35:0] nco_active;
  wire [31:0] cc_cmds, cc_alo, cc_ahi, cc_ilo, cc_ihi; wire cc_pend, cc_rerr;
  stage5_cfo_command u_cmd (
    .aclk(aclk), .aresetn(aresetn),
    .ctrl_lo(ctrl_lo), .ctrl_hi(ctrl_hi), .ctrl_apply(ctrl_apply),
    .cmd_increment(cmd_inc), .cmd_valid(cmd_valid),
    .active_increment_i(nco_active),
    .status_commands(cc_cmds), .status_active_lo(cc_alo), .status_active_hi(cc_ahi),
    .status_issued_lo(cc_ilo), .status_issued_hi(cc_ihi),
    .status_pending_valid(cc_pend), .status_range_error(cc_rerr));

  // ---- UNCHANGED qualified CFO corrector -------------------------------
  // The frame-local replay reset is a SEPARATE control bit from frame_arm: ADR-003 6
  // forbids FRAME_START from touching NCO state, so the two must not share a wire.
  wire nco_rst_n = aresetn & ~nco_replay_reset;
  wire signed [13:0] n_i, n_q; wire n_valid, n_ready, n_fs, n_fe;
  wire [35:0] nco_phase;
  cfo_corrector_nco u_nco (
    .clk(aclk), .rst_n(nco_rst_n),
    .cmd_increment(cmd_inc), .cmd_valid(cmd_valid),
    .s_valid(r_valid), .s_ready(r_ready), .s_i(r_i), .s_q(r_q),
    .s_frame_start(r_fs), .s_frame_end(r_fe),
    .m_valid(n_valid), .m_ready(n_ready), .m_i(n_i), .m_q(n_q),
    .m_frame_start(n_fs), .m_frame_end(n_fe),
    .phase_code_o(nco_phase), .active_increment_o(nco_active));

  wire [31:0] ncrc, nwords, nmax;
  stage5_nco_signature u_nsig (
    .aclk(aclk), .aresetn(aresetn),
    .mon_fire(n_valid & n_ready), .mon_i(n_i), .mon_q(n_q),
    .mon_frame_start(n_fs),
    .status_crc32(ncrc), .status_words(nwords), .status_max_abs(nmax));

  // ---- NEW: post-NCO flush inserter + s14->s16 -------------------------
  wire [15:0] a_i, a_q; wire a_valid, a_ready, a_flush, a_fs;
  wire [31:0] fi_nco, fi_flush, fi_total, fi_burst; wire fi_rerr, fi_operr;
  stage5_flush_inserter u_fl (
    .aclk(aclk), .aresetn(aresetn),
    .s_i(n_i), .s_q(n_q), .s_valid(n_valid), .s_ready(n_ready),
    .s_frame_start(n_fs), .s_frame_end(n_fe),
    .m_iq_i(a_i), .m_iq_q(a_q), .m_valid(a_valid), .m_ready(a_ready),
    .m_flush(a_flush), .m_frame_start(a_fs),
    .status_nco_outputs(fi_nco), .status_flush_samples(fi_flush),
    .status_total_outputs(fi_total), .status_flush_bursts(fi_burst),
    .status_range_error(fi_rerr), .status_overlap_error(fi_operr));

  // ---- UNCHANGED Stage-4 decimator + SRRC + adapter --------------------
  wire [15:0] p_i, p_q; wire p_valid, p_anchor, p_flush, p_ready;
  wire [31:0] dc_samp, dc_anchor, dc_src, dc_flush; wire dc_phase_err;
  phase0_decimator u_dec (
    .aclk(aclk), .aresetn(aresetn), .fir_reset(fir_rst),
    .s_iq_i(a_i), .s_iq_q(a_q), .s_valid(a_valid), .s_ready(a_ready), .s_flush(a_flush),
    .m_iq_i(p_i), .m_iq_q(p_q), .m_valid(p_valid), .m_ready(p_ready),
    .m_anchor(p_anchor), .m_flush(p_flush),
    .status_samples(dc_samp), .status_anchors(dc_anchor),
    .status_source_samples(dc_src), .status_flush_samples(dc_flush),
    .status_phase_error(dc_phase_err));

  wire signed [15:0] y_i, y_q; wire y_valid, y_ready, y_fs;
  wire [31:0] f_out, f_ovf, f_sat; wire f_overrun, f_ooverflow;
  srrc_ovsr32_q16 #(.COEF_FILE("srrc_q16_lane_rom.mem")) u_srrc (
    .aclk(aclk), .aresetn(aresetn), .fir_reset(fir_rst),
    .s_iq_i(p_i), .s_iq_q(p_q), .s_valid(p_valid), .s_ready(p_ready),
    .s_anchor(p_anchor),
    .m_iq_i(y_i), .m_iq_q(y_q), .m_valid(y_valid), .m_ready(y_ready),
    .m_frame_start(y_fs),
    .status_fir_outputs(f_out), .status_acc_overflow(f_ovf),
    .status_out_saturation(f_sat), .status_engine_overrun(f_overrun),
    .status_out_overflow(f_ooverflow));

  wire [31:0] sig_crc, sig_words;
  stage4_srrc_signature u_ssig (
    .aclk(aclk), .aresetn(aresetn),
    .mon_fire(y_valid & y_ready), .mon_i(y_i), .mon_q(y_q),
    .mon_frame_start(y_fs), .status_crc32(sig_crc), .status_words(sig_words));

  wire signed [31:0] g_i, g_q; wire g_valid, g_ready, g_fs;
  wire [31:0] ga_out, ga_ovf, ga_absmax;
  srrc_to_agc_adapter u_adp (
    .aclk(aclk), .aresetn(aresetn),
    .s_iq_i(y_i), .s_iq_q(y_q), .s_valid(y_valid), .s_ready(y_ready),
    .s_frame_start(y_fs), .m_frame_start(g_fs),
    .m_iq_i(g_i), .m_iq_q(g_q), .m_valid(g_valid), .m_ready(g_ready),
    .status_out_samples(ga_out), .status_overflow_count(ga_ovf),
    .status_max_abs_word(ga_absmax));

  // ---- UNCHANGED Stage-3 AGC -------------------------------------------
  wire signed [31:0] z_i, z_q; wire z_valid, z_fs, z_ready;
  wire [31:0] c_in, c_out, c_acq, c_upd, c_clamp, c_sat, pmin, pmax, umin, umax;
  wire f_e, f_sp, f_r, f_sh, f_st, f_al;
  wire gmon_fire, gmon_fs; wire [31:0] gmon_i, gmon_q;
  causal_agc #(.ROM_FILE("agc_rsqrt_rom.mem")) u_agc (
    .aclk(aclk), .aresetn(aresetn), .acq_arm(acq_arm),
    .s_iq_i(g_i), .s_iq_q(g_q), .s_iq_valid(g_valid), .s_iq_ready(g_ready),
    .s_iq_frame_start(g_fs),
    .m_iq_i(z_i), .m_iq_q(z_q), .m_iq_valid(z_valid), .m_iq_ready(z_ready),
    .m_iq_frame_start(z_fs),
    .mon_fire(gmon_fire), .mon_i(gmon_i), .mon_q(gmon_q), .mon_frame_start(gmon_fs),
    .status_in_samples(c_in), .status_out_samples(c_out),
    .status_acq_resets(c_acq), .status_state_updates(c_upd),
    .status_floor_clamps(c_clamp), .status_out_saturations(c_sat),
    .status_p_min_q24(pmin), .status_p_max_q24(pmax),
    .status_u_min(umin), .status_u_max(umax),
    .status_energy_overflow(f_e), .status_spacing_error(f_sp),
    .status_rsqrt_range_error(f_r), .status_shift_error(f_sh),
    .status_saturation_sticky(f_st), .status_align_error(f_al));

  wire [31:0] acrc, awords;
  agc_output_signature u_asig (
    .aclk(aclk), .aresetn(aresetn), .mon_fire(gmon_fire),
    .mon_i(gmon_i), .mon_q(gmon_q), .mon_frame_start(gmon_fs),
    .status_crc32(acrc), .status_words(awords));

  // ---- UNCHANGED Stage-2 D48 / F8 and frozen A2 ------------------------
  wire [31:0] d_data; wire d_valid, d_last, d_ready; wire [1:0] d_user;
  wire [31:0] d_samp, d_vec, d_feat, d_frames, d_first; wire d_ovr, d_idx;
  d48_window_builder #(.SAMPLE_W(32)) u_d48 (
    .aclk(aclk), .aresetn(aresetn),
    .s_iq_i(z_i), .s_iq_q(z_q), .s_iq_valid(z_valid), .s_iq_ready(z_ready),
    .s_iq_frame_start(z_fs),
    .m_axis_tdata(d_data), .m_axis_tvalid(d_valid), .m_axis_tready(d_ready),
    .m_axis_tlast(d_last), .m_axis_tuser(d_user),
    .status_samples_accepted(d_samp), .status_vectors_emitted(d_vec),
    .status_features_emitted(d_feat), .status_frames_completed(d_frames),
    .status_first_window_start(d_first),
    .status_window_overrun(d_ovr), .status_sample_index_error(d_idx));

  wire [15:0] q_data; wire q_valid, q_last, q_ready; wire [1:0] q_user;
  wire q_mon_fire; wire [15:0] q_mon_data; wire [1:0] q_mon_user;
  wire [31:0] q_in, q_outc, q_sat;
  s12_f8_quantizer #(.IN_W(32), .IN_FRAC(OUT_FRAC)) u_q (
    .aclk(aclk), .aresetn(aresetn),
    .s_axis_tdata(d_data), .s_axis_tvalid(d_valid), .s_axis_tready(d_ready),
    .s_axis_tlast(d_last), .s_axis_tuser(d_user),
    .m_axis_tdata(q_data), .m_axis_tvalid(q_valid), .m_axis_tready(q_ready),
    .m_axis_tlast(q_last), .m_axis_tuser(q_user),
    .mon_fire(q_mon_fire), .mon_tdata(q_mon_data), .mon_tuser(q_mon_user),
    .status_in_scalars(q_in), .status_out_features(q_outc),
    .status_saturation_count(q_sat));

  wire [31:0] fcrc_frame, fcrc_run, fcrc_bytes;
  stage2_feature_signature u_fsig (
    .aclk(aclk), .aresetn(aresetn),
    .mon_fire(q_mon_fire), .mon_tdata(q_mon_data), .mon_tuser(q_mon_user),
    .status_crc32(fcrc_run), .status_crc32_frame(fcrc_frame), .status_bytes(fcrc_bytes));

  wire [7:0] nn_dec; wire nn_valid, nn_last, nn_ready;
  wire [31:0] nn_featc, nn_vecc, nn_prod, nn_acc, nn_rst, nn_drop, nn_abi;
  wire nn_perr, nn_ovf, nn_verr; wire [2:0] nn_maxout;
  NN_DEMODULATOR u_nn (
    .aclk(aclk), .aresetn(aresetn),
    .s_axis_feature_tdata(q_data), .s_axis_feature_tvalid(q_valid),
    .s_axis_feature_tready(q_ready), .s_axis_feature_tlast(q_last),
    .s_axis_feature_tuser(q_user),
    .m_axis_decision_tdata(nn_dec), .m_axis_decision_tvalid(nn_valid),
    .m_axis_decision_tready(nn_ready), .m_axis_decision_tlast(nn_last),
    .status_feature_accepted_count(nn_featc), .status_vector_accepted_count(nn_vecc),
    .status_decision_produced_count(nn_prod), .status_decision_accepted_count(nn_acc),
    .status_frame_reset_count(nn_rst), .status_drop_count(nn_drop),
    .status_protocol_error(nn_perr), .status_fifo_overflow(nn_ovf),
    .status_vector_error(nn_verr), .status_max_outstanding(nn_maxout),
    .model_abi_id(nn_abi));

  wire [31:0] o_data; wire o_valid, o_last; logic o_ready;
  wire [31:0] o_words, o_in; wire o_idxerr;
  stage1_decision_adapter u_da (
    .aclk(aclk), .aresetn(aresetn),
    .s_axis_tdata(nn_dec), .s_axis_tvalid(nn_valid), .s_axis_tready(nn_ready),
    .s_axis_tlast(nn_last),
    .m_axis_tdata(o_data), .m_axis_tvalid(o_valid), .m_axis_tready(o_ready),
    .m_axis_tlast(o_last),
    .status_out_words(o_words), .status_in_decisions(o_in),
    .status_index_error(o_idxerr));

  // ---- checkers --------------------------------------------------------
  int ngot = 0, nbad = 0, sgot = 0, sbad = 0;
  int agot = 0, abad = 0, fgot = 0, fbad = 0, dgot = 0, dbad = 0;
  int fs_cnt = 0, fe_cnt = 0;
  logic [31:0] nco_crc [0:NFRAME-1], srrc_crc [0:NFRAME-1];
  logic [31:0] agc_crc [0:NFRAME-1], f8_crc [0:NFRAME-1];
  longint inc_seen [0:NFRAME-1];
  int raw_count [0:NFRAME-1], nco_count [0:NFRAME-1];
  int srrc_count [0:NFRAME-1], agc_count [0:NFRAME-1];
  int feature_count [0:NFRAME-1], vector_count [0:NFRAME-1];
  int decision_count [0:NFRAME-1], frame_bad [0:NFRAME-1];
  int nco_mismatch [0:NFRAME-1], srrc_mismatch [0:NFRAME-1];
  int agc_mismatch [0:NFRAME-1], f8_mismatch [0:NFRAME-1];
  int decision_mismatch [0:NFRAME-1];
  logic [31:0] frame_errors [0:NFRAME-1];

  always @(posedge aclk) if (aresetn) begin
    if (n_valid && n_ready) begin
      if (n_i !== $signed(expn[2*ngot][13:0]) || n_q !== $signed(expn[2*ngot+1][13:0])) begin
        if (nbad < 6) $display("  NCO MISMATCH %0d: rtl (%0d,%0d) exp (%0d,%0d)",
             ngot, n_i, n_q, $signed(expn[2*ngot]), $signed(expn[2*ngot+1]));
        nbad++;
      end
      ngot++;
    end
    if (y_valid && y_ready) begin
      if (y_i !== $signed(exps[2*sgot]) || y_q !== $signed(exps[2*sgot+1])) begin
        if (sbad < 6) $display("  SRRC MISMATCH %0d: rtl (%0d,%0d) exp (%0d,%0d)",
             sgot, y_i, y_q, $signed(exps[2*sgot]), $signed(exps[2*sgot+1]));
        sbad++;
      end
      sgot++;
    end
    if (gmon_fire) begin
      if (gmon_i !== expa[2*agot] || gmon_q !== expa[2*agot+1]) begin
        if (abad < 6) $display("  AGC MISMATCH %0d: rtl (%0d,%0d) exp (%0d,%0d)",
             agot, $signed(gmon_i), $signed(gmon_q),
             $signed(expa[2*agot]), $signed(expa[2*agot+1]));
        abad++;
      end
      agot++;
    end
    if (q_mon_fire) begin
      if (q_mon_data !== expf[fgot]) begin
        if (fbad < 6) $display("  F8 MISMATCH %0d: rtl %0d exp %0d",
             fgot, $signed(q_mon_data), $signed(expf[fgot]));
        fbad++;
      end
      if (q_mon_user[0]) fs_cnt++;
      if (q_mon_user[1]) fe_cnt++;
      fgot++;
    end
    if (o_valid && o_ready) begin
      if ((o_data & 32'h3) !== {30'b0, expd[dgot]}) begin
        if (dbad < 6) $display("  DEC MISMATCH %0d: rtl %0d exp %0d",
             dgot, o_data & 32'h3, expd[dgot]);
        dbad++;
      end
      dgot++;
    end
  end

  int seed_src = 32'h5555_0005, seed_bp = 32'h6666_0005;
  int widx = 0;
  int prev_raw = 0, prev_vec = 0, prev_dec = 0;
  int prev_nbad = 0, prev_sbad = 0, prev_abad = 0, prev_fbad = 0, prev_dbad = 0;

  initial begin
    o_ready = 1'b1;
    wait (aresetn);
    forever begin @(posedge aclk); o_ready <= (($random(seed_bp) % 100) < 80); end
  end

  task automatic push(input int n);
    for (int w = 0; w < n; w++) begin
      dma_data <= repw[widx]; dma_last <= (w == n-1); dma_valid <= 1'b1;
      @(posedge aclk); while (!dma_ready) @(posedge aclk);
      dma_valid <= 1'b0; dma_last <= 1'b0; widx++;
      if (($random(seed_src) % 100) < 4) @(posedge aclk);
    end
  endtask

  task automatic issue_command(input longint inc);
    ctrl_lo <= inc[31:0];
    ctrl_hi <= {28'd0, inc[35:32]};
    @(posedge aclk);
    ctrl_apply <= 1'b1; @(posedge aclk);
    ctrl_apply <= 1'b0; @(posedge aclk);
  endtask

  initial begin
    $readmemh("raw_uncorrected_all6_s32.mem", repw);
    $readmemh("expected_nco_out_all6_s16.mem", expn);
    $readmemh("expected_decim_all6_s16.mem", exps);
    $readmemh("expected_agc_out_all6_s32.mem", expa);
    $readmemh("expected_features_all6_s16.mem", expf);
    $readmemh("expected_decisions_all6_u2.mem", expd);
    dma_data=0; dma_valid=0; dma_last=0; frame_arm=0; acq_arm=0;
    ctrl_lo=0; ctrl_hi=0; ctrl_apply=0; nco_replay_reset=0;
    repeat (8) @(posedge aclk); aresetn = 1; repeat (8) @(posedge aclk);

    for (int f = 0; f < NFRAME; f++) begin
      // FRAME-LOCAL NCO REPLAY RESET.  This is a SEPARATE control bit from frame_arm.
      // ADR-003 6 forbids FRAME_START from resetting NCO state; the two events are wired
      // apart on purpose, and tb_stage5_nco_integration proves FRAME_START alone does not
      // move the phase.
      nco_replay_reset <= 1'b1; repeat (4) @(posedge aclk);
      nco_replay_reset <= 1'b0; repeat (4) @(posedge aclk);
      issue_command(INC[f]);
      // FIR reset, AGC acquisition and the NN frame origin are separate events; the
      // frame-local qualification dataset schedules them from this replay boundary
      frame_arm <= 1'b1; acq_arm <= 1'b1; @(posedge aclk);
      frame_arm <= 1'b0; acq_arm <= 1'b0; @(posedge aclk);
      repeat (600) @(posedge aclk);      // the SRRC delay-line clear
      push(SRC[f]);                      // real samples only; the flush is generated
      repeat (3500) @(posedge aclk);     // drain flush + SRRC + AGC + D48 + A2
      nco_crc[f] = ncrc; srrc_crc[f] = sig_crc; agc_crc[f] = acrc; f8_crc[f] = fcrc_frame;
      inc_seen[f] = $signed(nco_active);
      raw_count[f] = ad_src - prev_raw;
      nco_count[f] = nwords / 2;
      srrc_count[f] = sig_words / 2;
      agc_count[f] = awords / 2;
      feature_count[f] = fcrc_bytes / 2;
      vector_count[f] = d_vec - prev_vec;
      decision_count[f] = dgot - prev_dec;
      nco_mismatch[f] = nbad - prev_nbad;
      srrc_mismatch[f] = sbad - prev_sbad;
      agc_mismatch[f] = abad - prev_abad;
      f8_mismatch[f] = fbad - prev_fbad;
      decision_mismatch[f] = dbad - prev_dbad;
      // Per-frame error snapshot.  All included flags/counters are sticky or cumulative,
      // so zero after this frame proves that this frame and every earlier frame stayed
      // clean.  The two expected all-six AGC floor clamps are deliberately not errors;
      // every emitted AGC word is compared independently above.
      frame_errors[f] = 32'b0;
      frame_errors[f][0]  = ad_s12err;
      frame_errors[f][1]  = cc_rerr;
      frame_errors[f][2]  = cc_pend;
      frame_errors[f][3]  = fi_rerr;
      frame_errors[f][4]  = fi_operr;
      frame_errors[f][5]  = dc_phase_err;
      frame_errors[f][6]  = (f_ovf != 0);
      frame_errors[f][7]  = (f_sat != 0);
      frame_errors[f][8]  = f_overrun;
      frame_errors[f][9]  = f_ooverflow;
      frame_errors[f][10] = (ga_ovf != 0);
      frame_errors[f][11] = (c_sat != 0);
      frame_errors[f][12] = f_e;
      frame_errors[f][13] = f_sp;
      frame_errors[f][14] = f_r;
      frame_errors[f][15] = f_sh;
      frame_errors[f][16] = f_st;
      frame_errors[f][17] = f_al;
      frame_errors[f][18] = d_ovr;
      frame_errors[f][19] = d_idx;
      frame_errors[f][20] = (q_sat != 0);
      frame_errors[f][21] = (nn_drop != 0);
      frame_errors[f][22] = nn_perr;
      frame_errors[f][23] = nn_ovf;
      frame_errors[f][24] = nn_verr;
      frame_errors[f][25] = o_idxerr;
      prev_raw = ad_src; prev_vec = d_vec; prev_dec = dgot;
      prev_nbad = nbad; prev_sbad = sbad; prev_abad = abad;
      prev_fbad = fbad; prev_dbad = dbad;
      frame_bad[f] = 0;
      if (inc_seen[f] != INC[f] || cc_cmds != f+1 || ad_arm != f+1 ||
          raw_count[f] != SRC[f] || nco_count[f] != SRC[f] ||
          fi_flush != (f+1)*FLUSH || fi_burst != f+1 ||
          srrc_count[f] != DECIM[f] || agc_count[f] != DECIM[f] ||
          feature_count[f] != 24480 || vector_count[f] != 510 || decision_count[f] != 510 ||
          nco_crc[f] !== EXP_NCO_CRC[f] || srrc_crc[f] !== EXP_SRRC_CRC[f] ||
          agc_crc[f] !== EXP_AGC_CRC[f] || f8_crc[f] !== EXP_F8_CRC[f] ||
          nco_mismatch[f] != 0 || srrc_mismatch[f] != 0 || agc_mismatch[f] != 0 ||
          f8_mismatch[f] != 0 || decision_mismatch[f] != 0 || frame_errors[f] != 0)
        frame_bad[f] = 1;
    end
    repeat (4000) @(posedge aclk);

    $display("STAGE5_CHAIN: raw words=%0d source=%0d armed=%0d max|s12|=%0d s12err=%0b",
             ad_in, ad_src, ad_arm, ad_absmax, ad_s12err);
    $display("STAGE5_CHAIN: cfo commands=%0d active=0x%08x_%08x range_err=%0b",
             cc_cmds, cc_ahi, cc_alo, cc_rerr);
    $display("STAGE5_CHAIN: nco outputs=%0d max|out|=%0d  collected=%0d mismatches=%0d",
             fi_nco, nmax, ngot, nbad);
    $display("STAGE5_CHAIN: srrc collected=%0d mismatches=%0d", sgot, sbad);
    $display("STAGE5_CHAIN: flush nco=%0d flush=%0d total=%0d bursts=%0d rerr=%0b operr=%0b",
             fi_nco, fi_flush, fi_total, fi_burst, fi_rerr, fi_operr);
    $display("STAGE5_CHAIN: decim samples=%0d anchors=%0d phase_err=%0b",
             dc_samp, dc_anchor, dc_phase_err);
    $display("STAGE5_CHAIN: srrc acc_ovf=%0d out_sat=%0d overrun=%0b out_ovf=%0b",
             f_ovf, f_sat, f_overrun, f_ooverflow);
    $display("STAGE5_CHAIN: adapter out=%0d overflow=%0d max|word|=%0d",
             ga_out, ga_ovf, ga_absmax);
    $display("STAGE5_CHAIN: agc in=%0d out=%0d acq=%0d clamps=%0d sat=%0d  collected=%0d mismatches=%0d",
             c_in, c_out, c_acq, c_clamp, c_sat, agot, abad);
    $display("STAGE5_CHAIN: d48 vec=%0d feat=%0d frames=%0d first=%0d  quant sat=%0d",
             d_vec, d_feat, d_frames, d_first, q_sat);
    $display("STAGE5_CHAIN: features=%0d mismatches=%0d FRAME_START=%0d FRAME_END=%0d",
             fgot, fbad, fs_cnt, fe_cnt);
    $display("STAGE5_CHAIN: a2 reset=%0d drop=%0d abi=0x%08X  decisions=%0d mismatches=%0d",
             nn_rst, nn_drop, nn_abi, dgot, dbad);
    $display("STAGE5_CHAIN: strict counters ad={in=%0d,src=%0d,arm=%0d} fi_total=%0d dc_samp=%0d f_out=%0d ga_out=%0d c={in=%0d,out=%0d,upd=%0d,sat=%0d} cc_pend=%0b sink={in=%0d,out=%0d,idxerr=%0b}",
             ad_in, ad_src, ad_arm, fi_total, dc_samp, f_out, ga_out,
             c_in, c_out, c_upd, c_sat, cc_pend, o_in, o_words, o_idxerr);
    for (int f = 0; f < NFRAME; f++) begin
      $display("STAGE5_ALL6_FRAME_%03d: inc=%0d raw=%0d nco=%0d/%08x srrc=%0d/%08x agc=%0d/%08x vec=%0d f8=%0d/%08x dec=%0d mismatches={%0d,%0d,%0d,%0d,%0d} errors=%08x result=%s",
               f, inc_seen[f], raw_count[f], nco_count[f], nco_crc[f],
               srrc_count[f], srrc_crc[f], agc_count[f], agc_crc[f],
               vector_count[f], feature_count[f], f8_crc[f], decision_count[f],
               nco_mismatch[f], srrc_mismatch[f], agc_mismatch[f],
               f8_mismatch[f], decision_mismatch[f], frame_errors[f],
               frame_bad[f] ? "FAIL" : "PASS");
    end
    if (INC[2] == 0 && frame_bad[2] == 0)
      $display("STAGE5_FRAME_002_ZERO_CFO_IDENTITY_RESULT: PASS inc=0 SRRC=18388F6F AGC=FC064F3C F8=24BB1745");
    else
      $display("STAGE5_FRAME_002_ZERO_CFO_IDENTITY_RESULT: FAIL");
    $display("STAGE5_CHAIN: flags srrc={%0b%0b} dec=%0b flush={%0b%0b} agc={%0b%0b%0b%0b%0b%0b} d48={%0b%0b} a2={%0b%0b%0b}",
             f_overrun,f_ooverflow, dc_phase_err, fi_rerr,fi_operr,
             f_e,f_sp,f_r,f_sh,f_st,f_al, d_ovr,d_idx, nn_perr,nn_ovf,nn_verr);

    if (ngot === NNCO && nbad === 0 && sgot === NDEC && sbad === 0 &&
        agot === NDEC && abad === 0 &&
        fgot === NFEAT && fbad === 0 && dgot === NVEC && dbad === 0 &&
        ad_in === NSRC && ad_src === NSRC && ad_arm === NFRAME &&
        fi_nco === NNCO && fi_flush === NFRAME*FLUSH &&
        fi_total === NNCO+NFRAME*FLUSH && fi_burst === NFRAME &&
        dc_samp === NNCO+NFRAME*FLUSH && dc_anchor === NDEC &&
        // The SRRC status counter is frame-local (cleared by frame_arm), unlike the
        // upstream cumulative input counters.  Its final value is therefore frame_005.
        f_out === DECIM[NFRAME-1] && f_ovf === 0 && f_sat === 0 &&
        ga_out === NDEC && ga_ovf === 0 &&
        c_in === NDEC && c_out === NDEC && c_upd === NDEC && c_sat === 0 &&
        cc_cmds === NFRAME && !cc_rerr && !cc_pend &&
        d_vec === NVEC && d_feat === NFEAT && d_frames === NFRAME && d_first === 324 &&
        q_sat === 0 && fs_cnt === NFRAME && fe_cnt === NFRAME && c_acq === NFRAME &&
        nn_rst === NFRAME && nn_drop === 0 && nn_abi === 32'hA2C12001 &&
        o_in === NVEC && o_words === NVEC && !o_idxerr &&
        !f_overrun && !f_ooverflow && !dc_phase_err && !ad_s12err &&
        !fi_rerr && !fi_operr &&
        {f_e,f_sp,f_r,f_sh,f_st,f_al} === 6'b0 && {d_ovr,d_idx} === 2'b0 &&
        {nn_perr,nn_ovf,nn_verr} === 3'b0 &&
        frame_bad[0] === 0 && frame_bad[1] === 0 && frame_bad[2] === 0 &&
        frame_bad[3] === 0 && frame_bad[4] === 0 && frame_bad[5] === 0)
      $display("STAGE5_CHAIN_RESULT: PASS 0/%0d NCO, 0/%0d SRRC, 0/%0d AGC, 0/%0d features, 0/%0d decisions",
               NNCO, NDEC, NDEC, NFEAT, NVEC);
    else
      $display("STAGE5_CHAIN_RESULT: FAIL nco=%0d srrc=%0d agc=%0d feat=%0d dec=%0d",
               nbad, sbad, abad, fbad, dbad);
    $finish;
  end
endmodule
`default_nettype wire
