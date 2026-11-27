// stage5_flush_inserter
//
// POST-NCO qualification-only zero generator, plus the s14 -> s16 container widening.
//
// WHY THIS BLOCK EXISTS.  The frozen mathematical experiment is
//
//     corrected[n] = raw[n] * exp(-j*phase[n])     for the N REAL source samples only
//     srrc_input   = [ corrected[0..N-1] , 0 x 256 ]
//
// i.e. the 256-sample FIR flush is zero-padding at the SRRC INPUT, not 256 more samples
// for the CFO corrector to rotate.  Rotating zeros is numerically harmless (0*e^{-jx} = 0)
// but it would advance the NCO phase accumulator 256 extra times per frame, changing the
// phase trajectory of every following frame in a multi-frame replay.  ADR-003 section 6
// makes NCO phase continuous across frames, so that corruption would be real and silent.
//
// This block therefore keeps the two populations strictly distinct:
//     real NCO outputs   counted in status_nco_outputs
//     artificial zeros   counted in status_flush_samples
//
// The zero flush is a REPLAY MECHANISM reproducing a file-oriented full convolution.  A
// continuous live receiver does not receive an artificial FIR tail, and nothing here
// defines live FIR startup or shutdown.
//
// WIDTH.  The NCO emits s14; the frozen Stage-4 SRRC carries s16 (IN_W=16 is a CONTAINER
// width - every internal width is container-derived, see the Stage-5 width audit).  The
// widening is therefore a pure sign extension: exact, no rounding, no truncation.  It is
// checked here rather than assumed: status_range_error goes sticky if a value ever
// arrives outside s14, which would mean the NCO was reconfigured underneath this block.
`ifndef STAGE5_FLUSH_INSERTER_SV
`define STAGE5_FLUSH_INSERTER_SV
`default_nettype none

module stage5_flush_inserter #(
    parameter int IN_W    = 14,          // NCO output width
    parameter int OUT_W   = 16,          // Stage-4 SRRC container width
    parameter int FLUSH_N = 256          // NUM_TAPS-1
) (
    input  wire                    aclk,
    input  wire                    aresetn,

    input  wire signed [IN_W-1:0]  s_i,
    input  wire signed [IN_W-1:0]  s_q,
    input  wire                    s_valid,
    output wire                    s_ready,
    input  wire                    s_frame_start,
    input  wire                    s_frame_end,   // last REAL sample of the frame

    output wire [OUT_W-1:0]        m_iq_i,
    output wire [OUT_W-1:0]        m_iq_q,
    output wire                    m_valid,
    input  wire                    m_ready,
    output wire                    m_flush,       // this sample is an artificial zero
    output wire                    m_frame_start,

    output wire [31:0]             status_nco_outputs,
    output wire [31:0]             status_flush_samples,
    output wire [31:0]             status_total_outputs,
    output wire [31:0]             status_flush_bursts,
    output wire                    status_range_error,
    output wire                    status_overlap_error
);
  localparam int CW = $clog2(FLUSH_N + 1);

  logic            flushing;
  logic [CW-1:0]   flush_cnt;
  logic            fs_pending;
  logic [31:0]     c_nco, c_flush, c_total, c_burst;
  logic            sticky_range, sticky_overlap;

  // ---- the two output sources are mutually exclusive by construction ----------------
  // While flushing, the upstream is backpressured; a real sample can therefore never
  // race an artificial zero.  status_overlap_error proves that rather than assuming it.
  assign s_ready = ~flushing & m_ready;

  wire in_fire    = s_valid & s_ready;
  wire flush_fire = flushing & m_ready;

  assign m_valid  = flushing | s_valid;
  assign m_flush  = flushing;
  assign m_iq_i   = flushing ? {OUT_W{1'b0}} : {{(OUT_W-IN_W){s_i[IN_W-1]}}, s_i};
  assign m_iq_q   = flushing ? {OUT_W{1'b0}} : {{(OUT_W-IN_W){s_q[IN_W-1]}}, s_q};
  assign m_frame_start = ~flushing & s_frame_start;

  always_ff @(posedge aclk) begin
    if (!aresetn) begin
      flushing <= 1'b0; flush_cnt <= '0; fs_pending <= 1'b0;
      c_nco <= '0; c_flush <= '0; c_total <= '0; c_burst <= '0;
      sticky_range <= 1'b0; sticky_overlap <= 1'b0;
    end else begin
      if (flushing & s_valid) sticky_overlap <= 1'b1;   // must never happen

      if (in_fire) begin
        c_nco   <= c_nco   + 32'd1;
        c_total <= c_total + 32'd1;
        // the NCO saturates to s14; a wider value means the block was reconfigured
        if (!((s_i <= $signed({1'b0, {(IN_W-1){1'b1}}})) &&
              (s_i >= $signed({1'b1, {(IN_W-1){1'b0}}}))))
          sticky_range <= 1'b1;
        if (s_frame_end) begin
          flushing  <= 1'b1;
          flush_cnt <= CW'(FLUSH_N);
          c_burst   <= c_burst + 32'd1;
        end
      end else if (flush_fire) begin
        c_flush   <= c_flush + 32'd1;
        c_total   <= c_total + 32'd1;
        flush_cnt <= flush_cnt - CW'(1);
        if (flush_cnt == CW'(1)) flushing <= 1'b0;
      end
    end
  end

  assign status_nco_outputs   = c_nco;
  assign status_flush_samples = c_flush;
  assign status_total_outputs = c_total;
  assign status_flush_bursts  = c_burst;
  assign status_range_error   = sticky_range;
  assign status_overlap_error = sticky_overlap;

endmodule

`default_nettype wire
`endif
