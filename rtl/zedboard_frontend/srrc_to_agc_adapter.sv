// srrc_to_agc_adapter
//
// Q16 SRRC output code -> Stage-3 AGC input word.
//
// The integer SRRC branch emits signed 16-bit CODE units whose qualification-set scale is
// 256 codes per normalized unit.  The already-qualified Stage-3 AGC consumes
// STAGE3-PREAGC-REPLAY-S32Q28: signed 32-bit, 28 fractional bits.  Therefore
//
//     normalized = code / 256 = code * 2^-8
//     Q28 word   = normalized * 2^28 = code * 2^20 = code << 20
//
// The shift is EXACT: no rounding, no scaling error, no precision loss.  It is a pure
// re-interpretation of the same rational number, which is why the Stage-4 chain
// reproduces the frozen Q16 golden F8 CRCs bit-for-bit.
//
// RANGE.  s32 overflows for |code| >= 2048.  The observed maximum over all six golden
// frames is 1,237, and the SRRC's own s16 saturation bound is 32,767, so a pathological
// input COULD overflow.  This block saturates and counts instead of wrapping; the count
// is expected to be 0 and is checked on the board.
//
// This adapter is a Stage-4 internal / module-interface format.  It is NOT a platform ABI
// and does not modify the Stage-3 AGC, whose arithmetic and formats are untouched.
`ifndef SRRC_TO_AGC_ADAPTER_SV
`define SRRC_TO_AGC_ADAPTER_SV
`default_nettype none

module srrc_to_agc_adapter #(
    parameter int IN_W      = 16,
    parameter int OUT_W     = 32,
    parameter int CODE_FRAC = 8,     // 256 codes per normalized unit (qualification only)
    parameter int AGC_FRAC  = 28     // Stage-3 STAGE3-PREAGC-REPLAY-S32Q28
) (
    input  wire                    aclk,
    input  wire                    aresetn,

    input  wire signed [IN_W-1:0]  s_iq_i,
    input  wire signed [IN_W-1:0]  s_iq_q,
    input  wire                    s_valid,
    output wire                    s_ready,
    input  wire                    s_frame_start,

    output wire signed [OUT_W-1:0] m_iq_i,
    output wire signed [OUT_W-1:0] m_iq_q,
    output wire                    m_valid,
    input  wire                    m_ready,
    output wire                    m_frame_start,

    output wire [31:0]             status_out_samples,
    output wire [31:0]             status_overflow_count,
    output wire [31:0]             status_max_abs_word
);
  localparam int SH   = AGC_FRAC - CODE_FRAC;                  // 20
  localparam int LIM  = (1 << (OUT_W - 1 - SH));               // |code| < 2048
  localparam signed [OUT_W-1:0] OMAX = {1'b0, {(OUT_W-1){1'b1}}};
  localparam signed [OUT_W-1:0] OMIN = {1'b1, {(OUT_W-1){1'b0}}};

  logic                     v, fs;
  logic signed [OUT_W-1:0]  yi, yq;
  logic [31:0]              c_out, c_ovf, c_absmax;

  wire ovf_i = (s_iq_i >=  IN_W'(LIM)) || (s_iq_i < -IN_W'(LIM));
  wire ovf_q = (s_iq_q >=  IN_W'(LIM)) || (s_iq_q < -IN_W'(LIM));
  wire signed [OUT_W-1:0] wi = ovf_i ? (s_iq_i[IN_W-1] ? OMIN : OMAX)
                                     : (OUT_W'(s_iq_i) <<< SH);
  wire signed [OUT_W-1:0] wq = ovf_q ? (s_iq_q[IN_W-1] ? OMIN : OMAX)
                                     : (OUT_W'(s_iq_q) <<< SH);
  // MONITOR PIPELINE.  status_max_abs_word is pure debug, but computing |w| and the
  // 32-bit compare combinationally and driving a counter's CLOCK ENABLE with the result
  // put it on the critical path: FIFO read pointer -> RAMD32 -> abs -> compare -> CE,
  // 16 logic levels and -2.687 ns at 100 MHz.  The operands are registered first and the
  // comparison happens a cycle later; the final maximum is identical.
  logic [OUT_W-1:0] mon_i, mon_q;
  logic             mon_v;
  wire [OUT_W-1:0] abs_i = mon_i[OUT_W-1] ? $unsigned(-$signed(mon_i)) : mon_i;
  wire [OUT_W-1:0] abs_q = mon_q[OUT_W-1] ? $unsigned(-$signed(mon_q)) : mon_q;
  wire [OUT_W-1:0] abs_m = (abs_i > abs_q) ? abs_i : abs_q;

  wire in_fire  = s_valid & s_ready;
  wire out_fire = m_valid & m_ready;

  assign s_ready = ~v | m_ready;
  assign m_valid = v;
  assign m_iq_i  = yi;
  assign m_iq_q  = yq;
  assign m_frame_start = fs;

  always_ff @(posedge aclk) begin
    if (!aresetn) begin
      v <= 1'b0; fs <= 1'b0; yi <= '0; yq <= '0; c_out <= '0; c_ovf <= '0; c_absmax <= '0;
      mon_i <= '0; mon_q <= '0; mon_v <= 1'b0;
    end else begin
      if (out_fire) begin
        v     <= 1'b0;
        c_out <= c_out + 32'd1;
      end
      mon_v <= in_fire;
      if (in_fire) begin
        yi <= wi; yq <= wq; fs <= s_frame_start; v <= 1'b1;
        if (ovf_i | ovf_q) c_ovf <= c_ovf + 32'd1;
        mon_i <= wi; mon_q <= wq;          // registered; compared one cycle later
      end
      if (mon_v && (abs_m > c_absmax)) c_absmax <= abs_m;
    end
  end

  assign status_out_samples    = c_out;
  assign status_overflow_count = c_ovf;
  assign status_max_abs_word   = c_absmax;

endmodule

`default_nettype wire
`endif
