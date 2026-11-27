`timescale 1ns / 1ps
//////////////////////////////////////////////////////////////////////////////////
// Company: 
// Engineer: 
// 
// Create Date: 08/25/2026 10:07:24 AM
// Design Name: 
// Module Name: axis_packetizer
// Project Name: 
// Target Devices: 
// Tool Versions: 
// Description: 
// 
// Dependencies: 
// 
// Revision:
// Revision 0.01 - File Created
// Additional Comments:
// 
//////////////////////////////////////////////////////////////////////////////////

module axis_packetizer #(
    parameter int DATA_WIDTH   = 128,
    parameter int PACKET_BEATS = 1024
)(
    input  wire                  clk,
    input  wire                  rst_n,

    // AXI4-Stream input from Async FIFO
    input  wire [DATA_WIDTH-1:0] s_axis_tdata,
    input  wire                  s_axis_tvalid,
    output wire                  s_axis_tready,

    // AXI4-Stream output to AXI DMA S2MM
    output wire [DATA_WIDTH-1:0] m_axis_tdata,
    output wire                  m_axis_tvalid,
    input  wire                  m_axis_tready,
    output wire                  m_axis_tlast
);

    // ------------------------------------------------------------
    // Internal signals
    // ------------------------------------------------------------

    localparam int COUNT_WIDTH =
        (PACKET_BEATS <= 1) ? 1 : $clog2(PACKET_BEATS);

    logic [COUNT_WIDTH-1:0] beat_count;

    wire transfer;

    // A beat is transferred only when both VALID and READY are high.
    assign transfer = s_axis_tvalid && m_axis_tready;


    // ------------------------------------------------------------
    // Sequential logic
    // Only beat_count needs to remember previous state.
    // ------------------------------------------------------------

    always_ff @(posedge clk) begin
        if (!rst_n) begin
            beat_count <= '0;
        end
        else if (transfer) begin
            if (beat_count == PACKET_BEATS - 1)
                beat_count <= '0;
            else
                beat_count <= beat_count + 1'b1;
        end
    end


    // ------------------------------------------------------------
    // AXI4-Stream output assignments
    // ------------------------------------------------------------

    // Data passes through unchanged.
    assign m_axis_tdata  = s_axis_tdata;

    // VALID passes forward.
    assign m_axis_tvalid = s_axis_tvalid;

    // READY propagates backward from DMA to FIFO.
    assign s_axis_tready = m_axis_tready;

    // Current beat is the last beat of the packet.
    assign m_axis_tlast =
        s_axis_tvalid &&
        (beat_count == PACKET_BEATS - 1);

endmodule
