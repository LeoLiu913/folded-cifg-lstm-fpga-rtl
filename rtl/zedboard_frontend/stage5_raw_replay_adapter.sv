// stage5_raw_replay_adapter
//
// AXI-DMA MM2S (32-bit) -> UNCORRECTED raw-rate complex IQ for the CFO corrector.
//
//   STAGE5-RAWIQ-UNCORRECTED-S12X2: ONE 32-bit word per raw complex sample,
//       [15:0]  = I, signed 12-bit value sign-extended into s16
//       [31:16] = Q
//
// Byte-identical to the frozen `nco_input_qual_s12_i16le.bin`, which is itself
// sat_s12(round_ties_away(raw_iq * 256)) of the golden's UNCORRECTED `raw_iq_f64le.bin`.
// The host DMAs that file unchanged.
//
// The 256 codes/normalized-unit scale is QUALIFICATION-ONLY.  It is NOT platform_iq_axis,
// NOT an AD9361 decision, and is not promoted to an architecture contract here.
//
// DIFFERENCE FROM STAGE 4 - ONE TRANSFER PER FRAME, NOT TWO.
// Stage 4 received N source samples then 256 explicit zero words, because its replay
// boundary WAS the SRRC input.  In Stage 5 the CFO corrector sits in front, and the
// frozen mathematical experiment applies the rotation to the N REAL samples only and then
// zero-pads the SRRC input.  Feeding the artificial FIR tail through the NCO would advance
// the phase accumulator 256 extra times per frame and change every subsequent frame's
// trajectory.  The flush is therefore generated AFTER the NCO by stage5_flush_inserter,
// and this adapter carries only real source samples.
//
// TLAST on the frame's last real sample is exported as `m_frame_end`, which the NCO passes
// through its pipeline (it has NO effect on NCO phase or increment, per ADR-003 section 6)
// and which the flush inserter uses as its trigger.
//
// `frame_arm` is host-declared replay metadata (ADR-003 section 16 replay-source case).
// It is NOT a live frame detector, and it stays deliberately separate from the AGC
// acquisition event, from the NN FRAME_START, and from NCO state.
`ifndef STAGE5_RAW_REPLAY_ADAPTER_SV
`define STAGE5_RAW_REPLAY_ADAPTER_SV
`default_nettype none

module stage5_raw_replay_adapter (
    input  wire         aclk,
    input  wire         aresetn,

    input  wire         frame_arm,      // pulse before a frame's first source sample

    input  wire [31:0]  s_axis_tdata,
    input  wire [3:0]   s_axis_tkeep,
    input  wire         s_axis_tvalid,
    output wire         s_axis_tready,
    input  wire         s_axis_tlast,

    output wire signed [11:0] m_i,      // s12 to the NCO's IN_BITS=12 port
    output wire signed [11:0] m_q,
    output wire         m_valid,
    input  wire         m_ready,
    output wire         m_frame_start,  // first accepted real sample of the frame
    output wire         m_frame_end,    // last accepted real sample of the frame (TLAST)

    output wire         fir_reset,      // 1-cycle pulse: zero FIR delay line + decim phase

    output wire [31:0]  status_in_words,
    output wire [31:0]  status_source_samples,
    output wire [31:0]  status_frames_armed,
    output wire [31:0]  status_max_abs_input,
    output wire         status_s12_range_error
);
  logic        pending_arm;
  logic        arm_q;
  logic        armed_pulse;
  logic [31:0] c_in, c_src, c_arm, c_absmax;
  logic        sticky_s12;

  wire arm_pulse = frame_arm & ~arm_q;
  wire fire      = s_axis_tvalid & s_axis_tready;

  wire signed [15:0] vi = s_axis_tdata[15:0];
  wire signed [15:0] vq = s_axis_tdata[31:16];
  wire [15:0] abs_i = vi[15] ? $unsigned(-vi) : $unsigned(vi);
  wire [15:0] abs_q = vq[15] ? $unsigned(-vq) : $unsigned(vq);
  wire [15:0] abs_m = (abs_i > abs_q) ? abs_i : abs_q;
  // the replay contract carries s12 codes; anything wider means the wrong file, and the
  // NCO's IN_BITS=12 port would silently truncate it
  wire s12_bad = (vi > 16'sd2047) || (vi < -16'sd2048) ||
                 (vq > 16'sd2047) || (vq < -16'sd2048);

  assign s_axis_tready = m_ready;
  assign m_valid       = s_axis_tvalid;
  assign m_i           = s_axis_tdata[11:0];
  assign m_q           = s_axis_tdata[27:16];
  assign m_frame_start = pending_arm;
  assign m_frame_end   = s_axis_tlast;
  assign fir_reset     = armed_pulse;

  always_ff @(posedge aclk) begin
    if (!aresetn) begin
      pending_arm <= 1'b0; arm_q <= 1'b0; armed_pulse <= 1'b0;
      c_in <= '0; c_src <= '0; c_arm <= '0; c_absmax <= '0;
      sticky_s12 <= 1'b0;
    end else begin
      arm_q       <= frame_arm;
      armed_pulse <= arm_pulse;          // one-cycle FIR/decim-phase reset at the frame edge
      if (arm_pulse) begin
        pending_arm <= 1'b1;
        c_arm       <= c_arm + 32'd1;
      end
      if (fire) begin
        c_in  <= c_in  + 32'd1;
        c_src <= c_src + 32'd1;
        if (abs_m > c_absmax) c_absmax <= abs_m;
        if (s12_bad) sticky_s12 <= 1'b1;
        if (pending_arm) pending_arm <= 1'b0;
      end
    end
  end

  assign status_in_words        = c_in;
  assign status_source_samples  = c_src;
  assign status_frames_armed    = c_arm;
  assign status_max_abs_input   = {16'd0, c_absmax};
  assign status_s12_range_error = sticky_s12;

endmodule

`default_nettype wire
`endif
