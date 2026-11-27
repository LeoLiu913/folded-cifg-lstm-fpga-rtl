// a2f_math_pkg.sv  (A2 folded_v2)
// Explicit-width implementation helpers for the frozen arithmetic contract
// A2-CIFG-H20-D48-W12A12C16-ARITH-v1.  No synthesizable helper in this
// package uses longint.  Each rounding and saturation boundary is sized from
// the frozen source and destination formats.
`ifndef A2F_MATH_PKG_SV
`define A2F_MATH_PKG_SV

package a2f_math_pkg;
  localparam int W_SHIFT      = 7;
  localparam int R_SHIFT      = 9;
  localparam int PREACT_FIN   = 12;
  localparam int PREACT_S     = 6;
  localparam int CELL_FIN     = 11;
  localparam int CELL_S       = 5;
  localparam int LN_EPS       = 42;
  localparam logic [27:0] DIV5_MAGIC = 28'd214748365;

  // Frozen round-half-up rule: floor((v + 2^(s-1))/2^s), including v<0.
  function automatic logic signed [19:0] rshr_s26_7(
      input logic signed [25:0] v);
    logic signed [26:0] biased;
    begin
      biased = $signed({v[25], v}) + 27'sd64;
      rshr_s26_7 = biased >>> 7;
    end
  endfunction

  function automatic logic signed [16:0] rshr_s25_9(
      input logic signed [24:0] v);
    logic signed [25:0] biased;
    begin
      biased = $signed({v[24], v}) + 26'sd256;
      rshr_s25_9 = biased >>> 9;
    end
  endfunction

  function automatic logic signed [18:0] rshr_s29_11(
      input logic signed [28:0] v);
    logic signed [29:0] biased;
    begin
      biased = $signed({v[28], v}) + 30'sd1024;
      rshr_s29_11 = biased >>> 11;
    end
  endfunction

  function automatic logic signed [13:0] rshr_s24_11(
      input logic signed [23:0] v);
    logic signed [24:0] biased;
    begin
      biased = $signed({v[23], v}) + 25'sd1024;
      rshr_s24_11 = biased >>> 11;
    end
  endfunction

  function automatic logic signed [25:0] rshr_s36_11(
      input logic signed [35:0] v);
    logic signed [36:0] biased;
    begin
      biased = $signed({v[35], v}) + 37'sd1024;
      rshr_s36_11 = biased >>> 11;
    end
  endfunction

  function automatic logic signed [22:0] rshr_s36_14(
      input logic signed [35:0] v);
    logic signed [36:0] biased;
    begin
      biased = $signed({v[35], v}) + 37'sd8192;
      rshr_s36_14 = biased >>> 14;
    end
  endfunction

  function automatic logic signed [14:0] rshr_s20_6(
      input logic signed [19:0] v);
    logic signed [20:0] biased;
    begin
      biased = $signed({v[19], v}) + 21'sd32;
      rshr_s20_6 = biased >>> 6;
    end
  endfunction

  function automatic logic signed [15:0] rshr_s20_5(
      input logic signed [19:0] v);
    logic signed [20:0] biased;
    begin
      biased = $signed({v[19], v}) + 21'sd16;
      rshr_s20_5 = biased >>> 5;
    end
  endfunction

  // Explicit frozen saturation boundaries.
  function automatic logic signed [15:0] sat_s16_from_s21(
      input logic signed [20:0] v);
    begin
      if (v > 21'sd32767)       sat_s16_from_s21 = 16'sh7fff;
      else if (v < -21'sd32768) sat_s16_from_s21 = 16'sh8000;
      else                      sat_s16_from_s21 = v[15:0];
    end
  endfunction

  function automatic logic signed [16:0] sat_s17_from_s20(
      input logic signed [19:0] v);
    begin
      if (v > 20'sd65535)       sat_s17_from_s20 = 17'sh0ffff;
      else if (v < -20'sd65536) sat_s17_from_s20 = 17'sh10000;
      else                      sat_s17_from_s20 = v[16:0];
    end
  endfunction

  function automatic logic signed [15:0] sat_s16_from_s17(
      input logic signed [16:0] v);
    begin
      if (v > 17'sd32767)       sat_s16_from_s17 = 16'sh7fff;
      else if (v < -17'sd32768) sat_s16_from_s17 = 16'sh8000;
      else                      sat_s16_from_s17 = v[15:0];
    end
  endfunction

  function automatic logic signed [11:0] sat_s12_from_s14(
      input logic signed [13:0] v);
    begin
      if (v > 14'sd2047)       sat_s12_from_s14 = 12'sh7ff;
      else if (v < -14'sd2048) sat_s12_from_s14 = 12'sh800;
      else                     sat_s12_from_s14 = v[11:0];
    end
  endfunction

  function automatic logic signed [19:0] sat_s20_from_s26(
      input logic signed [25:0] v);
    begin
      if (v > 26'sd524287)       sat_s20_from_s26 = 20'sh7ffff;
      else if (v < -26'sd524288) sat_s20_from_s26 = 20'sh80000;
      else                       sat_s20_from_s26 = v[19:0];
    end
  endfunction

  function automatic logic signed [15:0] sat_s16_from_s24(
      input logic signed [23:0] v);
    begin
      if (v > 24'sd32767)       sat_s16_from_s24 = 16'sh7fff;
      else if (v < -24'sd32768) sat_s16_from_s24 = 16'sh8000;
      else                      sat_s16_from_s24 = v[15:0];
    end
  endfunction

  function automatic logic signed [29:0] sat_s30_from_s33(
      input logic signed [32:0] v);
    begin
      if (v > 33'sd536870911)       sat_s30_from_s33 = 30'h1fffffff;
      else if (v < -33'sd536870912) sat_s30_from_s33 = 30'h20000000;
      else                          sat_s30_from_s33 = v[29:0];
    end
  endfunction

  // Address/remainder generation for the 1024 physical LUT pair words.
  // Preactivation s16/F12 already spans exactly [-8, 8-1LSB].
  function automatic logic [9:0] interp_pre_addr(
      input logic signed [15:0] q);
    logic [15:0] offset;
    begin
      offset = q[15:0] ^ 16'h8000;
      interp_pre_addr = offset[15:6];
    end
  endfunction

  function automatic logic [5:0] interp_pre_rem(
      input logic signed [15:0] q);
    logic [15:0] offset;
    begin
      offset = q[15:0] ^ 16'h8000;
      interp_pre_rem = offset[5:0];
    end
  endfunction

  function automatic logic signed [15:0] clip_cell_domain(
      input logic signed [15:0] q);
    begin
      if (q < -16'sd16384)      clip_cell_domain = -16'sd16384;
      else if (q > 16'sd16383)  clip_cell_domain = 16'sd16383;
      else                       clip_cell_domain = q;
    end
  endfunction

  function automatic logic [9:0] interp_cell_addr(
      input logic signed [15:0] q);
    logic signed [16:0] offset;
    logic signed [15:0] clipped;
    begin
      clipped = clip_cell_domain(q);
      offset = $signed({clipped[15], clipped}) + 17'sd16384;
      interp_cell_addr = offset[14:5];
    end
  endfunction

  function automatic logic [4:0] interp_cell_rem(
      input logic signed [15:0] q);
    logic signed [16:0] offset;
    logic signed [15:0] clipped;
    begin
      clipped = clip_cell_domain(q);
      offset = $signed({clipped[15], clipped}) + 17'sd16384;
      interp_cell_rem = offset[4:0];
    end
  endfunction

  // A physical pair word is {LUT[p+1],LUT[p]}.  These functions reproduce
  // node[p] + rshr(rem*(node[p+1]-node[p]), shift) exactly.
  function automatic logic signed [11:0] interp_pair_pre(
      input logic [23:0] pair_word, input logic [5:0] rem);
    logic signed [11:0] n0, n1;
    logic signed [12:0] delta;
    logic signed [6:0]  rem_s;
    logic signed [19:0] product;
    logic signed [14:0] fraction;
    logic signed [15:0] result;
    begin
      n0 = $signed(pair_word[11:0]);
      n1 = $signed(pair_word[23:12]);
      delta = $signed({n1[11], n1}) - $signed({n0[11], n0});
      rem_s = $signed({1'b0, rem});
      product = rem_s * delta;
      fraction = rshr_s20_6(product);
      result = $signed({{4{n0[11]}}, n0})
               + $signed({fraction[14], fraction});
      interp_pair_pre = result[11:0];
    end
  endfunction

  function automatic logic signed [11:0] interp_pair_cell(
      input logic [23:0] pair_word, input logic [4:0] rem);
    logic signed [11:0] n0, n1;
    logic signed [12:0] delta;
    logic signed [6:0]  rem_s;
    logic signed [19:0] product;
    logic signed [15:0] fraction;
    logic signed [16:0] result;
    begin
      n0 = $signed(pair_word[11:0]);
      n1 = $signed(pair_word[23:12]);
      delta = $signed({n1[11], n1}) - $signed({n0[11], n0});
      rem_s = $signed({2'b00, rem});
      product = rem_s * delta;
      fraction = rshr_s20_5(product);
      result = $signed({{5{n0[11]}}, n0})
               + $signed({fraction[15], fraction});
      interp_pair_cell = result[11:0];
    end
  endfunction

  // Combinational mathematical view used only by the proof test.  The RTL
  // datapath uses a2f_div20_exact, which registers the multiply and result.
  function automatic logic [29:0] div20_unsigned_exact(
      input logic [31:0] a);
    logic [29:0] u;
    logic [57:0] product;
    begin
      u = a[31:2];
      product = u * DIV5_MAGIC;
      div20_unsigned_exact = {2'b00, product[57:30]};
    end
  endfunction
endpackage

`endif
