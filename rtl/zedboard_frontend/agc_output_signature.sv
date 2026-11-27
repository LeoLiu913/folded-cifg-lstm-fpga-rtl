// agc_output_signature
//
// CRC-32 (IEEE 802.3 / zlib: poly 0x04C11DB7 reflected = 0xEDB88320, init
// 0xFFFFFFFF, final XOR 0xFFFFFFFF) over the emitted AGC output words, taken
// LITTLE-ENDIAN as {I word, Q word} per complex sample, in exact emission order.
//
// This is the PRE-D48 localisation point: with the post-F8 feature CRC it splits
// "the AGC arithmetic is wrong" from "the D48/F8 integration is wrong".
//
// DIAGNOSTIC OBSERVABILITY ONLY - NOT AN ABI.
//
// The IQ stream carries no frame-end marker, so the CRC restarts on frame_start
// and the host reads it after each frame's DMA completes.  Passive monitor: it
// never drives tready and never affects the datapath.
`ifndef AGC_OUTPUT_SIGNATURE_SV
`define AGC_OUTPUT_SIGNATURE_SV
`default_nettype none

module agc_output_signature (
    input  wire        aclk,
    input  wire        aresetn,

    input  wire        mon_fire,          // one accepted complex sample
    input  wire [31:0] mon_i,
    input  wire [31:0] mon_q,
    input  wire        mon_frame_start,

    output wire [31:0] status_crc32,      // running, final-XOR applied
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

  function automatic [31:0] crc32_word(input [31:0] c, input [31:0] w);
    logic [31:0] x;
    begin
      x = crc32_byte(c, w[7:0]);
      x = crc32_byte(x, w[15:8]);
      x = crc32_byte(x, w[23:16]);
      crc32_word = crc32_byte(x, w[31:24]);
    end
  endfunction

  always_ff @(posedge aclk) begin
    if (!aresetn) begin
      crc <= 32'hFFFF_FFFF; c_words <= '0;
    end else if (mon_fire) begin
      automatic logic [31:0] c0 = mon_frame_start ? 32'hFFFF_FFFF : crc;
      crc     <= crc32_word(crc32_word(c0, mon_i), mon_q);
      c_words <= mon_frame_start ? 32'd2 : (c_words + 32'd2);
    end
  end

  assign status_crc32 = crc ^ 32'hFFFF_FFFF;
  assign status_words = c_words;

endmodule

`default_nettype wire
`endif
