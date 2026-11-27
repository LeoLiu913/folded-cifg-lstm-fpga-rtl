// agc_rsqrt
//
//     gain = 1 / sqrt(P)   ->   (u, sh)   with   gain = u * 2^-U_FRAC * 2^-sh
//
// SEGMENTED QUADRATIC ROM over the normalised mantissa.  P is written as
// P_int = M * 2^(2e) with M in [2^B, 2^(B+2)) - an EVEN exponent, so no sqrt(2)
// correction multiply is needed.  m = M/2^B in [1,4) is split into 2^IDX equal
// segments and d is the remaining DELTA = B+2-IDX bits:
//
//     inner = C1 + roundTiesAway(C2 * d, S2)
//     u     = C0 + roundTiesAway(inner * d, S1)
//     sh    = e + (B - PWR_FRAC)/2
//
// Rounding is ties-away-from-zero ON THE MAGNITUDE, matching rnd_shift() in
// analysis/stage3_agc_fixed_point/agc_bit_true.py.  `inner` is negative (1/sqrt
// is decreasing), so an arithmetic shift alone would round the wrong way on an
// exact tie and break bit-exactness against the software model.
//
// WHY QUADRATIC.  The segment width in m is 2^(2-IDX) regardless of B, so the
// interpolation error is ~0.015*w^3 for degree 2 against ~0.094*w^2 for degree 1.
// Measured over the observed P range (analysis/stage3_agc_fixed_point):
//
//   poly2  2^10     768 entries     58,368 ROM bits  2 mults  1.42e-09 (29.4 bit)
//   poly1  2^15  24,576 entries  1,400,832 ROM bits  1 mult   1.89e-09 (29.0 bit)
//   newton1 2^12  3,072 entries    153,600 ROM bits  3 mults  3.50e-07 (21.4 bit)
//
// i.e. equal accuracy for 24x less ROM than linear interpolation, and far better
// accuracy than one Newton step of comparable cost.  A correctly rounded
// digit-recurrence rsqrt was also modelled: exact, but two ~32-stage dependent
// pipelines, and it buys nothing downstream (both give 0/73,440).
//
// B (mantissa width), NOT the segment count, is the dominant error term - it
// truncates P before the polynomial ever runs.  B=20 caps the whole AGC at 21
// bits; B=30 reaches 30.5, beyond which U_FRAC=31 takes over.
`ifndef AGC_RSQRT_SV
`define AGC_RSQRT_SV
`default_nettype none

module agc_rsqrt #(
    parameter int PWR_W    = 44,
    parameter int PWR_FRAC = 36,
    parameter int MANT_B   = 30,     // must be even
    parameter int U_FRAC   = 31,
    parameter int IDX_BITS = 10,
    parameter int C0_W     = 32,
    parameter int C1_W     = 25,
    parameter int C2_W     = 19,
    parameter int S1       = 24,
    parameter int S2       = 24,
    parameter     ROM_FILE = "agc_rsqrt_rom.mem"
) (
    input  wire                aclk,
    input  wire                aresetn,
    input  wire                en,

    input  wire                in_valid,
    input  wire [PWR_W-1:0]    in_p,

    output wire                out_valid,
    output wire [U_FRAC:0]     out_u,          // u in (0.5, 1], U_FRAC fractional bits
    output wire signed [7:0]   out_sh,

    output wire                status_range_error,
    output wire [U_FRAC:0]     status_u_min,
    output wire [U_FRAC:0]     status_u_max
);
  localparam int MW    = MANT_B + 2;                              // 32
  localparam int DELTA = MANT_B + 2 - IDX_BITS;                   // 22
  localparam int SEGS  = (1 << IDX_BITS) - (1 << (IDX_BITS-2));   // 768
  localparam int FIRST = 1 << (IDX_BITS-2);                       // 256
  localparam int ROM_W = C0_W + C1_W + C2_W;                      // 76
  localparam int PADW  = PWR_W + MANT_B;                          // 74
  localparam int SHW   = $clog2(PADW+1);
  localparam int P1W   = C2_W + DELTA + 1;                        // C2*d, signed
  localparam int P2W   = C1_W + 1 + DELTA + 1;                    // inner*d, signed

  (* rom_style = "block" *) logic [ROM_W-1:0] rom [0:SEGS-1];
  initial $readmemh(ROM_FILE, rom);

  function automatic [6:0] msb_index(input [PWR_W-1:0] v);
    msb_index = 7'd0;
    for (int b = PWR_W-1; b >= 0; b--)
      if (v[b]) begin msb_index = 7'(b); break; end
  endfunction

  // round-to-nearest, ties AWAY FROM ZERO, on a signed value (matches rnd_shift)
  function automatic signed [63:0] rnd_away(input signed [63:0] v, input int s);
    logic [63:0] m;
    begin
      m = v[63] ? (~v + 64'd1) : v;
      m = (m + (64'd1 << (s-1))) >> s;
      rnd_away = v[63] ? -$signed(m) : $signed(m);
    end
  endfunction

  logic              v0, v1, v2, v3, v4, v5, v6, v7, v8;
  logic [6:0]        k0;
  logic [PWR_W-1:0]  p0;
  logic signed [7:0] sh1, sh2, sh3, sh4, sh5, sh6, sh7, sh8;
  logic [SHW-1:0]    shamt1;
  logic [PADW-1:0]   pad1;
  logic [MW-1:0]     m2;
  logic [DELTA-1:0]  d3, d4, d5, d6;
  logic [ROM_W-1:0]  rq;
  logic [C0_W-1:0]          c0_4, c0_5, c0_6, c0_7;
  logic signed [C1_W-1:0]   c1_4, c1_5;
  logic signed [C2_W-1:0]   c2_4;
  logic signed [P1W-1:0]    p1_5;
  logic signed [C1_W:0]     inner6;
  logic signed [P2W-1:0]    p2_7;
  logic [U_FRAC:0]          u8, u_lo, u_hi;
  logic                     sticky_range;

  wire signed [7:0] e_c   = $signed(8'(k0) - 8'(MANT_B)) >>> 1;   // floor((k-B)/2)
  wire signed [7:0] sh_c  = e_c + $signed(8'((MANT_B - PWR_FRAC)/2));
  // M = ({P, B zeros}) >> (B + 2e): one right shift covers both shift directions
  wire signed [8:0] amt_c = $signed(9'(MANT_B)) + {e_c[7], e_c, 1'b0};
  wire              amt_bad = (amt_c < 0) || (amt_c > $signed(9'(PADW)));
  wire [PADW-1:0]   shifted = pad1 >> shamt1;
  wire              m_bad   = (|shifted[PADW-1:MW]) || (~shifted[MW-1] & ~shifted[MW-2]);

  wire signed [63:0] p1_r = rnd_away({{(64-P1W){p1_5[P1W-1]}}, p1_5}, S2);
  wire signed [63:0] p2_r = rnd_away({{(64-P2W){p2_7[P2W-1]}}, p2_7}, S1);
  wire signed [C0_W+1:0] u_sum = $signed({2'b0, c0_7}) + (C0_W+2)'(p2_r);

  always_ff @(posedge aclk) begin
    if (!aresetn) begin
      v0<=0; v1<=0; v2<=0; v3<=0; v4<=0; v5<=0; v6<=0; v7<=0; v8<=0;
      k0<='0; p0<='0; sh1<='0; sh2<='0; sh3<='0; sh4<='0; sh5<='0; sh6<='0;
      sh7<='0; sh8<='0; shamt1<='0; pad1<='0; m2<='0;
      d3<='0; d4<='0; d5<='0; d6<='0; rq<='0;
      c0_4<='0; c0_5<='0; c0_6<='0; c0_7<='0; c1_4<='0; c1_5<='0; c2_4<='0;
      p1_5<='0; inner6<='0; p2_7<='0; u8<='0;
      sticky_range<=1'b0; u_lo<='1; u_hi<='0;
    end else if (en) begin
      // N0: leading-one detect
      v0 <= in_valid; p0 <= in_p; k0 <= msb_index(in_p);
      // N1: exponent, shift amount, zero-extended P
      v1 <= v0; sh1 <= sh_c;
      shamt1 <= amt_bad ? SHW'(0) : SHW'(amt_c[SHW-1:0]);
      pad1   <= {p0, {MANT_B{1'b0}}};
      if (v0 && amt_bad) sticky_range <= 1'b1;
      // N2: normalised mantissa M in [2^B, 2^(B+2))
      v2 <= v1; sh2 <= sh1; m2 <= shifted[MW-1:0];
      if (v1 && m_bad) sticky_range <= 1'b1;
      // N3: ROM read
      v3 <= v2; sh3 <= sh2; d3 <= m2[DELTA-1:0];
      rq <= rom[m2[MW-1:DELTA] - IDX_BITS'(FIRST)];
      // N4: unpack {C0, C1, C2}
      v4 <= v3; sh4 <= sh3; d4 <= d3;
      c0_4 <= rq[ROM_W-1 -: C0_W];
      c1_4 <= $signed(rq[C2_W +: C1_W]);
      c2_4 <= $signed(rq[C2_W-1:0]);
      // N5: C2 * d
      v5 <= v4; sh5 <= sh4; d5 <= d4; c0_5 <= c0_4; c1_5 <= c1_4;
      p1_5 <= c2_4 * $signed({1'b0, d4});
      // N6: inner = C1 + roundTiesAway(C2*d, S2)
      v6 <= v5; sh6 <= sh5; d6 <= d5; c0_6 <= c0_5;
      inner6 <= $signed({c1_5[C1_W-1], c1_5}) + (C1_W+1)'(p1_r);
      // N7: inner * d
      v7 <= v6; sh7 <= sh6; c0_7 <= c0_6;
      p2_7 <= inner6 * $signed({1'b0, d6});
      // N8: u = C0 + roundTiesAway(inner*d, S1)
      v8 <= v7; sh8 <= sh7;
      u8 <= u_sum[U_FRAC:0];
      if (v8) begin
        if (u8 < u_lo) u_lo <= u8;
        if (u8 > u_hi) u_hi <= u8;
      end
    end
  end

  assign out_valid          = v8;
  assign out_u              = u8;
  assign out_sh             = sh8;
  assign status_range_error = sticky_range;
  assign status_u_min       = u_lo;
  assign status_u_max       = u_hi;

endmodule

`default_nettype wire
`endif
