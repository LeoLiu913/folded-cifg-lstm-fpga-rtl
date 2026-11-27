// phase0_decimator
//
// Owns the ZERO-BASED PHASE-0 decimation contract of the frozen frontend
// (OVSR32_FRONTEND_GOLDEN_REFERENCE.md section 6):
//
//     Python  decimated = matched[0::4]
//     MATLAB  decimated = matched(1:4:end)
//
// Raw FIR-input index k (0-based, counted from the FIR reset and INCLUDING the
// 256-sample zero flush) produces a retained output exactly when k mod 4 == 0.
//
// This block is a pass-through on the sample path: it forwards every raw sample
// unchanged and adds one sideband bit, `m_anchor`, marking the samples whose FIR
// output survives decimation.  It exists as a separate block, rather than being
// folded into the filter, because the phase decision is a CONTRACT and must stay
// visible in the Block Design and independently countable - see ADR-002 and the
// Stage-4 report.
//
// WHY THE FILTER IS DECIMATION-AWARE.  srrc_ovsr32_q16 computes ONLY the anchored
// outputs.  A full-rate 257-tap symmetric FIR at 30.72 MS/s needs ~80 DSP48E1 for
// I+Q against the 63 remaining on this device after Stage 3; computing only the
// retained phase needs 26.  The discarded outputs are mathematically discarded by
// this contract anyway, so nothing observable is lost - but note that the RTL
// therefore never MATERIALISES the other three phases, and full-rate parity is a
// software-model result (Stage-4 report section 11), not a hardware measurement.
//
// Phase-3 (or any dynamic timing-phase selection) is deliberately NOT implemented.
// Live timing recovery is not part of Stage 4.
`ifndef PHASE0_DECIMATOR_SV
`define PHASE0_DECIMATOR_SV
`default_nettype none

module phase0_decimator #(
    parameter int DECIM = 4,
    parameter int PHASE = 0
) (
    input  wire        aclk,
    input  wire        aresetn,

    input  wire        fir_reset,      // frame boundary: restart the phase cadence at 0

    input  wire [15:0] s_iq_i,
    input  wire [15:0] s_iq_q,
    input  wire        s_valid,
    output wire        s_ready,
    input  wire        s_flush,        // this sample belongs to the 256-zero FIR flush

    output wire [15:0] m_iq_i,
    output wire [15:0] m_iq_q,
    output wire        m_valid,
    input  wire        m_ready,
    output wire        m_anchor,       // this sample's FIR output survives decimation
    output wire        m_flush,

    output wire [31:0] status_samples,       // total FIR input accepts
    output wire [31:0] status_anchors,       // retained (decimated) outputs due
    output wire [31:0] status_source_samples,
    output wire [31:0] status_flush_samples,
    output wire        status_phase_error
);
  localparam int PW = $clog2(DECIM);

  logic [PW-1:0] phase;
  logic [31:0]   c_samp, c_anchor, c_src, c_flush;
  logic          sticky_phase;

  wire fire = s_valid & s_ready;

  // pure pass-through: the sample path is never gated by this block
  assign s_ready  = m_ready;
  assign m_valid  = s_valid;
  assign m_iq_i   = s_iq_i;
  assign m_iq_q   = s_iq_q;
  assign m_flush  = s_flush;
  assign m_anchor = (phase == PW'(PHASE));

  always_ff @(posedge aclk) begin
    if (!aresetn) begin
      phase <= '0; c_samp <= '0; c_anchor <= '0; c_src <= '0; c_flush <= '0;
      sticky_phase <= 1'b0;
    end else begin
      if (fir_reset) begin
        // A frame boundary legitimately restarts the cadence at phase 0 so that FIR
        // input index 0 is always an anchor.  That is the qualification experiment, not
        // an error, so it is NOT flagged.  What WOULD slip the phase is a reset landing
        // on the same cycle as an accepted sample, which is flagged below.
        phase <= '0;
        if (fire) sticky_phase <= 1'b1;
      end else if (fire) begin
        phase  <= (phase == PW'(DECIM-1)) ? '0 : (phase + PW'(1));
        c_samp <= c_samp + 32'd1;
        if (m_anchor) c_anchor <= c_anchor + 32'd1;
        if (s_flush) c_flush <= c_flush + 32'd1;
        else         c_src   <= c_src   + 32'd1;
      end
    end
  end

  assign status_samples        = c_samp;
  assign status_anchors        = c_anchor;
  assign status_source_samples = c_src;
  assign status_flush_samples  = c_flush;
  assign status_phase_error    = sticky_phase;

endmodule

`default_nettype wire
`endif
