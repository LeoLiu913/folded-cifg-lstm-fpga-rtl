// causal_agc
//
//   model-rate pre-AGC complex IQ  ->  causal running-power AGC  ->  post-AGC IQ
//
// Composes the three functional blocks and owns the handshake, the sample
// delay line and the observability.  It contains no arithmetic of its own.
//
//     agc_power_estimator   P recursion + acquisition initialisation  (5 cycles)
//     agc_rsqrt             gain = 1/sqrt(P) as (u, sh)               (9 cycles)
//     agc_gain_apply        y = x * gain, round, saturate             (2 cycles)
//                                                          total latency 16
//
// LIFECYCLE SEPARATION (ADR-003 sections 12 and 15).  `acq_arm` and the D48
// frame origin are DIFFERENT events with different state ownership:
//
//     acq_arm          -> initialises the AGC running power P
//     frame_start      -> D48/neural frame origin; propagates to the NN, and
//                         DOES NOT touch P
//
// They are separate ports precisely so the ADR-003 continuous-state policy stays
// implementable without an RTL change.  The Stage-3 qualification dataset drives
// them together only because the six OVSR32 golden frames are independently
// generated files whose software AGC starts from a fresh acquisition state per
// frame (AGC_CONTRACT.json / qualification_dataset_reset_policy).
//
// FLOW CONTROL.  `en` is a global stall derived from downstream readiness: when
// the output beat cannot be consumed every register in every sub-block holds, so
// nothing is dropped, duplicated or reordered.  Input acceptance is additionally
// limited to one sample per TWO enabled cycles, which is what keeps the P
// feedback loop at a single 44-bit adder per clock.  That is 50 MS/s sustained
// against the 7.68 MS/s model rate - a 6.5x margin - and the estimator raises a
// sticky spacing_error if the rule is ever violated.
`ifndef CAUSAL_AGC_SV
`define CAUSAL_AGC_SV
`default_nettype none

module causal_agc #(
    parameter int IN_W     = 32,
    parameter int IN_FRAC  = 28,
    parameter int OUT_W    = 32,
    parameter int OUT_FRAC = 25,
    parameter int PWR_W    = 44,
    parameter int PWR_FRAC = 36,
    parameter int MANT_B   = 30,
    parameter int U_FRAC   = 31,
    parameter int IDX_BITS = 10,
    parameter longint unsigned P_FLOOR = 687,
    parameter     ROM_FILE = "agc_rsqrt_rom.mem"
) (
    input  wire                    aclk,
    input  wire                    aresetn,

    // host control: acquisition initialisation of the AGC running power.
    // Edge-detected; SEPARATE from the D48 frame origin on purpose.
    input  wire                    acq_arm,

    // pre-AGC model-rate complex IQ in
    input  wire signed [IN_W-1:0]  s_iq_i,
    input  wire signed [IN_W-1:0]  s_iq_q,
    input  wire                    s_iq_valid,
    output wire                    s_iq_ready,
    input  wire                    s_iq_frame_start,

    // post-AGC model-rate complex IQ out
    output wire signed [OUT_W-1:0] m_iq_i,
    output wire signed [OUT_W-1:0] m_iq_q,
    output wire                    m_iq_valid,
    input  wire                    m_iq_ready,
    output wire                    m_iq_frame_start,

    // signature tap (dedicated pins: never tap an inferred interface)
    output wire                    mon_fire,
    output wire signed [OUT_W-1:0] mon_i,
    output wire signed [OUT_W-1:0] mon_q,
    output wire                    mon_frame_start,

    output wire [31:0]             status_in_samples,
    output wire [31:0]             status_out_samples,
    output wire [31:0]             status_acq_resets,
    output wire [31:0]             status_state_updates,
    output wire [31:0]             status_floor_clamps,
    output wire [31:0]             status_out_saturations,
    output wire [31:0]             status_p_min_q24,
    output wire [31:0]             status_p_max_q24,
    output wire [31:0]             status_u_min,
    output wire [31:0]             status_u_max,
    output wire                    status_energy_overflow,
    output wire                    status_spacing_error,
    output wire                    status_rsqrt_range_error,
    output wire                    status_shift_error,
    output wire                    status_saturation_sticky,
    output wire                    status_align_error
);
  localparam int PE_LAT  = 5;                  // agc_power_estimator
  localparam int RS_LAT  = 9;                  // agc_rsqrt
  localparam int DLY     = PE_LAT + RS_LAT;    // sample delay into agc_gain_apply
  localparam int DW      = 2*IN_W + 1;         // {i, q, frame_start}

  // ---------------- handshake -------------------------------------------
  wire                 ga_valid;
  wire                 en = ~ga_valid | m_iq_ready;
  logic                gap;
  wire                 accept = s_iq_valid & s_iq_ready;

  assign s_iq_ready = en & ~gap;

  // ---------------- acquisition arming -----------------------------------
  logic acq_q, pending_acq;
  logic [31:0] c_acq;
  wire  acq_pulse = acq_arm & ~acq_q;
  wire  acq_first = accept & pending_acq;

  always_ff @(posedge aclk) begin
    if (!aresetn) begin
      acq_q <= 1'b0; pending_acq <= 1'b0; c_acq <= '0;
    end else begin
      acq_q <= acq_arm;                                    // NOT gated by en:
      if (acq_pulse) begin                                 // the host may pulse
        pending_acq <= 1'b1;                               // while stalled
        c_acq       <= c_acq + 32'd1;
      end else if (acq_first) begin
        pending_acq <= 1'b0;
      end
    end
  end

  // ---------------- sample delay line ------------------------------------
  logic [DW-1:0] dly [0:DLY-1];
  logic          dly_v [0:DLY-1];

  always_ff @(posedge aclk) begin
    if (!aresetn) begin
      for (int k = 0; k < DLY; k++) begin dly[k] <= '0; dly_v[k] <= 1'b0; end
    end else if (en) begin
      dly[0]   <= {s_iq_i, s_iq_q, s_iq_frame_start};
      dly_v[0] <= accept;
      for (int k = 1; k < DLY; k++) begin
        dly[k]   <= dly[k-1];
        dly_v[k] <= dly_v[k-1];
      end
    end
  end

  // ---------------- blocks -----------------------------------------------
  wire              pe_valid, pe_clamp;
  wire [PWR_W-1:0]  pe_p, pe_pmin, pe_pmax;

  agc_power_estimator #(
      .IN_W(IN_W), .IN_FRAC(IN_FRAC), .PWR_W(PWR_W), .PWR_FRAC(PWR_FRAC),
      .P_FLOOR(P_FLOOR)
  ) u_power (
      .aclk(aclk), .aresetn(aresetn), .en(en),
      .in_valid(accept), .in_i(s_iq_i), .in_q(s_iq_q), .in_acq_first(acq_first),
      .out_valid(pe_valid), .p_out(pe_p),
      .evt_floor_clamp(pe_clamp),
      .status_energy_overflow(status_energy_overflow),
      .status_spacing_error(status_spacing_error),
      .status_p_min(pe_pmin), .status_p_max(pe_pmax),
      .status_updates(status_state_updates)
  );

  wire              rs_valid;
  wire [U_FRAC:0]   rs_u, rs_umin, rs_umax;
  wire signed [7:0] rs_sh;

  agc_rsqrt #(
      .PWR_W(PWR_W), .PWR_FRAC(PWR_FRAC), .MANT_B(MANT_B), .U_FRAC(U_FRAC),
      .IDX_BITS(IDX_BITS), .ROM_FILE(ROM_FILE)
  ) u_rsqrt (
      .aclk(aclk), .aresetn(aresetn), .en(en),
      .in_valid(pe_valid), .in_p(pe_p),
      .out_valid(rs_valid), .out_u(rs_u), .out_sh(rs_sh),
      .status_range_error(status_rsqrt_range_error),
      .status_u_min(rs_umin), .status_u_max(rs_umax)
  );

  wire [DW-1:0] tail = dly[DLY-1];
  wire          sat_evt;
  wire [1:0]    sat_n;

  agc_gain_apply #(
      .IN_W(IN_W), .IN_FRAC(IN_FRAC), .U_W(U_FRAC+1), .U_FRAC(U_FRAC),
      .OUT_W(OUT_W), .OUT_FRAC(OUT_FRAC)
  ) u_gain (
      .aclk(aclk), .aresetn(aresetn), .en(en),
      .in_valid(rs_valid),
      .in_i(tail[DW-1 -: IN_W]), .in_q(tail[IN_W:1]),
      .in_u(rs_u), .in_sh(rs_sh), .in_frame_start(tail[0]),
      .out_valid(ga_valid), .out_i(m_iq_i), .out_q(m_iq_q),
      .out_frame_start(m_iq_frame_start),
      .evt_saturation(sat_evt), .evt_sat_count(sat_n),
      .status_shift_error(status_shift_error)
  );

  // ---------------- counters ---------------------------------------------
  logic [31:0] c_in, c_out, c_clamp, c_sat;
  logic        sticky_sat, sticky_align;
  wire         out_fire = m_iq_valid & m_iq_ready;

  always_ff @(posedge aclk) begin
    if (!aresetn) begin
      c_in <= '0; c_out <= '0; c_clamp <= '0; c_sat <= '0;
      sticky_sat <= 1'b0; sticky_align <= 1'b0; gap <= 1'b0;
    end else begin
      if (en) gap <= accept;
      if (accept)   c_in    <= c_in + 32'd1;
      if (out_fire) c_out   <= c_out + 32'd1;
      if (en & pe_clamp) c_clamp <= c_clamp + 32'd1;
      if (en & sat_evt) begin
        c_sat      <= c_sat + 32'(sat_n);      // sat_n counts COMPONENTS: 0, 1 or 2
        sticky_sat <= 1'b1;
      end
      // the delayed sample and the gain it is about to be multiplied by must
      // belong to the same input sample; prove it rather than assume it
      if (en & (dly_v[DLY-1] ^ rs_valid)) sticky_align <= 1'b1;
    end
  end

  assign m_iq_valid              = ga_valid;
  assign mon_fire                = out_fire;
  assign mon_i                   = m_iq_i;
  assign mon_q                   = m_iq_q;
  assign mon_frame_start         = m_iq_frame_start;

  assign status_in_samples       = c_in;
  assign status_out_samples      = c_out;
  assign status_acq_resets       = c_acq;
  assign status_floor_clamps     = c_clamp;
  assign status_out_saturations  = c_sat;
  // P is PWR_FRAC-fractional; report it shifted to 24 fractional bits so the
  // whole observed range fits one 32-bit GPIO word.
  assign status_p_min_q24        = 32'(pe_pmin >> (PWR_FRAC-24));
  assign status_p_max_q24        = 32'(pe_pmax >> (PWR_FRAC-24));
  assign status_u_min            = 32'(rs_umin);
  assign status_u_max            = 32'(rs_umax);
  assign status_saturation_sticky= sticky_sat;
  assign status_align_error      = sticky_align;

endmodule

`default_nettype wire
`endif
