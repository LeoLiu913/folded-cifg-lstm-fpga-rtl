// stage1_feature_replay_adapter
//
// Stage-1 ZedBoard feature replay: AXI-DMA MM2S (32-bit) -> A2 feature_axis (16-bit).
//
// Splits one 32-bit memory word into two 16-bit s12/F8 feature beats and
// generates the frozen A2 vector/frame markers from its own counters.
//
//   input  word n  bits[15:0]  = feature 2n      (emitted first)
//                  bits[31:16] = feature 2n+1    (emitted second)
//
// This module performs NO requantization.  tdata[11:0] is passed through
// unchanged; tdata[15:12] must already be the sign extension of bit 11 and is
// checked, not repaired.
//
// FEATURES_PER_VECTOR is even, so a 32-bit word never straddles a vector
// boundary and the half-select always returns to 0 at a vector boundary.
//
// Transport format is IMPLEMENTATION-SPECIFIC REPLAY, not a frozen platform ABI.
`ifndef STAGE1_FEATURE_REPLAY_ADAPTER_SV
`define STAGE1_FEATURE_REPLAY_ADAPTER_SV
`default_nettype none

module stage1_feature_replay_adapter #(
    parameter int FEATURES_PER_VECTOR = 48,
    parameter int VECTORS_PER_FRAME   = 510
) (
    input  wire         aclk,
    input  wire         aresetn,

    // From AXI DMA MM2S
    input  wire [31:0]  s_axis_tdata,
    input  wire [3:0]   s_axis_tkeep,   // accepted, not used: transfers are word aligned
    input  wire         s_axis_tvalid,
    output wire         s_axis_tready,
    input  wire         s_axis_tlast,

    // To NN_DEMODULATOR S_AXIS_FEATURE
    output wire [15:0]  m_axis_tdata,
    output wire         m_axis_tvalid,
    input  wire         m_axis_tready,
    output wire         m_axis_tlast,
    output wire [1:0]   m_axis_tuser,

    // Observability
    output wire [31:0]  status_in_words,
    output wire [31:0]  status_out_beats,
    output wire [31:0]  status_vectors,
    output wire [31:0]  status_frames,
    output wire [31:0]  status_frame_start_beats,
    output wire [31:0]  status_frame_end_beats,
    output wire         status_input_tlast_misaligned,
    output wire         status_sign_extension_error
);
  localparam int FIW = $clog2(FEATURES_PER_VECTOR);          // feature index width
  localparam int VIW = $clog2(VECTORS_PER_FRAME);            // vector  index width
  localparam int WORDS_PER_FRAME =
      (FEATURES_PER_VECTOR * VECTORS_PER_FRAME) / 2;
  localparam int WIW = $clog2(WORDS_PER_FRAME);

  logic [31:0]     hold;
  logic            hold_valid;
  logic            half;                                     // 0 = low, 1 = high
  logic [FIW-1:0]  feat_idx;
  logic [VIW-1:0]  vec_idx;
  logic [WIW-1:0]  in_word_idx;

  logic [31:0] c_in_words, c_out_beats, c_vectors, c_frames, c_fs, c_fe;
  logic        sticky_tlast_misaligned, sticky_signext;

  wire in_fire  = s_axis_tvalid & s_axis_tready;
  wire out_fire = m_axis_tvalid & m_axis_tready;

  wire last_feature_of_vector = (feat_idx == FIW'(FEATURES_PER_VECTOR - 1));
  wire last_vector_of_frame   = (vec_idx  == VIW'(VECTORS_PER_FRAME   - 1));

  // Accept a new word when the holding register is free, or in the same cycle
  // the second half is consumed.
  assign s_axis_tready = ~hold_valid | (half & m_axis_tready);

  assign m_axis_tvalid = hold_valid;
  assign m_axis_tdata  = half ? hold[31:16] : hold[15:0];
  assign m_axis_tlast  = last_feature_of_vector;
  assign m_axis_tuser  = {last_vector_of_frame & last_feature_of_vector,          // FRAME_END
                          (vec_idx == '0) & (feat_idx == '0)};                    // FRAME_START

  always_ff @(posedge aclk) begin
    if (!aresetn) begin
      hold        <= '0;
      hold_valid  <= 1'b0;
      half        <= 1'b0;
      feat_idx    <= '0;
      vec_idx     <= '0;
      in_word_idx <= '0;
      c_in_words  <= '0;
      c_out_beats <= '0;
      c_vectors   <= '0;
      c_frames    <= '0;
      c_fs        <= '0;
      c_fe        <= '0;
      sticky_tlast_misaligned <= 1'b0;
      sticky_signext          <= 1'b0;
    end else begin
      // ---- output side -----------------------------------------------------
      if (out_fire) begin
        c_out_beats <= c_out_beats + 32'd1;
        if (m_axis_tuser[0]) c_fs <= c_fs + 32'd1;
        if (m_axis_tuser[1]) c_fe <= c_fe + 32'd1;

        // s12 -> s16 sign extension is a contract precondition; observe it.
        if (m_axis_tdata[15:12] != {4{m_axis_tdata[11]}}) sticky_signext <= 1'b1;

        if (half == 1'b0) begin
          half <= 1'b1;
        end else begin
          half       <= 1'b0;
          hold_valid <= 1'b0;
        end

        if (last_feature_of_vector) begin
          feat_idx  <= '0;
          c_vectors <= c_vectors + 32'd1;
          if (last_vector_of_frame) begin
            vec_idx <= '0;
            c_frames <= c_frames + 32'd1;
          end else begin
            vec_idx <= vec_idx + VIW'(1);
          end
        end else begin
          feat_idx <= feat_idx + FIW'(1);
        end
      end

      // ---- input side (wins on a same-cycle collision, by construction) -----
      if (in_fire) begin
        hold       <= s_axis_tdata;
        hold_valid <= 1'b1;
        half       <= 1'b0;
        c_in_words <= c_in_words + 32'd1;

        if (in_word_idx == WIW'(WORDS_PER_FRAME - 1)) in_word_idx <= '0;
        else                                          in_word_idx <= in_word_idx + WIW'(1);

        // TLAST from the DMA must land on the final word of a frame.
        if (s_axis_tlast && (in_word_idx != WIW'(WORDS_PER_FRAME - 1)))
          sticky_tlast_misaligned <= 1'b1;
      end
    end
  end

  assign status_in_words               = c_in_words;
  assign status_out_beats              = c_out_beats;
  assign status_vectors                = c_vectors;
  assign status_frames                 = c_frames;
  assign status_frame_start_beats      = c_fs;
  assign status_frame_end_beats        = c_fe;
  assign status_input_tlast_misaligned = sticky_tlast_misaligned;
  assign status_sign_extension_error   = sticky_signext;

endmodule

`default_nettype wire
`endif
