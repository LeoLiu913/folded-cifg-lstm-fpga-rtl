// agc_power_estimator
//
// Causal running-power state of the frozen AGC contract (ADR-003 section 12):
//
//     P = max(|x[0]|^2, FLOOR)                       <- acquisition init
//     P = max( P + (|x[n]|^2 - P)/256, FLOOR )       <- every sample, alpha = 2^-8
//
// and the ORDERING that matters: the gain of sample n uses the UPDATED P of
// sample n, so `p_out` is presented together with `out_valid` for that sample.
//
// FIRST-SAMPLE FIXED POINT.  The reference initialises P from |x[0]|^2 and then
// the loop consumes x[0] AGAIN, so the first recurrence is a fixed point:
// (1-a)|x0|^2 + a|x0|^2 = |x0|^2.  Reproduced here by selecting
// p_init = max(x2, FLOOR) instead of the stored state when `in_acq_first` is set.
//
// ERROR-FEEDBACK RECURSION.  P[n] = (255/256)P[n-1] + (1/256)|x[n]|^2 has DC gain
// 256 against a per-step rounding error, so a plain truncating `P += (e-P)>>8`
// drifts by up to 256 LSB.  The 8 bits the shift discards are carried into the
// next step, bounding the accumulated error at ~3 LSB for any frame length:
//
//     T = X2 - P + r ;  q = T >>> 8 ;  r = T[7:0] ;  P = max(P + q, FLOOR)
//
// This is a fixed-point IMPLEMENTATION choice - ADR-003 section 19 leaves the AGC
// power width and its rounding open.  It is not an architectural change.
//
// Pipeline: E1/E2 square, E3 energy, R0 difference, R1 state update.  `en` is a
// global stall: when it is low every register holds, so nothing is lost,
// duplicated or reordered.  R0/R1 are fed at most every OTHER enabled cycle
// (enforced by causal_agc), which keeps the feedback loop at one 44-bit adder
// per clock instead of two in series.  A violation is flagged, never ignored.
`ifndef AGC_POWER_ESTIMATOR_SV
`define AGC_POWER_ESTIMATOR_SV
`default_nettype none

module agc_power_estimator #(
    parameter int IN_W       = 32,
    parameter int IN_FRAC    = 28,
    parameter int PWR_W      = 44,
    parameter int PWR_FRAC   = 36,
    parameter int ALPHA_SH   = 8,
    parameter longint unsigned P_FLOOR = 687     // round(1e-8 * 2^36)
) (
    input  wire                   aclk,
    input  wire                   aresetn,
    input  wire                   en,

    input  wire                   in_valid,
    input  wire signed [IN_W-1:0] in_i,
    input  wire signed [IN_W-1:0] in_q,
    input  wire                   in_acq_first,

    output wire                   out_valid,
    output wire [PWR_W-1:0]       p_out,          // UPDATED P of this sample

    output wire                   evt_floor_clamp,
    output wire                   status_energy_overflow,
    output wire                   status_spacing_error,
    output wire [PWR_W-1:0]       status_p_min,
    output wire [PWR_W-1:0]       status_p_max,
    output wire [31:0]            status_updates
);
  localparam int PROD_W = 2*IN_W;                       // 64
  localparam int SUM_W  = PROD_W + 1;                   // 65
  localparam int E_SH   = 2*IN_FRAC - PWR_FRAC;         // 20 bits dropped
  localparam int TW     = PWR_W + 2;                    // signed difference width

  logic              v1, v2, v3, v4, v5;
  logic              f1, f2, f3;
  logic [PROD_W-1:0] sq_i, sq_q;
  logic [SUM_W-1:0]  e2;
  logic [PWR_W-1:0]  x2, p_init;
  logic signed [TW-1:0] t;
  logic [PWR_W-1:0]  p_base;
  logic [PWR_W-1:0]  p_state, p_reg;
  logic [ALPHA_SH-1:0] r_state;
  logic              clamp_evt, sticky_ovf, sticky_space;
  logic [PWR_W-1:0]  p_lo, p_hi;
  logic [31:0]       c_upd;

  // E3 combinational: round the exact product down to PWR_FRAC fractional bits
  wire [SUM_W-1:0] e2_rnd  = e2 + (SUM_W'(1) << (E_SH-1));
  wire [SUM_W-1:0] e2_shf  = e2_rnd >> E_SH;
  wire             e_ovf   = |e2_shf[SUM_W-1:PWR_W];
  wire [PWR_W-1:0] x2_c    = e2_shf[PWR_W-1:0];

  // R0 combinational: which base state this sample updates from
  wire [PWR_W-1:0]     base_c = f3 ? p_init : p_state;
  wire [ALPHA_SH-1:0]  res_c  = f3 ? {ALPHA_SH{1'b0}} : r_state;
  wire signed [TW-1:0] t_c    = $signed({{(TW-PWR_W){1'b0}}, x2})
                              - $signed({{(TW-PWR_W){1'b0}}, base_c})
                              + $signed({{(TW-ALPHA_SH){1'b0}}, res_c});

  // R1 combinational: q = t >>> 8 (arithmetic, floor toward -inf)
  wire signed [TW-1:0]   q_shift = t >>> ALPHA_SH;
  wire signed [TW:0]     p_next  = $signed({{(TW+1-PWR_W){1'b0}}, p_base})
                                 + {q_shift[TW-1], q_shift};
  wire                   below   = (p_next < $signed({{(TW+1-PWR_W){1'b0}}, PWR_W'(P_FLOOR)}));

  always_ff @(posedge aclk) begin
    if (!aresetn) begin
      v1 <= 1'b0; v2 <= 1'b0; v3 <= 1'b0; v4 <= 1'b0; v5 <= 1'b0;
      f1 <= 1'b0; f2 <= 1'b0; f3 <= 1'b0;
      sq_i <= '0; sq_q <= '0; e2 <= '0; x2 <= '0; p_init <= '0;
      t <= '0; p_base <= '0;
      p_state <= PWR_W'(P_FLOOR); r_state <= '0; p_reg <= '0;
      clamp_evt <= 1'b0; sticky_ovf <= 1'b0; sticky_space <= 1'b0;
      c_upd <= '0; p_lo <= '1; p_hi <= '0;
    end else if (en) begin
      // ---- E1: exact squares -------------------------------------------
      v1 <= in_valid; f1 <= in_acq_first;
      sq_i <= $unsigned(PROD_W'(in_i) * PROD_W'(in_i));
      sq_q <= $unsigned(PROD_W'(in_q) * PROD_W'(in_q));
      // ---- E2: |x|^2 ----------------------------------------------------
      v2 <= v1; f2 <= f1;
      e2 <= {1'b0, sq_i} + {1'b0, sq_q};
      // ---- E3: energy at PWR_FRAC + candidate acquisition value ---------
      v3 <= v2; f3 <= f2;
      x2     <= x2_c;
      p_init <= (x2_c >= PWR_W'(P_FLOOR)) ? x2_c : PWR_W'(P_FLOOR);
      if (v2 && e_ovf) sticky_ovf <= 1'b1;
      // ---- R0: difference (reads the state) -----------------------------
      v4 <= v3;
      p_base <= base_c;
      t      <= t_c;
      if (v3 && v4) sticky_space <= 1'b1;   // two updates back to back: illegal
      // ---- R1: state update (writes the state) --------------------------
      v5        <= v4;
      clamp_evt <= 1'b0;
      if (v4) begin
        c_upd <= c_upd + 32'd1;
        if (below) begin
          p_state <= PWR_W'(P_FLOOR); r_state <= '0;
          p_reg   <= PWR_W'(P_FLOOR); clamp_evt <= 1'b1;
        end else begin
          p_state <= p_next[PWR_W-1:0]; r_state <= t[ALPHA_SH-1:0];
          p_reg   <= p_next[PWR_W-1:0];
        end
      end
      // ---- cheap range audit on the value handed to the rsqrt -----------
      if (v5) begin
        if (p_reg < p_lo) p_lo <= p_reg;
        if (p_reg > p_hi) p_hi <= p_reg;
      end
    end
  end

  assign out_valid              = v5;
  assign p_out                  = p_reg;
  assign evt_floor_clamp        = clamp_evt;
  assign status_energy_overflow = sticky_ovf;
  assign status_spacing_error   = sticky_space;
  assign status_p_min           = p_lo;
  assign status_p_max           = p_hi;
  assign status_updates         = c_upd;

endmodule

`default_nettype wire
`endif
