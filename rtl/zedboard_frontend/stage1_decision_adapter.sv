// stage1_decision_adapter
//
// Stage-1 ZedBoard feature replay: A2 decision_axis (8-bit) -> AXI DMA S2MM (32-bit).
//
// Emits one 32-bit word per decision.  The word is SELF-INDEXED so the host can
// prove ordering, and detect loss / duplication / reorder, from the payload
// alone rather than from position:
//
//   bits [ 7: 0] = m_axis_decision_tdata  ([1:0] class 0..3, [7:2] zero)
//   bit  [ 8]    = decision TUSER[0]      (FRAME_START propagated by the core)
//   bit  [ 9]    = decision TLAST         (FRAME_END)
//   bits [15:10] = 0
//   bits [31:16] = vector index within the frame, 0 .. VECTORS_PER_FRAME-1
//
// No upper bits are dropped: every bit of the 8-bit decision beat and both of
// its metadata bits are carried.
//
// Output TLAST is asserted on each FRAME_END, so one S2MM transfer receives
// exactly one frame of decisions.
`ifndef STAGE1_DECISION_ADAPTER_SV
`define STAGE1_DECISION_ADAPTER_SV
`default_nettype none

module stage1_decision_adapter #(
    parameter int VECTORS_PER_FRAME = 510
) (
    input  wire         aclk,
    input  wire         aresetn,

    // From NN_DEMODULATOR M_AXIS_DECISION
    input  wire [7:0]   s_axis_tdata,
    input  wire         s_axis_tvalid,
    output wire         s_axis_tready,
    input  wire         s_axis_tlast,
    input  wire [0:0]   s_axis_tuser,

    // To AXI DMA S2MM
    output wire [31:0]  m_axis_tdata,
    output wire [3:0]   m_axis_tkeep,
    output wire         m_axis_tvalid,
    input  wire         m_axis_tready,
    output wire         m_axis_tlast,

    // Observability
    output wire [31:0]  status_in_decisions,
    output wire [31:0]  status_out_words,
    output wire [31:0]  status_frames,
    output wire         status_index_error
);
  localparam int VIW = $clog2(VECTORS_PER_FRAME);

  logic [31:0]    word_q;
  logic           word_last_q;
  logic           word_valid;
  logic [VIW-1:0] vec_idx;

  logic [31:0] c_in, c_out, c_frames;
  logic        sticky_index_error;

  wire in_fire  = s_axis_tvalid & s_axis_tready;
  wire out_fire = m_axis_tvalid & m_axis_tready;

  assign s_axis_tready = ~word_valid | m_axis_tready;

  assign m_axis_tvalid = word_valid;
  assign m_axis_tdata  = word_q;
  assign m_axis_tlast  = word_last_q;
  assign m_axis_tkeep  = 4'hF;

  always_ff @(posedge aclk) begin
    if (!aresetn) begin
      word_q             <= '0;
      word_last_q        <= 1'b0;
      word_valid         <= 1'b0;
      vec_idx            <= '0;
      c_in               <= '0;
      c_out              <= '0;
      c_frames           <= '0;
      sticky_index_error <= 1'b0;
    end else begin
      if (out_fire) begin
        word_valid <= 1'b0;
        c_out      <= c_out + 32'd1;
      end

      if (in_fire) begin
        word_q[7:0]   <= s_axis_tdata;
        word_q[8]     <= s_axis_tuser[0];
        word_q[9]     <= s_axis_tlast;
        word_q[15:10] <= 6'd0;
        word_q[31:16] <= {{(16 - VIW){1'b0}}, vec_idx};
        word_last_q <= s_axis_tlast;
        word_valid  <= 1'b1;
        c_in        <= c_in + 32'd1;

        // FRAME_END must coincide with the final vector index of a frame, and
        // FRAME_START with index 0.  Observe, do not repair.
        if (s_axis_tlast    && (vec_idx != VIW'(VECTORS_PER_FRAME - 1))) sticky_index_error <= 1'b1;
        if (s_axis_tuser[0] && (vec_idx != '0))                          sticky_index_error <= 1'b1;

        if (s_axis_tlast) begin
          vec_idx  <= '0;
          c_frames <= c_frames + 32'd1;
        end else begin
          vec_idx <= vec_idx + VIW'(1);
        end
      end
    end
  end

  assign status_in_decisions = c_in;
  assign status_out_words    = c_out;
  assign status_frames       = c_frames;
  assign status_index_error  = sticky_index_error;

endmodule

`default_nettype wire
`endif
