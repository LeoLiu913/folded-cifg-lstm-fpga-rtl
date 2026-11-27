// s12_f8_quantizer
//
// Frozen A2 feature quantizer (ADR-003 section 14):
//
//     x_int = sat_s12( round_ties_away( x * 2^8 ) ),   codes in [-2048, +2047]
//     transported as a 16-bit sign extension of the s12 code
//
// Input is the Stage-2 replay word: signed, IN_FRAC fractional bits.  The F8
// point sits EXTRA = IN_FRAC-8 bits above the LSB, so this block rounds off
// EXTRA bits.
//
// ROUNDING IS TIES-AWAY-FROM-ZERO, matching the qualified software reference
// (`matlab_round` in analysis/python_ovsr32_frontend/ovsr32_frontend.py, which
// documents that numpy's banker's rounding is NOT equivalent).  It is
// implemented on the magnitude so positive and negative ties both move away
// from zero:
//
//     q = sign(v) * ( (|v| + 2^(EXTRA-1)) >> EXTRA )
//
// Markers and backpressure pass through unchanged; this block never reorders,
// drops or duplicates a beat.
`ifndef S12_F8_QUANTIZER_SV
`define S12_F8_QUANTIZER_SV
`default_nettype none

module s12_f8_quantizer #(
    parameter int IN_W     = 32,
    parameter int IN_FRAC  = 16,
    parameter int S12_MIN  = -2048,
    parameter int S12_MAX  =  2047
) (
    input  wire                aclk,
    input  wire                aresetn,

    input  wire [IN_W-1:0]     s_axis_tdata,
    input  wire                s_axis_tvalid,
    output wire                s_axis_tready,
    input  wire                s_axis_tlast,
    input  wire [1:0]          s_axis_tuser,

    output wire [15:0]         m_axis_tdata,     // sign-extended s12
    output wire                m_axis_tvalid,
    input  wire                m_axis_tready,
    output wire                m_axis_tlast,
    output wire [1:0]          m_axis_tuser,

    // Dedicated monitor taps.  A Block Design must NOT connect plain nets to
    // pins already part of an inferred AXIS interface: doing so silently
    // overrides them and leaves the consumer's tvalid dangling.
    output wire                mon_fire,
    output wire [15:0]         mon_tdata,
    output wire [1:0]          mon_tuser,

    output wire [31:0]         status_in_scalars,
    output wire [31:0]         status_out_features,
    output wire [31:0]         status_saturation_count
);
  localparam int EXTRA = IN_FRAC - 8;
  localparam logic [IN_W:0] HALF = (IN_W+1)'(1) << (EXTRA - 1);

  logic               sat_evt;   // saturation flag, registered on a D pin
  logic signed [15:0] q_out;
  logic               q_last;
  logic [1:0]         q_user;
  logic               q_valid;
  logic [31:0]        c_in, c_out, c_sat;

  wire in_fire  = s_axis_tvalid & s_axis_tready;
  wire out_fire = m_axis_tvalid & m_axis_tready;

  assign s_axis_tready = ~q_valid | m_axis_tready;
  assign m_axis_tvalid = q_valid;
  assign m_axis_tdata  = q_out;
  assign m_axis_tlast  = q_last;
  assign m_axis_tuser  = q_user;

  // Combinational ties-away-from-zero rounding + saturation.
  // The input must be SIGN-extended (not zero-extended) before taking the
  // magnitude, otherwise every negative value becomes huge and saturates.
  wire signed [IN_W-1:0] v     = s_axis_tdata;
  wire                   neg   = v[IN_W-1];
  wire signed [IN_W:0]   v_ext = $signed({v[IN_W-1], v});
  wire        [IN_W:0]   mag   = neg ? (IN_W+1)'(-v_ext) : (IN_W+1)'(v_ext);
  wire        [IN_W:0]   shf   = (mag + HALF) >> EXTRA;
  // shf is a magnitude; give it a sign bit before any signed comparison
  wire signed [IN_W+1:0] sgn   = neg ? -$signed({1'b0, shf}) : $signed({1'b0, shf});
  wire                   sat_hi = (sgn > $signed((IN_W+2)'(S12_MAX)));
  wire                   sat_lo = (sgn < $signed(-((IN_W+2)'(-S12_MIN))));
  wire signed [15:0]     clipped = sat_hi ?  16'sd2047 :
                                   sat_lo ? -16'sd2048 : sgn[15:0];

  always_ff @(posedge aclk) begin
    if (!aresetn) begin
      q_out <= '0; q_last <= 1'b0; q_user <= '0; q_valid <= 1'b0;
      sat_evt <= 1'b0; c_in <= '0; c_out <= '0; c_sat <= '0;
    end else begin
      if (out_fire) begin
        q_valid <= 1'b0;
        c_out   <= c_out + 32'd1;
      end
      // The saturation decision needs the full 33-bit rounded magnitude.  Driving
      // a 32-bit counter's CLOCK ENABLE from it was the critical path at 100 MHz
      // (10 CARRY4 levels into an FDRE CE pin).  Capture the flag on a D pin
      // instead and increment one cycle later - the final count is identical.
      sat_evt <= in_fire & (sat_hi | sat_lo);
      if (sat_evt) c_sat <= c_sat + 32'd1;

      if (in_fire) begin
        q_out   <= clipped;
        q_last  <= s_axis_tlast;
        q_user  <= s_axis_tuser;
        q_valid <= 1'b1;
        c_in    <= c_in + 32'd1;
      end
    end
  end

  assign mon_fire  = out_fire;
  assign mon_tdata = q_out;
  assign mon_tuser = q_user;

  assign status_in_scalars       = c_in;
  assign status_out_features     = c_out;
  assign status_saturation_count = c_sat;

endmodule

`default_nettype wire
`endif
