// stage2_feature_signature
//
// CRC-32 (IEEE 802.3 / zlib: poly 0x04C11DB7 reflected = 0xEDB88320,
// init 0xFFFFFFFF, final XOR 0xFFFFFFFF) over the emitted 16-bit feature
// words, LITTLE-ENDIAN, in exact AXI acceptance order.
//
// Diagnostic observability for the board only.  THIS IS NOT AN ABI.
//
// Passive monitor: it never drives tready and never affects the datapath.
`ifndef STAGE2_FEATURE_SIGNATURE_SV
`define STAGE2_FEATURE_SIGNATURE_SV
`default_nettype none

module stage2_feature_signature (
    input  wire        aclk,
    input  wire        aresetn,

    input  wire        mon_fire,          // one accepted feature beat
    input  wire [15:0] mon_tdata,
    input  wire [1:0]  mon_tuser,         // {FRAME_END, FRAME_START} of the beat

    output wire [31:0] status_crc32,      // running value, final-XOR applied
    output wire [31:0] status_crc32_frame,// value latched at the last frame end
    output wire [31:0] status_bytes
);
  logic [31:0] crc, crc_latched, c_bytes;
  wire fire            = mon_fire;
  wire mon_frame_start = mon_tuser[0];
  wire mon_frame_end   = mon_tuser[1];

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
      crc <= 32'hFFFF_FFFF; crc_latched <= '0; c_bytes <= '0;
    end else if (fire) begin
      automatic logic [31:0] c0 = mon_frame_start ? 32'hFFFF_FFFF : crc;
      automatic logic [31:0] c1 = crc32_byte(c0, mon_tdata[7:0]);    // little-endian
      automatic logic [31:0] c2 = crc32_byte(c1, mon_tdata[15:8]);
      crc     <= c2;
      c_bytes <= mon_frame_start ? 32'd2 : (c_bytes + 32'd2);
      if (mon_frame_end) crc_latched <= c2 ^ 32'hFFFF_FFFF;
    end
  end

  assign status_crc32       = crc ^ 32'hFFFF_FFFF;
  assign status_crc32_frame = crc_latched;
  assign status_bytes       = c_bytes;

endmodule

`default_nettype wire
`endif
