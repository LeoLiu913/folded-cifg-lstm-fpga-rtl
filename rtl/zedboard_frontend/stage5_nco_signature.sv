// stage5_nco_signature
//
// CRC-32 (IEEE 802.3 / zlib: poly 0xEDB88320 reflected, init 0xFFFFFFFF, final XOR
// 0xFFFFFFFF) over the CFO corrector's emitted output, taken LITTLE-ENDIAN as {I,Q}
// signed 16-bit per complex sample, in emission order.
//
// This is the NEW Stage-5 localisation point, one stage earlier than Stage 4's:
//
//     raw uncorrected IQ -> [NCO CRC] -> [SRRC CRC] -> [AGC CRC] -> [F8 CRC] -> decisions
//
// so a failure separates "the raw encoding / increment / command / NCO arithmetic / phase
// semantics are wrong" from "the NCO-to-SRRC width or SRRC integration is wrong" from the
// three already-qualified downstream boundaries.
//
// WIDTH NOTE.  The NCO emits s14.  It is monitored here SIGN-EXTENDED TO s16 so the byte
// serialisation matches the frozen `nco_output_qual_s14_i16le.bin` artifact exactly - that
// file also stores s14 values in int16 containers.  The host can therefore CRC the frozen
// file directly and compare, with no repacking step in which a bug could hide.
//
// ONLY REAL NCO OUTPUTS ARE COVERED.  The 256 artificial flush zeros are generated
// downstream (stage5_flush_inserter) and are deliberately NOT in this CRC: the frozen
// artifact contains N samples, not N+256.
//
// DIAGNOSTIC OBSERVABILITY ONLY - NOT AN ABI.  Passive monitor: it never drives tready and
// never affects the datapath.  The CRC restarts on `mon_frame_start` and the host reads it
// after each frame's DMA completes.
`ifndef STAGE5_NCO_SIGNATURE_SV
`define STAGE5_NCO_SIGNATURE_SV
`default_nettype none

module stage5_nco_signature #(
    parameter int IN_W = 14
) (
    input  wire                   aclk,
    input  wire                   aresetn,

    input  wire                   mon_fire,
    input  wire signed [IN_W-1:0] mon_i,
    input  wire signed [IN_W-1:0] mon_q,
    input  wire                   mon_frame_start,

    output wire [31:0]            status_crc32,
    output wire [31:0]            status_words,
    output wire [31:0]            status_max_abs
);
  logic [31:0] crc, c_words, c_absmax;

  wire signed [15:0] xi = {{(16-IN_W){mon_i[IN_W-1]}}, mon_i};
  wire signed [15:0] xq = {{(16-IN_W){mon_q[IN_W-1]}}, mon_q};
  wire [15:0] abs_i = xi[15] ? $unsigned(-xi) : $unsigned(xi);
  wire [15:0] abs_q = xq[15] ? $unsigned(-xq) : $unsigned(xq);
  wire [15:0] abs_m = (abs_i > abs_q) ? abs_i : abs_q;

  function automatic [31:0] crc32_byte(input [31:0] c, input [7:0] d);
    logic [31:0] x;
    begin
      x = c ^ {24'd0, d};
      for (int b = 0; b < 8; b++)
        x = x[0] ? ((x >> 1) ^ 32'hEDB88320) : (x >> 1);
      crc32_byte = x;
    end
  endfunction

  always_ff @(posedge aclk) begin
    if (!aresetn) begin
      crc <= 32'hFFFF_FFFF; c_words <= '0; c_absmax <= '0;
    end else if (mon_fire) begin
      automatic logic [31:0] c0 = mon_frame_start ? 32'hFFFF_FFFF : crc;
      automatic logic [31:0] c1 = crc32_byte(c0, xi[7:0]);
      automatic logic [31:0] c2 = crc32_byte(c1, xi[15:8]);
      automatic logic [31:0] c3 = crc32_byte(c2, xq[7:0]);
      crc     <= crc32_byte(c3, xq[15:8]);
      c_words <= mon_frame_start ? 32'd2 : (c_words + 32'd2);
      if (abs_m > c_absmax[15:0]) c_absmax <= {16'd0, abs_m};
    end
  end

  assign status_crc32   = crc ^ 32'hFFFF_FFFF;
  assign status_words   = c_words;
  assign status_max_abs = c_absmax;

endmodule

`default_nettype wire
`endif
