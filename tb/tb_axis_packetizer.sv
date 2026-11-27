`timescale 1ns / 1ps
//////////////////////////////////////////////////////////////////////////////////
// Company: 
// Engineer: 
// 
// Create Date: 08/25/2026 10:47:44 AM
// Design Name: 
// Module Name: tb_axis_packetizer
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

module tb_axis_packetizer;

    // ============================================================
    // Parameters
    // ============================================================

    localparam int DATA_WIDTH   = 128;
    localparam int PACKET_BEATS = 4;
    localparam int CLK_PERIOD   = 10;   // 100 MHz


    // ============================================================
    // DUT signals
    // ============================================================

    logic                  clk;
    logic                  rst_n;

    logic [DATA_WIDTH-1:0] s_axis_tdata;
    logic                  s_axis_tvalid;
    wire                   s_axis_tready;

    wire  [DATA_WIDTH-1:0] m_axis_tdata;
    wire                   m_axis_tvalid;
    logic                  m_axis_tready;
    wire                   m_axis_tlast;


    // ============================================================
    // DUT
    // ============================================================

    axis_packetizer #(
        .DATA_WIDTH   (DATA_WIDTH),
        .PACKET_BEATS (PACKET_BEATS)
    ) dut (
        .clk           (clk),
        .rst_n         (rst_n),

        .s_axis_tdata  (s_axis_tdata),
        .s_axis_tvalid (s_axis_tvalid),
        .s_axis_tready (s_axis_tready),

        .m_axis_tdata  (m_axis_tdata),
        .m_axis_tvalid (m_axis_tvalid),
        .m_axis_tready (m_axis_tready),
        .m_axis_tlast  (m_axis_tlast)
    );


    // ============================================================
    // Clock generation
    // ============================================================

    initial begin
        clk = 1'b0;

        forever #(CLK_PERIOD/2)
            clk = ~clk;
    end


    // ============================================================
    // Reference model
    // ============================================================

    integer expected_count;
    integer error_count;

    /*
     * 每個 posedge 檢查：
     *
     * 1. TDATA 是否直接 pass-through
     * 2. TVALID 是否直接 pass-through
     * 3. TREADY 是否由 downstream 傳回 upstream
     * 4. TLAST 是否出現在第 PACKET_BEATS 個有效 transfer
     */
    always @(posedge clk) begin

        if (!rst_n) begin
            expected_count <= 0;
        end
        else begin

            // ----------------------------------------------------
            // Check TDATA
            // ----------------------------------------------------
            if (m_axis_tdata !== s_axis_tdata) begin
                $error(
                    "[ERROR] TDATA mismatch. expected=%h actual=%h",
                    s_axis_tdata,
                    m_axis_tdata
                );

                error_count = error_count + 1;
            end


            // ----------------------------------------------------
            // Check TVALID
            // ----------------------------------------------------
            if (m_axis_tvalid !== s_axis_tvalid) begin
                $error(
                    "[ERROR] TVALID mismatch. s_valid=%b m_valid=%b",
                    s_axis_tvalid,
                    m_axis_tvalid
                );

                error_count = error_count + 1;
            end


            // ----------------------------------------------------
            // Check TREADY
            // ----------------------------------------------------
            if (s_axis_tready !== m_axis_tready) begin
                $error(
                    "[ERROR] TREADY mismatch. s_ready=%b m_ready=%b",
                    s_axis_tready,
                    m_axis_tready
                );

                error_count = error_count + 1;
            end


            // ----------------------------------------------------
            // Check TLAST
            // ----------------------------------------------------
            if (
                m_axis_tlast !==
                (s_axis_tvalid &&
                 (expected_count == PACKET_BEATS - 1))
            ) begin

                $error(
                    "[ERROR] TLAST mismatch. count=%0d valid=%b expected=%b actual=%b",
                    expected_count,
                    s_axis_tvalid,
                    (s_axis_tvalid &&
                     (expected_count == PACKET_BEATS - 1)),
                    m_axis_tlast
                );

                error_count = error_count + 1;
            end


            // ----------------------------------------------------
            // Update reference counter only after handshake
            // ----------------------------------------------------
            if (m_axis_tvalid && m_axis_tready) begin

                if (expected_count == PACKET_BEATS - 1)
                    expected_count <= 0;
                else
                    expected_count <= expected_count + 1;

            end

        end
    end


    // ============================================================
    // Reset task
    // ============================================================

    task automatic reset_dut;
    begin

    rst_n         = 1'b0;
    s_axis_tdata  = '0;
    s_axis_tvalid = 1'b0;
    m_axis_tready = 1'b0;

    repeat (3)
        @(posedge clk);

    @(negedge clk);
    rst_n = 1'b1;

    repeat (2)
        @(posedge clk);

    // Important:
    // Return to the test sequence on a negedge so that
    // stimulus is not changed in the same time slot
    // as the posedge checker.
    @(negedge clk);

    end
    endtask

    // ============================================================
    // Send one beat
    //
    // Used for tests where a bubble between beats is acceptable.
    // ============================================================

    task automatic send_one_beat(
        input logic [DATA_WIDTH-1:0] data
    );
    begin

        @(negedge clk);

        s_axis_tdata  = data;
        s_axis_tvalid = 1'b1;

        // Wait until actual AXI handshake occurs.
        do begin
            @(posedge clk);
        end
        while (!s_axis_tready);

        @(negedge clk);

        s_axis_tvalid = 1'b0;

    end
    endtask

    // ============================================================
// Global AXI4-Stream protocol monitors
//
// These monitors are active for ALL test cases.
//
// AXI rule:
// Once TVALID=1 while TREADY=0, the source must keep
// TVALID and payload stable until the transfer completes.
// ============================================================

logic                  prev_s_stall;
logic [DATA_WIDTH-1:0] prev_s_tdata;

logic                  prev_m_stall;
logic [DATA_WIDTH-1:0] prev_m_tdata;
logic                  prev_m_tlast;


// ------------------------------------------------------------
// Input-side monitor
// Testbench/FIFO model -> Packetizer
// ------------------------------------------------------------
always @(posedge clk) begin
    if (!rst_n) begin
        prev_s_stall <= 1'b0;
        prev_s_tdata <= '0;
    end
    else begin

        // If previous cycle was stalled, the same valid beat
        // must still be presented this cycle.
        if (prev_s_stall) begin

            if (s_axis_tvalid !== 1'b1) begin
                $error(
                    "[AXIS INPUT ERROR] TVALID dropped before handshake."
                );
                error_count = error_count + 1;
            end

            if (s_axis_tdata !== prev_s_tdata) begin
                $error(
                    "[AXIS INPUT ERROR] TDATA changed while stalled. "
                    // synthesis translate_off
                    // expected/actual displayed below
                    // synthesis translate_on
                );

                $display(
                    "    expected = %h",
                    prev_s_tdata
                );

                $display(
                    "    actual   = %h",
                    s_axis_tdata
                );

                error_count = error_count + 1;
            end
        end


        // Remember current beat if it is being stalled.
        if (s_axis_tvalid && !s_axis_tready) begin
            prev_s_stall <= 1'b1;
            prev_s_tdata <= s_axis_tdata;
        end
        else begin
            prev_s_stall <= 1'b0;
        end

    end
end


    // ------------------------------------------------------------
    // Output-side monitor
    // Packetizer -> DMA model
    // ------------------------------------------------------------
    always @(posedge clk) begin
        if (!rst_n) begin
            prev_m_stall <= 1'b0;
            prev_m_tdata <= '0;
            prev_m_tlast <= 1'b0;
        end
        else begin
    
            // If DMA did not accept the previous beat,
            // Packetizer must keep the whole beat stable.
            if (prev_m_stall) begin
    
                if (m_axis_tvalid !== 1'b1) begin
                    $error(
                        "[AXIS OUTPUT ERROR] TVALID dropped before handshake."
                    );
                    error_count = error_count + 1;
                end
    
                if (m_axis_tdata !== prev_m_tdata) begin
                    $error(
                        "[AXIS OUTPUT ERROR] TDATA changed while stalled."
                    );
    
                    $display(
                        "    expected = %h",
                        prev_m_tdata
                    );
    
                    $display(
                        "    actual   = %h",
                        m_axis_tdata
                    );
    
                    error_count = error_count + 1;
                end
    
                if (m_axis_tlast !== prev_m_tlast) begin
                    $error(
                        "[AXIS OUTPUT ERROR] TLAST changed while stalled. expected=%b actual=%b",
                        prev_m_tlast,
                        m_axis_tlast
                    );
    
                    error_count = error_count + 1;
                end
            end
    
    
            // Remember current beat if DMA is stalling it.
            if (m_axis_tvalid && !m_axis_tready) begin
                prev_m_stall <= 1'b1;
                prev_m_tdata <= m_axis_tdata;
                prev_m_tlast <= m_axis_tlast;
            end
            else begin
                prev_m_stall <= 1'b0;
            end
    
        end
    end

    // ============================================================
    // Main test sequence
    // ============================================================

    initial begin

        error_count   = 0;
        expected_count = 0;

        rst_n         = 1'b0;
        s_axis_tdata  = '0;
        s_axis_tvalid = 1'b0;
        m_axis_tready = 1'b0;


        // ========================================================
        // TEST 1
        // Continuous transfer
        // ========================================================

        $display("");
        $display("============================================");
        $display("TEST 1: Continuous transfer");
        $display("============================================");

        reset_dut();

        @(negedge clk);

        m_axis_tready = 1'b1;
        s_axis_tvalid = 1'b1;
        s_axis_tdata  = 128'h1;

        /*
         * Expected:
         *
         * Data      1 2 3 4 5 6 7 8
         * Count     0 1 2 3 0 1 2 3
         * TLAST     0 0 0 1 0 0 0 1
         */

        repeat (8) begin

            @(posedge clk);

            @(negedge clk);

            s_axis_tdata = s_axis_tdata + 1'b1;

        end

        s_axis_tvalid = 1'b0;

        repeat (2)
            @(posedge clk);

        $display("TEST 1 completed.");


        // ========================================================
        // TEST 2
        // Upstream gap
        // TVALID = 0 must NOT advance the counter.
        // ========================================================

        $display("");
        $display("============================================");
        $display("TEST 2: Upstream TVALID gaps");
        $display("============================================");

        reset_dut();

        m_axis_tready = 1'b1;

        // Beat 1
        send_one_beat(128'hA1);

        repeat (2)
            @(posedge clk);

        // Beat 2
        send_one_beat(128'hA2);

        repeat (3)
            @(posedge clk);

        // Beat 3
        send_one_beat(128'hA3);

        repeat (1)
            @(posedge clk);

        // Beat 4 -> TLAST must assert here.
        send_one_beat(128'hA4);

        repeat (2)
            @(posedge clk);

        $display("TEST 2 completed.");


        // ========================================================
        // TEST 3
        // DMA stall in the middle of a packet.
        //
        // TREADY = 0 must NOT advance beat_count.
        // ========================================================

        $display("");
        $display("============================================");
        $display("TEST 3: DMA stall");
        $display("============================================");

        reset_dut();

        m_axis_tready = 1'b1;

        // Successful beat 1
        send_one_beat(128'hB1);

        // Successful beat 2
        send_one_beat(128'hB2);


        // --------------------------------------------------------
        // Present beat 3, but DMA is stalled.
        // --------------------------------------------------------

        @(negedge clk);

        s_axis_tdata  = 128'hB3;
        s_axis_tvalid = 1'b1;
        m_axis_tready = 1'b0;

        // Stall for 3 clocks.
        repeat (3) begin
            @(posedge clk);

            if (m_axis_tlast !== 1'b0) begin
                $error("[ERROR] TEST3: TLAST unexpectedly asserted during middle-beat stall.");
                error_count = error_count + 1;
            end
        end


        // --------------------------------------------------------
        // Release DMA.
        // Beat 3 can now transfer.
        // --------------------------------------------------------

        @(negedge clk);
        m_axis_tready = 1'b1;

        @(posedge clk);

        @(negedge clk);
        s_axis_tvalid = 1'b0;


        // Beat 4 -> should now be TLAST.
        send_one_beat(128'hB4);

        repeat (2)
            @(posedge clk);

        $display("TEST 3 completed.");


        // ========================================================
        // TEST 4
        // Stall exactly on the final beat.
        //
        // This is the most important corner case.
        // TLAST and data must remain asserted/stable while
        // TREADY = 0.
        // ========================================================

        $display("");
        $display("============================================");
        $display("TEST 4: Last-beat stall");
        $display("============================================");

        reset_dut();

        m_axis_tready = 1'b1;

        // First three successful beats.
        send_one_beat(128'hC1);
        send_one_beat(128'hC2);
        send_one_beat(128'hC3);


        // --------------------------------------------------------
        // Fourth beat = final beat.
        // Hold DMA not ready.
        // --------------------------------------------------------

        @(negedge clk);

        s_axis_tdata  = 128'hDEADBEEF_DEADBEEF_DEADBEEF_DEADBEEF;
        s_axis_tvalid = 1'b1;
        m_axis_tready = 1'b0;


        // TLAST must remain high for all stalled cycles.
        repeat (3) begin

            @(posedge clk);

            if (m_axis_tlast !== 1'b1) begin
                $error(
                    "[ERROR] TEST4: TLAST did not remain asserted during final-beat stall."
                );

                error_count = error_count + 1;
            end

            if (
                m_axis_tdata !==
                128'hDEADBEEF_DEADBEEF_DEADBEEF_DEADBEEF
            ) begin

                $error(
                    "[ERROR] TEST4: TDATA changed during stall."
                );

                error_count = error_count + 1;
            end

        end


        // --------------------------------------------------------
        // Release DMA.
        //
        // This clock transfers the final beat.
        // --------------------------------------------------------

        @(negedge clk);

        m_axis_tready = 1'b1;

        @(posedge clk);


        // --------------------------------------------------------
        // Next packet begins.
        //
        // TLAST must no longer be asserted.
        // --------------------------------------------------------

        @(negedge clk);

        s_axis_tdata = 128'hD1;

        @(posedge clk);

        if (m_axis_tlast !== 1'b0) begin

            $error(
                "[ERROR] TEST4: TLAST did not clear after final beat handshake."
            );

            error_count = error_count + 1;

        end


        @(negedge clk);

        s_axis_tvalid = 1'b0;


        repeat (3)
            @(posedge clk);


        // ========================================================
        // Final result
        // ========================================================

        $display("");
        $display("============================================");

        if (error_count == 0) begin

            $display("ALL TESTS PASSED");
            $display("TEST 1: Continuous transfer    PASS");
            $display("TEST 2: Upstream gap           PASS");
            $display("TEST 3: DMA stall              PASS");
            $display("TEST 4: Last-beat stall        PASS");

        end
        else begin

            $display("TEST FAILED");
            $display("Total errors = %0d", error_count);

        end

        $display("============================================");
        $display("");

        $finish;

    end

endmodule