// stage4_srrc_signature
//
// CRC-32 (IEEE 802.3 / zlib: poly 0xEDB88320 reflected, init 0xFFFFFFFF, final XOR
// 0xFFFFFFFF) over the emitted DECIMATED SRRC output, taken LITTLE-ENDIAN as {I,Q}
// signed 16-bit per complex sample, in emission order.
//
// This is the pre-AGC localisation point for Stage 4: together with the Stage-3 AGC-output
// CRC and the post-F8 feature CRC it separates "the SRRC/decimator is wrong" from "the AGC
// format adapter is wrong" from "the D48/F8 integration is wrong".
//
// DIAGNOSTIC OBSERVABILITY ONLY - NOT AN ABI.
//
// The decimated stream carries no frame-end marker, so the CRC restarts on `frame_start`
// and the host reads it after each frame's DMA completes.  Passive monitor: it never
// drives tready and never affects the datapath.
`ifndef STAGE4_SRRC_SIGNATURE_SV
`define STAGE4_SRRC_SIGNATURE_SV
`default_nettype none

module stage4_srrc_signature (
    input  wire        aclk,
    input  wire        aresetn,

    input  wire        mon_fire,
    input  wire [15:0] mon_i,
    input  wire [15:0] mon_q,
    input  wire        mon_frame_start,

    output wire [31:0] status_crc32,
    output wire [31:0] status_words
);
  logic [31:0] crc, c_words;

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
      crc <= 32'hFFFF_FFFF; c_words <= '0;
    end else if (mon_fire) begin
      automatic logic [31:0] c0 = mon_frame_start ? 32'hFFFF_FFFF : crc;
      automatic logic [31:0] c1 = crc32_byte(c0, mon_i[7:0]);
      automatic logic [31:0] c2 = crc32_byte(c1, mon_i[15:8]);
      automatic logic [31:0] c3 = crc32_byte(c2, mon_q[7:0]);
      crc     <= crc32_byte(c3, mon_q[15:8]);
      c_words <= mon_frame_start ? 32'd2 : (c_words + 32'd2);
    end
  end

  assign status_crc32 = crc ^ 32'hFFFF_FFFF;
  assign status_words = c_words;

endmodule

`default_nettype wire
`endif
