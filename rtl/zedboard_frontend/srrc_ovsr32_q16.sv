// srrc_ovsr32_q16
//
// OVSR32 RX root-raised-cosine matched filter, frozen integer/Q16 branch.
//
//   beta 0.25 | span 8 symbols | input 32 sps | 257 taps | symmetric
//   coefficients signed 18-bit, 16 fractional bits, first/centre/last 246/12380/246
//   source: baseband_deployment/.../ovsr32_100mhz/srrc_rx_32sps_q16_vector.txt
//   sha256 2b72698db9f20b03ebb7cac05ff2d8f17130b6914df80277cd4e988f5b72221f
//
// EXACT ARITHMETIC (OVSR32_FRONTEND_GOLDEN_REFERENCE.md section 5.3):
//
//     acc[k] = sum(m=0..256) x_code[k-m] * h_q16[m]      exact integers
//     y[k]   = sat_s16( acc[k] >>> 16 )                  ARITHMETIC shift,
//                                                        NO positive rounding bias
//
// SYMMETRIC FOLDING is bit-exact, not an approximation: h[m] == h[256-m] exactly, so
//
//     acc = sum(m=0..127) h[m]*(x[k-m] + x[k-256+m]) + h[128]*x[k-128]
//
// is the same integer sum reassociated.  Integer addition is exact and associative, and
// nothing is rounded before the single final >>> 16.
//
// DECIMATION-AWARE.  Only the phase-0 anchored outputs are computed (see
// phase0_decimator).  129 MAC operations per retained output per component, LANES per
// cycle, so ceil(129/LANES) issue cycles against a 13.02-clock budget at 100 MHz.
//
// STATE.  `fir_reset` zeroes the delay line, reproducing the file-oriented golden's
// zero-initial-state.  The caller supplies the 256-sample zero flush; this block does not
// synthesise one.  Neither is a statement about live reception.
`ifndef SRRC_OVSR32_Q16_SV
`define SRRC_OVSR32_Q16_SV
`default_nettype none

module srrc_ovsr32_q16 #(
    parameter int NUM_TAPS  = 257,
    parameter int LANES     = 13,
    parameter int CYCLES    = 10,          // ceil(((NUM_TAPS+1)/2) / LANES)
    parameter int IN_W      = 16,          // s12 value carried in s16
    parameter int COEF_W    = 18,
    parameter int COEF_FRAC = 16,
    parameter int ACC_W     = 40,
    parameter int BUF_AW    = 9,           // 512-deep circular buffer
    parameter int OUT_W     = 16,
    parameter     COEF_FILE = "srrc_q16_lane_rom.mem"
) (
    input  wire                   aclk,
    input  wire                   aresetn,
    input  wire                   fir_reset,

    input  wire signed [IN_W-1:0] s_iq_i,
    input  wire signed [IN_W-1:0] s_iq_q,
    input  wire                   s_valid,
    output wire                   s_ready,
    input  wire                   s_anchor,

    output wire signed [OUT_W-1:0] m_iq_i,
    output wire signed [OUT_W-1:0] m_iq_q,
    output wire                    m_valid,
    input  wire                    m_ready,
    output wire                    m_frame_start,  // first decimated output of a frame

    output wire [31:0]            status_fir_outputs,
    output wire [31:0]            status_acc_overflow,
    output wire [31:0]            status_out_saturation,
    output wire                   status_engine_overrun,
    output wire                   status_out_overflow
);
  localparam int HALF   = NUM_TAPS / 2;          // 128 pairs
  localparam int CENTER = HALF;                  // tap index 128
  localparam int OPS    = HALF + 1;              // 129 MAC operations
  localparam int BUF_N  = 1 << BUF_AW;
  localparam int PRE_W  = IN_W + 1;
  localparam int PROD_W = PRE_W + COEF_W;
  localparam int CW     = $clog2(CYCLES + 1);

  // ---- lane coefficient ROM: entry[c*LANES + j] = h[c*LANES + j], 0 beyond OPS ----
  (* rom_style = "distributed" *) logic signed [COEF_W-1:0] lane_rom [0:CYCLES*LANES-1];
  initial $readmemh(COEF_FILE, lane_rom);

  // ---- circular sample buffer, replicated once per lane for 2 read ports ----------
  logic [BUF_AW-1:0] wr_ptr;
  wire               in_fire = s_valid & s_ready;
  // single muxed write port shared by the delay-line clear and normal sample writes
  logic              clearing;
  logic [BUF_AW-1:0] clr_addr;
  wire [BUF_AW-1:0]  wr_addr = clearing ? clr_addr : wr_ptr;
  wire               wr_en   = clearing | in_fire;
  wire [2*IN_W-1:0]  wr_data = clearing ? {(2*IN_W){1'b0}} : {s_iq_q, s_iq_i};

  // ---- issue sequencer -----------------------------------------------------------
  logic              busy;
  logic [CW-1:0]     cyc;
  logic [BUF_AW-1:0] anchor;
  logic              slot;                       // ping-pong accumulator tag
  logic              pend;                       // an anchor arrived while busy

  // the engine must be free when the next anchor lands; flagged, never silently dropped
  logic sticky_overrun;

  // ---------------------------------------------------------------- issue ---------
  // DELAY-LINE CLEAR.  The golden is a full convolution from a ZERO initial state, so the
  // 512-entry buffer must read as zero for taps that reach before the frame's first
  // sample.  Rather than gate every tap by index, `fir_reset` runs a 512-cycle clear that
  // writes zeros to the whole buffer; the input is backpressured meanwhile.  At ~5.1 us
  // per frame this is free in a replay and removes a whole class of index-edge bugs.
  localparam int CLR_N = BUF_N;

  wire start = s_anchor & in_fire;

  always_ff @(posedge aclk) begin
    if (!aresetn) begin
      busy <= 1'b0; cyc <= '0; anchor <= '0; slot <= 1'b0;
      wr_ptr <= '0; sticky_overrun <= 1'b0;
      clearing <= 1'b1; clr_addr <= '0;
    end else if (fir_reset) begin
      busy <= 1'b0; cyc <= '0; anchor <= '0; slot <= 1'b0;
      wr_ptr <= '0; clearing <= 1'b1; clr_addr <= '0;
    end else begin
      if (clearing) begin
        clr_addr <= clr_addr + BUF_AW'(1);
        if (clr_addr == BUF_AW'(CLR_N-1)) clearing <= 1'b0;
      end
      if (in_fire) wr_ptr <= wr_ptr + BUF_AW'(1);
      if (start) begin
        if (busy) sticky_overrun <= 1'b1;        // must never happen: s_ready gates it
        anchor <= wr_ptr;                        // index of the sample just written
        busy   <= 1'b1;
        cyc    <= '0;
        slot   <= ~slot;
      end else if (busy) begin
        if (cyc == CW'(CYCLES-1)) busy <= 1'b0;
        else                      cyc  <= cyc + CW'(1);
      end
    end
  end

  // ---------------------------------------------------------------- addresses -----
  // lane j at cycle c handles operation t = c*LANES + j:
  //   t <  128  symmetric pair  h[t]*(x[anchor-t] + x[anchor-256+t])
  //   t == 128  centre tap      h[128]*x[anchor-128]        (no mirror, never doubled)
  //   t >  128  idle
  wire [CW-1:0] cyc_q = cyc;

  logic signed [PROD_W-1:0] prod [0:LANES-1][0:1];   // [lane][0]=I, [1]=Q

  genvar j;
  generate
    for (j = 0; j < LANES; j++) begin : g_lane
      (* ram_style = "block" *) logic [2*IN_W-1:0] mem [0:BUF_N-1];

      wire [$clog2(CYCLES*LANES+1)-1:0] t_idx =
           ($clog2(CYCLES*LANES+1))'(cyc_q) * LANES + j;
      wire is_pair   = (t_idx <  CENTER);
      wire is_centre = (t_idx == CENTER);
      wire active    = is_pair | is_centre;

      wire [BUF_AW-1:0] addr_a = anchor - BUF_AW'(t_idx);
      wire [BUF_AW-1:0] addr_b = anchor - BUF_AW'(NUM_TAPS-1) + BUF_AW'(t_idx);

      logic [2*IN_W-1:0] q_a, q_b;
      logic              p_pair, p_centre, p_active;
      logic signed [COEF_W-1:0] p_coef;

      // ONE write port with a muxed address.  Writing to two different addresses in the
      // same always_ff (clr_addr vs wr_ptr) blocks block-RAM inference outright: Vivado
      // fell back to LUTRAM and the design ballooned to 37,046 LUT with BRAM unchanged at
      // 19 tiles.  Muxing the address into a single write restores inference.
      always_ff @(posedge aclk) begin
        if (wr_en) mem[wr_addr] <= wr_data;
        q_a      <= mem[addr_a];
        q_b      <= mem[addr_b];
        p_pair   <= is_pair;
        p_centre <= is_centre;
        p_active <= active;
        p_coef   <= lane_rom[cyc_q * LANES + j];
      end

      // P2: symmetric pre-add.  The mirror operand is forced to zero for the centre
      // tap, which is what stops x[anchor-128] being counted twice.
      logic signed [PRE_W-1:0]  pre_i, pre_q;
      logic signed [COEF_W-1:0] c2;
      logic                     v2;
      wire signed [IN_W-1:0] a_i = $signed(q_a[IN_W-1:0]);
      wire signed [IN_W-1:0] a_q = $signed(q_a[2*IN_W-1:IN_W]);
      wire signed [IN_W-1:0] b_i = p_pair ? $signed(q_b[IN_W-1:0])      : {IN_W{1'b0}};
      wire signed [IN_W-1:0] b_q = p_pair ? $signed(q_b[2*IN_W-1:IN_W]) : {IN_W{1'b0}};

      always_ff @(posedge aclk) begin
        pre_i <= PRE_W'(a_i) + PRE_W'(b_i);
        pre_q <= PRE_W'(a_q) + PRE_W'(b_q);
        c2    <= p_coef;
        v2    <= p_active;
      end

      // P3: the single multiply per lane per component (DSP48E1 pre-adder + multiplier).
      // NOTE the if/else rather than `v2 ? (pre*c2) : '0`.  An unsized `'0` in a ternary
      // is UNSIGNED, which makes the whole expression - including the multiply - unsigned,
      // so every negative coefficient is read as its 18-bit magnitude (h=-35 becomes
      // 262109).  That silently corrupts the filter while leaving all counters correct.
      always_ff @(posedge aclk) begin
        if (v2) begin
          prod[j][0] <= pre_i * c2;
          prod[j][1] <= pre_q * c2;
        end else begin
          prod[j][0] <= {PROD_W{1'b0}};
          prod[j][1] <= {PROD_W{1'b0}};
        end
      end
    end
  endgenerate

  // ---------------------------------------------------------------- adder tree ----
  // Two registered levels: 13 products -> 4 group sums -> 1.  Blocking temporaries are
  // used inside the loops on purpose; a non-blocking assignment accumulated in a loop
  // keeps only the LAST iteration and would silently drop 12 of the 13 products.
  localparam int GRP  = 4;
  localparam int NGRP = (LANES + GRP - 1) / GRP;      // 4 groups for 13 lanes

  logic signed [ACC_W-1:0] treeA [0:NGRP-1][0:1];
  logic signed [ACC_W-1:0] treeB [0:1];

  always_ff @(posedge aclk) begin : b_tree
    automatic logic signed [ACC_W-1:0] ga, gb;
    for (int comp = 0; comp < 2; comp++) begin
      for (int gi = 0; gi < NGRP; gi++) begin
        ga = '0;
        for (int gk = 0; gk < GRP; gk++)
          if (gi*GRP + gk < LANES)
            ga = ga + $signed(prod[gi*GRP + gk][comp]);
        treeA[gi][comp] <= ga;
      end
      gb = '0;
      for (int gi = 0; gi < NGRP; gi++)
        gb = gb + treeA[gi][comp];
      treeB[comp] <= gb;
    end
  end

  // ---------------------------------------------------------------- accumulate ----
  // Stage 0 issue -> 1 mem -> 2 preadd -> 3 mult -> 4 treeA -> 5 treeB -> 6 acc.
  // treeB for a given issue cycle is valid at stage 5, so the accumulator adds it when
  // vld[5] is high.  Two accumulator slots are required because the 6-cycle drain
  // (10 issue + 6 = 16) outlives the 13.02-clock anchor period; the slot tag travels
  // down the pipeline with the data.
  // vld[k] at time T+1+k corresponds to the issue cycle at T; treeB for that issue is
  // registered at T+5, so the accumulator consumes index 4.
  localparam int PIPE = 4;
  logic [PIPE:0] vld, tag, lst;

  logic signed [ACC_W-1:0] acc_i [0:1];
  logic signed [ACC_W-1:0] acc_q [0:1];

  wire issue_valid = busy;
  wire issue_last  = busy & (cyc == CW'(CYCLES-1));

  wire                     res_valid = vld[PIPE];
  wire                     res_last  = lst[PIPE];
  wire                     res_tag   = tag[PIPE];
  wire signed [ACC_W-1:0]  fin_i     = acc_i[res_tag] + treeB[0];
  wire signed [ACC_W-1:0]  fin_q     = acc_q[res_tag] + treeB[1];
  wire                     done      = res_valid & res_last;

  always_ff @(posedge aclk) begin
    if (!aresetn || fir_reset) begin
      vld <= '0; tag <= '0; lst <= '0;
      acc_i[0] <= '0; acc_i[1] <= '0; acc_q[0] <= '0; acc_q[1] <= '0;
    end else begin
      vld <= {vld[PIPE-1:0], issue_valid};
      tag <= {tag[PIPE-1:0], slot};
      lst <= {lst[PIPE-1:0], issue_last};
      if (res_valid) begin
        // on the last beat the running total is consumed combinationally as fin_*, so
        // clearing here costs nothing and readies the slot for its next sequence
        acc_i[res_tag] <= res_last ? '0 : (acc_i[res_tag] + treeB[0]);
        acc_q[res_tag] <= res_last ? '0 : (acc_q[res_tag] + treeB[1]);
      end
    end
  end

  // ---------------------------------------------------------------- output --------
  localparam signed [OUT_W-1:0] OMAX =  {1'b0, {(OUT_W-1){1'b1}}};
  localparam signed [OUT_W-1:0] OMIN =  {1'b1, {(OUT_W-1){1'b0}}};

  // OUTPUT FIFO.  A sequence takes 10 issue cycles but 16 cycles end-to-end, while
  // anchors arrive every ~13.02 clocks, so two sequences are legitimately in flight and
  // up to two results can complete before the consumer takes the first.  A single output
  // register therefore DROPS results under any downstream stall - observed as
  // status_out_overflow with 1,993 samples lost.  A 4-deep FIFO absorbs the overlap, and
  // new anchors are held once it is half full, which makes the path lossless without
  // throttling the nominal raw rate.
  localparam int OFIFO_D  = 4;
  localparam int OFIFO_AW = $clog2(OFIFO_D);

  logic signed [OUT_W-1:0] of_i [0:OFIFO_D-1];
  logic signed [OUT_W-1:0] of_q [0:OFIFO_D-1];
  logic                    of_fs [0:OFIFO_D-1];
  logic                    fs_pending;
  logic [OFIFO_AW-1:0]     of_wr, of_rd;
  logic [OFIFO_AW:0]       of_cnt;
  logic [31:0]             c_out, c_ovf, c_sat;
  logic                    sticky_ovf;

  wire of_full  = (of_cnt == (OFIFO_AW+1)'(OFIFO_D));
  wire of_empty = (of_cnt == '0);
  wire of_pop   = m_valid & m_ready;

  function automatic signed [OUT_W-1:0] sat16(input signed [ACC_W-1:0] a,
                                              output logic sat);
    logic signed [ACC_W-1:0] sh;
    begin
      sh = a >>> COEF_FRAC;                       // arithmetic, no rounding bias
      if (sh > $signed(ACC_W'(OMAX)))      begin sat = 1'b1; sat16 = OMAX; end
      else if (sh < $signed(ACC_W'(OMIN))) begin sat = 1'b1; sat16 = OMIN; end
      else                                 begin sat = 1'b0; sat16 = sh[OUT_W-1:0]; end
    end
  endfunction

  logic si, sq;
  wire signed [OUT_W-1:0] yi_c = sat16(fin_i, si);
  wire signed [OUT_W-1:0] yq_c = sat16(fin_q, sq);
  // the golden exports the accumulator as int32; anything outside it is a design error
  wire acc_ovf = (fin_i > $signed(ACC_W'(64'sh7FFFFFFF))) ||
                 (fin_i < $signed(ACC_W'(-64'sh80000000))) ||
                 (fin_q > $signed(ACC_W'(64'sh7FFFFFFF))) ||
                 (fin_q < $signed(ACC_W'(-64'sh80000000)));

  always_ff @(posedge aclk) begin
    if (!aresetn) begin
      of_wr <= '0; of_rd <= '0; of_cnt <= '0; fs_pending <= 1'b0;
      c_out <= '0; c_ovf <= '0; c_sat <= '0; sticky_ovf <= 1'b0;
    end else if (fir_reset) begin
      of_wr <= '0; of_rd <= '0; of_cnt <= '0; c_out <= '0; fs_pending <= 1'b1;
    end else begin
      if (done && !of_full) begin
        of_i[of_wr] <= yi_c; of_q[of_wr] <= yq_c; of_fs[of_wr] <= fs_pending;
        of_wr <= of_wr + OFIFO_AW'(1);
        fs_pending <= 1'b0;
      end
      if (done && of_full) sticky_ovf <= 1'b1;    // must never happen: anchors are gated
      if (of_pop) of_rd <= of_rd + OFIFO_AW'(1);
      case ({done && !of_full, of_pop})
        2'b10: of_cnt <= of_cnt + (OFIFO_AW+1)'(1);
        2'b01: of_cnt <= of_cnt - (OFIFO_AW+1)'(1);
        default: ;
      endcase
      if (done) begin
        c_out <= c_out + 32'd1;
        if (acc_ovf) c_ovf <= c_ovf + 32'd1;
        if (si | sq) c_sat <= c_sat + 32'd1;
      end
    end
  end

  // BACKPRESSURE.  Non-anchor samples only write the delay line and are always accepted.
  // An ANCHOR starts a MAC sequence, so it is held while the engine is busy or the output
  // FIFO already holds two results (one more sequence may still be in flight).  The stall
  // propagates back to the DMA in order, so nothing is lost; at the nominal 30.72 MS/s an
  // anchor arrives every ~13.02 clocks against a 10-cycle sequence and this rarely fires.
  assign s_ready = ~clearing & ~(s_anchor & (busy | (of_cnt >= (OFIFO_AW+1)'(2))));

  assign m_valid = ~of_empty;
  assign m_iq_i  = of_i[of_rd];
  assign m_iq_q  = of_q[of_rd];
  assign m_frame_start = of_fs[of_rd];

  assign status_fir_outputs    = c_out;
  assign status_acc_overflow   = c_ovf;
  assign status_out_saturation = c_sat;
  assign status_engine_overrun = sticky_overrun;
  assign status_out_overflow   = sticky_ovf;

endmodule

`default_nettype wire
`endif
