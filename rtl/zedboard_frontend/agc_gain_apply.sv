// agc_gain_apply
//
//     y = x * gain,  ONE SHARED REAL GAIN for I and Q (ADR-003 section 12)
//
// with the gain delivered in normalised form (u, sh): gain = u * 2^-U_FRAC * 2^-sh.
// Therefore
//
//     Y = roundTiesAway( X * U , R ),   R = IN_FRAC + U_FRAC + sh - OUT_FRAC
//
// Keeping the gain as (mantissa, exponent) instead of one wide fixed-point word
// is what lets a single 32x32 product cover the whole observed gain range
// (0.518 .. 1801 over the six golden frames) at constant relative precision.
//
// ---------------------------------------------------------------------------
// TIMING.  The first Stage-3 implementation put the whole align/round/saturate
// chain in ONE stage and missed 100 MHz by -7.354 ns: 52 logic levels and 44
// CARRY4, every violated endpoint in the design sourced from this block
// (routed, 2026-08-17).  The chain was a 65-bit conditional negate, then a
// 65-bit add of a variable-position rounding constant, then a variable shift,
// then two 65-bit SIGNED comparisons.
//
// The rewrite removes the wide carry chains rather than merely cutting them:
//
//   * `u` is positive by construction (u in (0.5,1]), so the SIGN is split off
//     the 32-bit input BEFORE the multiply.  The product is then unsigned and
//     the 65-bit negate disappears - only a 32-bit negate remains.
//   * roundTiesAway(v, R) on a non-negative v is computed as
//         ((v >> (R-1)) + 1) >> 1
//     which is identical to (v + 2^(R-1)) >> R but needs NO variable-position
//     constant and no wide add.
//   * saturation is decided on the MAGNITUDE, so the two 65-bit signed
//     comparisons become an OR of the high bits.
//
// Four stages: |x| and sign / product / align / round+saturate+sign.
// Rounding stays ties-away-from-zero on the magnitude - the same rule the
// s12/F8 quantizer and the golden `matlab_round` use - and saturation is
// explicit and COUNTED; it never wraps.  (Saturation is in fact unreachable
// through causal_agc: P[n] >= |x[n]|^2/256 bounds |y| at 16 while the Q25
// output range is +-64.  The clamp is defensive and is tested by driving this
// block directly.)
`ifndef AGC_GAIN_APPLY_SV
`define AGC_GAIN_APPLY_SV
`default_nettype none

module agc_gain_apply #(
    parameter int IN_W     = 32,
    parameter int IN_FRAC  = 28,
    parameter int U_W      = 32,
    parameter int U_FRAC   = 31,
    parameter int OUT_W    = 32,
    parameter int OUT_FRAC = 25
) (
    input  wire                    aclk,
    input  wire                    aresetn,
    input  wire                    en,

    input  wire                    in_valid,
    input  wire signed [IN_W-1:0]  in_i,
    input  wire signed [IN_W-1:0]  in_q,
    input  wire [U_W-1:0]          in_u,
    input  wire signed [7:0]       in_sh,
    input  wire                    in_frame_start,

    output wire                    out_valid,
    output wire signed [OUT_W-1:0] out_i,
    output wire signed [OUT_W-1:0] out_q,
    output wire                    out_frame_start,

    output wire                    evt_saturation,
    output wire [1:0]              evt_sat_count,     // saturated COMPONENTS: 0,1,2
    output wire                    status_shift_error
);
  localparam int MW   = IN_W + 1;                     // |x| needs one extra bit
  localparam int PW   = MW + U_W;                     // unsigned product
  localparam int BASE = IN_FRAC + U_FRAC - OUT_FRAC;  // R = BASE + sh
  localparam int SHW  = $clog2(PW);
  localparam logic [OUT_W-1:0] OUT_MAX_S = {1'b0, {(OUT_W-1){1'b1}}};   //  2^31 - 1
  localparam logic [OUT_W-1:0] OUT_MIN_S = {1'b1, {(OUT_W-1){1'b0}}};   // -2^31

  // ---- G1: split sign, take magnitude (32-bit negate only) --------------
  logic              v1, fs1, sgn_i1, sgn_q1;
  logic [MW-1:0]     mag_i1, mag_q1;
  logic signed [7:0] sh1;
  logic              bad1;
  // ---- G2: unsigned products --------------------------------------------
  logic              v2, fs2, sgn_i2, sgn_q2;
  logic [PW-1:0]     pi2, pq2;
  logic [SHW-1:0]    shamt2;
  logic              bad2;
  // ---- G3: align (variable shift by R-1) ---------------------------------
  logic              v3, fs3, sgn_i3, sgn_q3;
  logic [PW-1:0]     ai3, aq3;
  logic              bad3;
  // ---- G4: round, saturate, re-sign --------------------------------------
  logic              v4, fs4;
  logic signed [OUT_W-1:0] yi4, yq4;
  logic              sat4;
  logic [1:0]        satn4;
  logic              sticky_sh;
  logic [U_W-1:0]    in_u_reg;      // `u` held alongside the magnitude for G2

  wire signed [8:0] r_c    = $signed(9'(BASE)) + {in_sh[7], in_sh};
  wire              sh_bad = (r_c < 9'sd1) || (r_c > $signed(9'(PW)));

  function automatic [MW-1:0] absval(input signed [IN_W-1:0] v);
    absval = v[IN_W-1] ? (MW'(~v) + MW'(1)) : MW'(v);
  endfunction

  // round-to-nearest ties-away on a non-negative aligned value, then saturate
  // on the MAGNITUDE.  `a` is already >> (R-1), so this is just (a+1)>>1.
  function automatic [PW-1:0] round1(input [PW-1:0] a);
    round1 = (a + PW'(1)) >> 1;
  endfunction

  wire [PW-1:0] qi = round1(ai3);
  wire [PW-1:0] qq = round1(aq3);
  // |q| > 2^31-1 (positive) or |q| > 2^31 (negative)
  wire ovf_i = sgn_i3 ? (|qi[PW-1:OUT_W]) || (qi[OUT_W-1] && |qi[OUT_W-2:0])
                      : (|qi[PW-1:OUT_W-1]);
  wire ovf_q = sgn_q3 ? (|qq[PW-1:OUT_W]) || (qq[OUT_W-1] && |qq[OUT_W-2:0])
                      : (|qq[PW-1:OUT_W-1]);
  wire signed [OUT_W-1:0] yi_c = ovf_i ? $signed(sgn_i3 ? OUT_MIN_S : OUT_MAX_S)
                               : (sgn_i3 ? -$signed(qi[OUT_W-1:0]) : $signed(qi[OUT_W-1:0]));
  wire signed [OUT_W-1:0] yq_c = ovf_q ? $signed(sgn_q3 ? OUT_MIN_S : OUT_MAX_S)
                               : (sgn_q3 ? -$signed(qq[OUT_W-1:0]) : $signed(qq[OUT_W-1:0]));

  always_ff @(posedge aclk) begin
    if (!aresetn) begin
      v1<=0; v2<=0; v3<=0; v4<=0; fs1<=0; fs2<=0; fs3<=0; fs4<=0;
      sgn_i1<=0; sgn_q1<=0; sgn_i2<=0; sgn_q2<=0; sgn_i3<=0; sgn_q3<=0;
      mag_i1<='0; mag_q1<='0; sh1<='0; pi2<='0; pq2<='0; shamt2<='0;
      ai3<='0; aq3<='0; yi4<='0; yq4<='0; sat4<=1'b0; satn4<='0;
      bad1<=0; bad2<=0; bad3<=0; sticky_sh<=1'b0; in_u_reg<='0;
    end else if (en) begin
      // G1
      v1 <= in_valid; fs1 <= in_frame_start; sh1 <= in_sh; bad1 <= sh_bad;
      sgn_i1 <= in_i[IN_W-1];  mag_i1 <= absval(in_i);
      sgn_q1 <= in_q[IN_W-1];  mag_q1 <= absval(in_q);
      in_u_reg <= in_u;
      // G2: unsigned products; u is positive by construction
      v2 <= v1; fs2 <= fs1; sgn_i2 <= sgn_i1; sgn_q2 <= sgn_q1; bad2 <= bad1;
      pi2 <= mag_i1 * in_u_reg;
      pq2 <= mag_q1 * in_u_reg;
      shamt2 <= SHW'($signed(9'(BASE)) + {sh1[7], sh1} - 9'sd1);
      // G3: align
      v3 <= v2; fs3 <= fs2; sgn_i3 <= sgn_i2; sgn_q3 <= sgn_q2; bad3 <= bad2;
      ai3 <= pi2 >> shamt2;
      aq3 <= pq2 >> shamt2;
      // G4: round, saturate, re-sign
      v4 <= v3; fs4 <= fs3;
      yi4 <= yi_c; yq4 <= yq_c;
      sat4  <= v3 & (ovf_i | ovf_q);
      satn4 <= v3 ? ({1'b0, ovf_i} + {1'b0, ovf_q}) : 2'd0;
      if (v3 & bad3) sticky_sh <= 1'b1;
    end
  end

  assign out_valid          = v4;
  assign out_i              = yi4;
  assign out_q              = yq4;
  assign out_frame_start    = fs4;
  assign evt_saturation     = sat4;
  assign evt_sat_count      = satn4;
  assign status_shift_error = sticky_sh;

endmodule

`default_nettype wire
`endif
