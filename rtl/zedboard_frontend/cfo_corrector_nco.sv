`timescale 1ns/1ps
// cfo_corrector_nco.sv
// Pre-SRRC coarse-CFO corrector / NCO -- first RTL candidate.
//
// Implements, bit-for-bit, the Gate-A numerical point frozen in
//   reports/architecture/NCO_FIXED_POINT_QUALIFICATION.md
//   artifacts/nco_fixed_point_golden/NCO_CANDIDATE_CONTRACT.json
//
//   phase accumulator P      = 36 bits, modulo 2^36
//   phase -> sin/cos         = full-turn LUT (4096) + linear interpolation
//   LUT address              = phase[35:24]      (12 bits)
//   interpolation fraction   = phase[23:12]      (12 bits; phase[11:0] discarded)
//   sin/cos                  = signed 18-bit, scale 2^17
//   cos[k]                   = sin[(k+1024) mod 4096]   (verified exact)
//   rotation                 = Iout = I*cos + Q*sin ; Qout = Q*cos - I*sin
//   output                   = signed 14-bit, SAME binary scale as the input,
//                              round-half-up by 17 then saturate
//
// State policy is the ACCEPTED ADR-003 contract:
//   * phase is continuous; a valid command changes only the increment;
//   * FRAME_START / FRAME_END have NO effect on phase or increment;
//   * only system reset clears phase/increment;
//   * the block receives an ALREADY-ACCEPTED increment. Estimator validity /
//     quality policy is external and is deliberately not implemented here.
//
// NOTE: the s12 input encoding and s14 output are the QUALIFICATION numerical
// point. They are NOT the permanent platform_iq_axis ABI, which ADR-003 leaves
// open.
`include "nco_rom_path.svh"
`ifndef CFO_CORRECTOR_NCO_SV
`define CFO_CORRECTOR_NCO_SV

module cfo_corrector_nco #(
    parameter int P_BITS    = 36,   // phase accumulator width
    parameter int ADDR_BITS = 12,   // full-turn LUT address bits
    parameter int FRAC_BITS = 12,   // retained interpolation fraction bits
    parameter int AMP_BITS  = 18,   // sin/cos width, scale 2^(AMP_BITS-1)
    parameter int IN_BITS   = 12,   // valid input sample width
    parameter int OUT_BITS  = 14    // output width, same binary scale as input
)(
    input  logic                        clk,
    input  logic                        rst_n,

    // ---- accepted CFO command (already quantized and already validated) ----
    input  logic signed [P_BITS-1:0]    cmd_increment,
    input  logic                        cmd_valid,

    // ---- input sample stream ----------------------------------------------
    input  logic                        s_valid,
    output logic                        s_ready,
    input  logic signed [IN_BITS-1:0]   s_i,
    input  logic signed [IN_BITS-1:0]   s_q,
    input  logic                        s_frame_start,
    input  logic                        s_frame_end,

    // ---- corrected output stream ------------------------------------------
    output logic                        m_valid,
    input  logic                        m_ready,
    output logic signed [OUT_BITS-1:0]  m_i,
    output logic signed [OUT_BITS-1:0]  m_q,
    output logic                        m_frame_start,
    output logic                        m_frame_end,

    // ---- observability (no effect on arithmetic) ---------------------------
    output logic [P_BITS-1:0]           phase_code_o,
    output logic signed [P_BITS-1:0]    active_increment_o
);

  localparam int SHIFT      = P_BITS - ADDR_BITS;         // 24
  localparam int SIZE       = 1 << ADDR_BITS;             // 4096
  localparam int BANK_DEPTH = SIZE / 2;                   // 2048
  localparam int JW         = ADDR_BITS - 1;              // bank index width 11
  localparam int JQ_OFFSET  = SIZE / 8;                   // +1024 in addr == +512 in j
  localparam int PROD_W     = IN_BITS + AMP_BITS;         // 30
  localparam int ACC_W      = PROD_W + 1;                 // 31
  localparam int OUT_SHIFT  = AMP_BITS - 1;               // 17

  localparam logic signed [AMP_BITS+1:0] AMP_MAX =  (1 <<< (AMP_BITS-1)) - 1;
  localparam logic signed [AMP_BITS+1:0] AMP_MIN = -(1 <<< (AMP_BITS-1));
  localparam logic signed [ACC_W:0]      OUT_MAX =  (1 <<< (OUT_BITS-1)) - 1;
  localparam logic signed [ACC_W:0]      OUT_MIN = -(1 <<< (OUT_BITS-1));

  // =======================================================================
  // Pipeline flow control: a single global stall.  When the output stage
  // holds a beat the sink will not take, the entire pipeline freezes, so an
  // accepted sample always keeps the phase it was accepted with.
  // =======================================================================
  logic pipe_en, sample_fire;
  assign pipe_en     = !(m_valid && !m_ready);
  assign s_ready     = pipe_en;
  assign sample_fire = s_valid && s_ready;

  // =======================================================================
  // Phase accumulator and command handling
  // =======================================================================
  logic [P_BITS-1:0]        phase_code;
  logic signed [P_BITS-1:0] active_inc, pending_inc;
  logic                     pending_valid;
  logic signed [P_BITS-1:0] next_inc;

  // latest valid pending command wins; a command arriving with a sample takes
  // effect on that sample's phase advance (sample n itself keeps phase[n]).
  always_comb begin
    if (cmd_valid)          next_inc = cmd_increment;
    else if (pending_valid) next_inc = pending_inc;
    else                    next_inc = active_inc;
  end

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      phase_code    <= '0;
      active_inc    <= '0;
      pending_inc   <= '0;
      pending_valid <= 1'b0;
    end else begin
      if (sample_fire) begin
        phase_code    <= phase_code + next_inc;   // natural modulo 2^P_BITS
        active_inc    <= next_inc;
        pending_valid <= 1'b0;
      end else if (cmd_valid) begin
        pending_inc   <= cmd_increment;
        pending_valid <= 1'b1;
      end
    end
  end

  assign phase_code_o       = phase_code;
  assign active_increment_o = active_inc;

  // =======================================================================
  // Stage 0 : address generation from the phase of the accepted sample
  // =======================================================================
  logic [ADDR_BITS-1:0] addr;
  logic [FRAC_BITS-1:0] frac;
  logic                 par;
  logic [JW-1:0]        j_idx, jq_idx;

  assign addr   = phase_code[P_BITS-1 -: ADDR_BITS];   // phase[35:24]
  assign frac   = phase_code[SHIFT-1 -: FRAC_BITS];    // phase[23:12]
  assign par    = addr[0];
  assign j_idx  = addr[ADDR_BITS-1:1];
  assign jq_idx = j_idx + JQ_OFFSET[JW-1:0];           // +512, wraps mod 2048

  // ROM port addresses:
  //   port A pair -> sin[addr], sin[addr+1]
  //   port B pair -> cos[addr], cos[addr+1]  (= sin[addr+1024], sin[addr+1025])
  logic [JW-1:0] eA_addr, oA_addr, eB_addr, oB_addr;
  assign eA_addr = par ? (j_idx  + 1'b1) : j_idx;
  assign oA_addr = j_idx;
  assign eB_addr = par ? (jq_idx + 1'b1) : jq_idx;
  assign oB_addr = jq_idx;

  logic signed [AMP_BITS-1:0] e_qa, e_qb, o_qa, o_qb;

  nco_sine_bank #(.BANK(0), .DEPTH(BANK_DEPTH), .AMP_BITS(AMP_BITS)) u_even (
      .clk(clk), .en(pipe_en), .addr_a(eA_addr), .addr_b(eB_addr),
      .q_a(e_qa), .q_b(e_qb));
  nco_sine_bank #(.BANK(1), .DEPTH(BANK_DEPTH), .AMP_BITS(AMP_BITS)) u_odd (
      .clk(clk), .en(pipe_en), .addr_a(oA_addr), .addr_b(oB_addr),
      .q_a(o_qa), .q_b(o_qb));

  // =======================================================================
  // Stage 1 : ROM output alignment
  // =======================================================================
  logic                      v1, par1, fs1, fe1;
  logic [FRAC_BITS-1:0]      frac1;
  logic signed [IN_BITS-1:0] i1, q1;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      v1 <= 1'b0; par1 <= 1'b0; frac1 <= '0; i1 <= '0; q1 <= '0;
      fs1 <= 1'b0; fe1 <= 1'b0;
    end else if (pipe_en) begin
      v1    <= sample_fire;
      par1  <= par;
      frac1 <= frac;
      i1    <= s_i;
      q1    <= s_q;
      fs1   <= s_frame_start;
      fe1   <= s_frame_end;
    end
  end

  // =======================================================================
  // Stage 2 : linear interpolation  y = lo + rshr((hi-lo)*frac, FRAC_BITS)
  //
  // Split into three sub-stages (2a subtract, 2b multiply, 2c round/clip) so
  // that the BRAM read, the interpolation multiply and the rounding adder do
  // not share one clock period.  This is a SCHEDULE change only: the arithmetic
  // and every intermediate width are identical to the qualified oracle.
  // =======================================================================
  // ---- stage 2a : operand select and difference -------------------------
  logic signed [AMP_BITS-1:0] sin_lo, sin_hi, cos_lo, cos_hi;
  logic signed [AMP_BITS:0]   dsin_c, dcos_c;

  always_comb begin
    sin_lo = par1 ? o_qa : e_qa;
    sin_hi = par1 ? e_qa : o_qa;
    cos_lo = par1 ? o_qb : e_qb;
    cos_hi = par1 ? e_qb : o_qb;
    dsin_c = $signed({sin_hi[AMP_BITS-1], sin_hi}) - $signed({sin_lo[AMP_BITS-1], sin_lo});
    dcos_c = $signed({cos_hi[AMP_BITS-1], cos_hi}) - $signed({cos_lo[AMP_BITS-1], cos_lo});
  end

  logic                       va, fsa, fea;
  logic [FRAC_BITS-1:0]       fraca;
  logic signed [IN_BITS-1:0]  ia, qa;
  logic signed [AMP_BITS-1:0] sin_lo_a, cos_lo_a;
  logic signed [AMP_BITS:0]   dsin_a, dcos_a;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      va <= 1'b0; fsa <= 1'b0; fea <= 1'b0; fraca <= '0; ia <= '0; qa <= '0;
      sin_lo_a <= '0; cos_lo_a <= '0; dsin_a <= '0; dcos_a <= '0;
    end else if (pipe_en) begin
      va <= v1; fsa <= fs1; fea <= fe1; fraca <= frac1; ia <= i1; qa <= q1;
      sin_lo_a <= sin_lo; cos_lo_a <= cos_lo;
      dsin_a   <= dsin_c; dcos_a   <= dcos_c;
    end
  end

  // ---- stage 2b : interpolation multiply (maps to a DSP) ----------------
  logic                               vb, fsb, feb;
  logic signed [IN_BITS-1:0]          ib, qb;
  logic signed [AMP_BITS-1:0]         sin_lo_b, cos_lo_b;
  logic signed [AMP_BITS+FRAC_BITS:0] psin_b, pcos_b;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      vb <= 1'b0; fsb <= 1'b0; feb <= 1'b0; ib <= '0; qb <= '0;
      sin_lo_b <= '0; cos_lo_b <= '0; psin_b <= '0; pcos_b <= '0;
    end else if (pipe_en) begin
      vb <= va; fsb <= fsa; feb <= fea; ib <= ia; qb <= qa;
      sin_lo_b <= sin_lo_a; cos_lo_b <= cos_lo_a;
      psin_b   <= dsin_a * $signed({1'b0, fraca});
      pcos_b   <= dcos_a * $signed({1'b0, fraca});
    end
  end

  // ---- stage 2c : round-half-up, add base node, saturate ----------------
  logic signed [AMP_BITS+1:0] sin_full, cos_full;
  logic signed [AMP_BITS-1:0] sin_v, cos_v;

  always_comb begin
    sin_full = $signed({{2{sin_lo_b[AMP_BITS-1]}}, sin_lo_b})
             + (($signed(psin_b) + (1 <<< (FRAC_BITS-1))) >>> FRAC_BITS);
    cos_full = $signed({{2{cos_lo_b[AMP_BITS-1]}}, cos_lo_b})
             + (($signed(pcos_b) + (1 <<< (FRAC_BITS-1))) >>> FRAC_BITS);

    if (sin_full > AMP_MAX)      sin_v = AMP_MAX[AMP_BITS-1:0];
    else if (sin_full < AMP_MIN) sin_v = AMP_MIN[AMP_BITS-1:0];
    else                         sin_v = sin_full[AMP_BITS-1:0];

    if (cos_full > AMP_MAX)      cos_v = AMP_MAX[AMP_BITS-1:0];
    else if (cos_full < AMP_MIN) cos_v = AMP_MIN[AMP_BITS-1:0];
    else                         cos_v = cos_full[AMP_BITS-1:0];
  end

  logic                       v2, fs2, fe2;
  logic signed [IN_BITS-1:0]  i2, q2;
  logic signed [AMP_BITS-1:0] cos2, sin2;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      v2 <= 1'b0; i2 <= '0; q2 <= '0; cos2 <= '0; sin2 <= '0;
      fs2 <= 1'b0; fe2 <= 1'b0;
    end else if (pipe_en) begin
      v2 <= vb; i2 <= ib; q2 <= qb; cos2 <= cos_v; sin2 <= sin_v;
      fs2 <= fsb; fe2 <= feb;
    end
  end

  // =======================================================================
  // Stage 3 : four real multiplications (no three-multiplier form)
  // =======================================================================
  logic signed [PROD_W-1:0] p_ic, p_qs, p_qc, p_is;
  logic                     v3, fs3, fe3;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      p_ic <= '0; p_qs <= '0; p_qc <= '0; p_is <= '0;
      v3 <= 1'b0; fs3 <= 1'b0; fe3 <= 1'b0;
    end else if (pipe_en) begin
      p_ic <= i2 * cos2;
      p_qs <= q2 * sin2;
      p_qc <= q2 * cos2;
      p_is <= i2 * sin2;
      v3   <= v2;
      fs3  <= fs2;
      fe3  <= fe2;
    end
  end

  // =======================================================================
  // Stage 4 : accumulate, round-half-up by OUT_SHIFT, saturate to OUT_BITS
  // =======================================================================
  logic signed [ACC_W-1:0]    acc_i, acc_q;
  logic signed [ACC_W:0]      shf_i, shf_q;
  logic signed [OUT_BITS-1:0] sat_i, sat_q;

  always_comb begin
    acc_i = $signed({p_ic[PROD_W-1], p_ic}) + $signed({p_qs[PROD_W-1], p_qs});
    acc_q = $signed({p_qc[PROD_W-1], p_qc}) - $signed({p_is[PROD_W-1], p_is});

    shf_i = ($signed({acc_i[ACC_W-1], acc_i}) + (1 <<< (OUT_SHIFT-1))) >>> OUT_SHIFT;
    shf_q = ($signed({acc_q[ACC_W-1], acc_q}) + (1 <<< (OUT_SHIFT-1))) >>> OUT_SHIFT;

    if (shf_i > OUT_MAX)      sat_i = OUT_MAX[OUT_BITS-1:0];
    else if (shf_i < OUT_MIN) sat_i = OUT_MIN[OUT_BITS-1:0];
    else                      sat_i = shf_i[OUT_BITS-1:0];

    if (shf_q > OUT_MAX)      sat_q = OUT_MAX[OUT_BITS-1:0];
    else if (shf_q < OUT_MIN) sat_q = OUT_MIN[OUT_BITS-1:0];
    else                      sat_q = shf_q[OUT_BITS-1:0];
  end

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      m_valid <= 1'b0; m_i <= '0; m_q <= '0;
      m_frame_start <= 1'b0; m_frame_end <= 1'b0;
    end else if (pipe_en) begin
      m_valid       <= v3;
      m_i           <= sat_i;
      m_q           <= sat_q;
      m_frame_start <= fs3;
      m_frame_end   <= fe3;
    end
  end

endmodule

`endif
