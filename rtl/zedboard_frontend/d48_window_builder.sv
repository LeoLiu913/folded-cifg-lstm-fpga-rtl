// d48_window_builder
//
// Model-rate complex IQ -> D48 vectors, per the frozen ADR-003 section 13 contract:
//
//   window            24 complex samples = 3 symbols = 48 scalar features
//   stride            8 complex samples  = 1 symbol
//   first window      frame-relative sample FIRST_START (324)
//   window n          samples FIRST_START + 8n .. FIRST_START + 8n + 23
//   vectors per frame VECTORS_PER_FRAME (510)
//   serialisation     I0,Q0,I1,Q1,...,I23,Q23   (no padding)
//
// Counts ACCEPTED COMPLEX SAMPLES, never clock cycles.  Samples are held in a
// circular buffer so that overlapping windows are formed without ever stalling
// the nominal model-rate input: at 7.68 MS/s against a 100 MHz clock a sample
// arrives roughly every 13 clocks while a vector is due every 104, so the
// serialiser has ample slack.  The input is only backpressured if a downstream
// stall would otherwise overwrite a sample the serialiser still needs.
//
// Emits the frozen A2 markers: TLAST on feature 47 of every vector,
// TUSER[0] FRAME_START on feature 0 of vector 0, TUSER[1] FRAME_END on
// feature 47 of vector VECTORS_PER_FRAME-1.  Recurrent state is never reset
// between vectors.
`ifndef D48_WINDOW_BUILDER_SV
`define D48_WINDOW_BUILDER_SV
`default_nettype none

module d48_window_builder #(
    parameter int SAMPLE_W         = 32,
    parameter int D48_WINDOW       = 24,
    parameter int D48_STRIDE       = 8,
    parameter int FIRST_START      = 324,
    parameter int VECTORS_PER_FRAME= 510,
    parameter int BUF_DEPTH        = 64      // power of two, >= D48_WINDOW + slack
) (
    input  wire                   aclk,
    input  wire                   aresetn,

    // model-rate complex IQ in
    input  wire [SAMPLE_W-1:0]    s_iq_i,
    input  wire [SAMPLE_W-1:0]    s_iq_q,
    input  wire                   s_iq_valid,
    output wire                   s_iq_ready,
    input  wire                   s_iq_frame_start,   // this sample is frame index 0

    // serialised scalar features out (still full precision)
    output wire [SAMPLE_W-1:0]    m_axis_tdata,
    output wire                   m_axis_tvalid,
    input  wire                   m_axis_tready,
    output wire                   m_axis_tlast,
    output wire [1:0]             m_axis_tuser,       // {FRAME_END, FRAME_START}

    output wire [31:0]            status_samples_accepted,
    output wire [31:0]            status_vectors_emitted,
    output wire [31:0]            status_features_emitted,
    output wire [31:0]            status_frames_completed,
    output wire [31:0]            status_first_window_start,  // observed, for bring-up
    output wire                   status_window_overrun,
    output wire                   status_sample_index_error
);
  localparam int AW      = $clog2(BUF_DEPTH);
  localparam int SIDX_W  = 16;                       // frame-relative sample index
  localparam int VIDX_W  = $clog2(VECTORS_PER_FRAME);
  localparam int BIDX_W  = $clog2(2*D48_WINDOW);
  localparam int LAST_OF_FIRST = FIRST_START + D48_WINDOW - 1;   // 347
  localparam int SLACK   = BUF_DEPTH - D48_WINDOW - 1;           // writer headroom

  // dual-port sample buffer
  logic [SAMPLE_W-1:0] buf_i [0:BUF_DEPTH-1];
  logic [SAMPLE_W-1:0] buf_q [0:BUF_DEPTH-1];
  logic [AW-1:0]       wr_ptr;

  logic [SIDX_W-1:0]   sidx;          // frame-relative index of the NEXT sample
  logic                have_origin;

  // serialiser
  logic                ser_busy;
  logic [BIDX_W-1:0]   beat;
  logic [AW-1:0]       rd_base;
  logic [VIDX_W-1:0]   latch_vec;    // windows LATCHED so far in this frame
  logic                ser_frame_start, ser_frame_end;
  logic [AW-1:0]       wr_since_latch;

  logic [31:0] c_samp, c_vec, c_feat, c_frame, c_first_start;
  logic        sticky_overrun, sticky_index;

  wire in_fire  = s_iq_valid & s_iq_ready;
  wire out_fire = m_axis_tvalid & m_axis_tready;

  // A window completes when the sample just accepted is FIRST_START+8n+23.
  wire signed [SIDX_W:0] rel = $signed({1'b0, sidx}) - LAST_OF_FIRST;
  logic latched_all;                 // every window of this frame already latched
  wire window_complete = have_origin && !latched_all && (rel >= 0) &&
                         (rel % D48_STRIDE == 0);

  // Backpressure the source in exactly two situations, neither of which can
  // occur at the nominal model rate (a sample every ~13 clocks against a
  // 48-beat serialisation and a vector due every 104 clocks):
  //   1. the arriving sample would COMPLETE a new window while the previous
  //      vector is still being serialised - accepting it would either drop the
  //      window or restart the serialiser mid-vector;
  //   2. the writer is about to lap samples the serialiser still needs.
  // Replay DMA may therefore stall during debug, but nothing is ever lost and
  // continuous 7.68 MS/s operation stays possible.
  assign s_iq_ready = ~(ser_busy && (window_complete || (wr_since_latch >= AW'(SLACK))));

  wire [AW-1:0] rd_addr = rd_base + AW'(beat >> 1);

  assign m_axis_tvalid = ser_busy;
  assign m_axis_tdata  = beat[0] ? buf_q[rd_addr] : buf_i[rd_addr];
  assign m_axis_tlast  = (beat == BIDX_W'(2*D48_WINDOW - 1));
  assign m_axis_tuser  = {ser_frame_end & (beat == BIDX_W'(2*D48_WINDOW - 1)),
                          ser_frame_start & (beat == '0)};

  always_ff @(posedge aclk) begin
    if (!aresetn) begin
      wr_ptr <= '0; sidx <= '0; have_origin <= 1'b0;
      ser_busy <= 1'b0; beat <= '0; rd_base <= '0; latch_vec <= '0;
      latched_all <= 1'b0;
      ser_frame_start <= 1'b0; ser_frame_end <= 1'b0; wr_since_latch <= '0;
      c_samp <= '0; c_vec <= '0; c_feat <= '0; c_frame <= '0; c_first_start <= '0;
      sticky_overrun <= 1'b0; sticky_index <= 1'b0;
    end else begin
      // ---------------- output side ----------------
      if (out_fire) begin
        c_feat <= c_feat + 32'd1;
        if (beat == BIDX_W'(2*D48_WINDOW - 1)) begin
          ser_busy <= 1'b0;
          beat     <= '0;
          c_vec    <= c_vec + 32'd1;
          if (ser_frame_end) begin
            c_frame     <= c_frame + 32'd1;
            have_origin <= 1'b0;         // frame done: require a new arm
          end
        end else begin
          beat <= beat + BIDX_W'(1);
        end
      end

      // ---------------- input side ----------------
      if (in_fire) begin
        buf_i[wr_ptr] <= s_iq_i;
        buf_q[wr_ptr] <= s_iq_q;
        wr_ptr <= wr_ptr + AW'(1);
        c_samp <= c_samp + 32'd1;
        if (ser_busy) wr_since_latch <= wr_since_latch + AW'(1);

        if (s_iq_frame_start) begin
          // host declared this accepted sample is frame-relative index 0
          sidx        <= SIDX_W'(1);
          have_origin <= 1'b1;
          latch_vec   <= '0;
          latched_all <= 1'b0;
          if (ser_busy) sticky_index <= 1'b1;   // new frame while still serialising
        end else begin
          sidx <= sidx + SIDX_W'(1);
        end

        // latch a window the moment its final sample lands
        if (window_complete && !s_iq_frame_start) begin
          if (ser_busy) sticky_overrun <= 1'b1;  // previous vector not drained in time
          ser_busy        <= 1'b1;
          beat            <= '0;
          rd_base         <= wr_ptr - AW'(D48_WINDOW - 1);
          ser_frame_start <= (latch_vec == '0);
          ser_frame_end   <= (latch_vec == VIDX_W'(VECTORS_PER_FRAME - 1));
          wr_since_latch  <= '0;
          if (latch_vec == VIDX_W'(VECTORS_PER_FRAME - 1)) latched_all <= 1'b1;
          else                                             latch_vec   <= latch_vec + VIDX_W'(1);
          // frame-relative START index of the first window, for bring-up
          if (latch_vec == '0)
            c_first_start <= {{(32-SIDX_W){1'b0}}, (sidx - SIDX_W'(D48_WINDOW - 1))};
        end
      end
    end
  end

  assign status_samples_accepted   = c_samp;
  assign status_vectors_emitted    = c_vec;
  assign status_features_emitted   = c_feat;
  assign status_frames_completed   = c_frame;
  assign status_first_window_start = c_first_start;
  assign status_window_overrun     = sticky_overrun;
  assign status_sample_index_error = sticky_index;

endmodule

`default_nettype wire
`endif
