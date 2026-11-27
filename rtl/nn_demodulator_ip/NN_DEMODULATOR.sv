// NN_DEMODULATOR
// Fixed A2 folded_v8 V8-COMB AXI4-Stream packaging wrapper.
// Arithmetic ABI: A2-CIFG-H20-D48-W12A12C16-ARITH-v1
//
// This wrapper deliberately has no synthesis-time datapath parameters.  It
// collects one signed-s12 D48 vector while the qualified core is running and
// reserves output FIFO slots before launch so output backpressure can never
// overwrite or drop a stateful decision.
`ifndef NN_DEMODULATOR_SV
`define NN_DEMODULATOR_SV
module NN_DEMODULATOR (
    (* X_INTERFACE_INFO = "xilinx.com:signal:clock:1.0 aclk CLK",
       X_INTERFACE_PARAMETER = "ASSOCIATED_BUSIF S_AXIS_FEATURE:M_AXIS_DECISION, ASSOCIATED_RESET aresetn, FREQ_HZ 100000000, PHASE 0.000" *)
    input  logic        aclk,
    (* X_INTERFACE_INFO = "xilinx.com:signal:reset:1.0 aresetn RST",
       X_INTERFACE_PARAMETER = "POLARITY ACTIVE_LOW" *)
    input  logic        aresetn,

    (* X_INTERFACE_INFO = "xilinx.com:interface:axis:1.0 S_AXIS_FEATURE TDATA" *)
    input  logic [15:0] s_axis_feature_tdata,
    (* X_INTERFACE_INFO = "xilinx.com:interface:axis:1.0 S_AXIS_FEATURE TVALID" *)
    input  logic        s_axis_feature_tvalid,
    (* X_INTERFACE_INFO = "xilinx.com:interface:axis:1.0 S_AXIS_FEATURE TREADY" *)
    output logic        s_axis_feature_tready,
    (* X_INTERFACE_INFO = "xilinx.com:interface:axis:1.0 S_AXIS_FEATURE TLAST" *)
    input  logic        s_axis_feature_tlast,
    (* X_INTERFACE_INFO = "xilinx.com:interface:axis:1.0 S_AXIS_FEATURE TUSER" *)
    input  logic [1:0]  s_axis_feature_tuser,

    (* X_INTERFACE_INFO = "xilinx.com:interface:axis:1.0 M_AXIS_DECISION TDATA" *)
    output logic [7:0]  m_axis_decision_tdata,
    (* X_INTERFACE_INFO = "xilinx.com:interface:axis:1.0 M_AXIS_DECISION TVALID" *)
    output logic        m_axis_decision_tvalid,
    (* X_INTERFACE_INFO = "xilinx.com:interface:axis:1.0 M_AXIS_DECISION TREADY" *)
    input  logic        m_axis_decision_tready,
    (* X_INTERFACE_INFO = "xilinx.com:interface:axis:1.0 M_AXIS_DECISION TLAST" *)
    output logic        m_axis_decision_tlast,
    (* X_INTERFACE_INFO = "xilinx.com:interface:axis:1.0 M_AXIS_DECISION TUSER" *)
    output logic [0:0]  m_axis_decision_tuser,

    // Read-only identification and observability.  These are separate from
    // the streaming datapath and do not configure the frozen implementation.
    output logic [31:0] model_abi_id,
    output logic [31:0] status_feature_accepted_count,
    output logic [31:0] status_vector_accepted_count,
    output logic [31:0] status_core_launch_count,
    output logic [31:0] status_recurrent_commit_count,
    output logic [31:0] status_decision_produced_count,
    output logic [31:0] status_decision_accepted_count,
    output logic [31:0] status_frame_reset_count,
    output logic [31:0] status_core_downstream_stall_count,
    output logic [31:0] status_drop_count,
    output logic [2:0]  status_max_outstanding,
    output logic        status_protocol_error,
    output logic        status_fifo_overflow,
    output logic        status_vector_error
);
  localparam logic [31:0] MODEL_ABI_ID = 32'hA2C1_2001;
  localparam logic [2:0]  RESULT_DEPTH = 3'd4;

  // The V8 core snapshots all 48 values on core_launch.  One register bank is
  // therefore sufficient: on a launch edge the core reads the old complete
  // vector while this wrapper may write feature 0 of the following vector.
  logic signed [11:0] feature_bank [0:47];
  logic [5:0] collect_index;
  logic       vector_full;
  logic       vector_frame_start;
  logic       vector_frame_end;
  logic       expect_frame_start;

  // Four reservation entries cover every already-launched decision even if
  // M_AXIS stalls indefinitely.  An entry is reserved at core launch, filled
  // at the core's one-cycle out_valid pulse, and freed only on AXI handshake.
  logic [1:0] decision_fifo [0:3];
  logic       frame_start_fifo [0:3];
  logic       frame_end_fifo [0:3];
  logic [3:0] result_ready;
  logic [1:0] result_head;
  logic [1:0] result_tail;
  logic [1:0] result_produce;
  logic [2:0] outstanding_count;

  logic core_in_valid;
  logic core_in_ready;
  logic core_frame_start;
  logic core_rec_valid;
  logic core_out_valid;
  logic [1:0] core_decision;
  logic [31:0] core_cnt_in;
  logic [31:0] core_cnt_dec;
  logic [31:0] core_cnt_downstream_stall;

  logic core_launch;
  logic feature_fire;
  logic decision_fire;
  logic sign_extension_ok;

  assign model_abi_id = MODEL_ABI_ID;
  assign status_core_launch_count = core_cnt_in;
  assign status_core_downstream_stall_count = core_cnt_downstream_stall;
  assign status_drop_count = 32'd0;

  assign core_in_valid = vector_full && (outstanding_count < RESULT_DEPTH);
  assign core_frame_start = vector_frame_start;
  assign core_launch = core_in_valid && core_in_ready;

  // A full vector bank is released on the same edge that the core snapshots
  // it, allowing feature 0 of the next vector to be accepted on that edge.
  assign s_axis_feature_tready = aresetn && (!vector_full || core_launch);
  assign feature_fire = s_axis_feature_tvalid && s_axis_feature_tready;
  assign sign_extension_ok =
      (s_axis_feature_tdata[15:12] == {4{s_axis_feature_tdata[11]}});

  assign m_axis_decision_tvalid = aresetn && result_ready[result_head];
  assign m_axis_decision_tdata =
      {6'd0, decision_fifo[result_head]};
  assign m_axis_decision_tuser[0] = frame_start_fifo[result_head];
  assign m_axis_decision_tlast = frame_end_fifo[result_head];
  assign decision_fire = m_axis_decision_tvalid && m_axis_decision_tready;

  a2f_core u_core (
      .clk(aclk),
      .rst_n(aresetn),
      .in_valid(core_in_valid),
      .in_ready(core_in_ready),
      .frame_start(core_frame_start),
      .x(feature_bank),
      .rec_v(core_rec_valid),
      .out_valid(core_out_valid),
      .decision(core_decision),
      .cnt_in(core_cnt_in),
      .cnt_dec(core_cnt_dec),
      .cnt_downstream_stall(core_cnt_downstream_stall)
  );

  always_ff @(posedge aclk or negedge aresetn) begin : p_wrapper_state
    if (!aresetn) begin
      collect_index <= 6'd0;
      vector_full <= 1'b0;
      vector_frame_start <= 1'b0;
      vector_frame_end <= 1'b0;
      expect_frame_start <= 1'b1;

      result_ready <= 4'b0000;
      result_head <= 2'd0;
      result_tail <= 2'd0;
      result_produce <= 2'd0;
      outstanding_count <= 3'd0;

      status_feature_accepted_count <= 32'd0;
      status_vector_accepted_count <= 32'd0;
      status_recurrent_commit_count <= 32'd0;
      status_decision_produced_count <= 32'd0;
      status_decision_accepted_count <= 32'd0;
      status_frame_reset_count <= 32'd0;
      status_max_outstanding <= 3'd0;
      status_protocol_error <= 1'b0;
      status_fifo_overflow <= 1'b0;
      status_vector_error <= 1'b0;

      for (int d = 0; d < 48; d++) feature_bank[d] <= '0;
      for (int q = 0; q < 4; q++) begin
        decision_fifo[q] <= 2'd0;
        frame_start_fifo[q] <= 1'b0;
        frame_end_fifo[q] <= 1'b0;
      end
    end else begin
      // Reserve output storage before recurrence is allowed to advance.
      if (core_launch) begin
        result_ready[result_tail] <= 1'b0;
        frame_start_fifo[result_tail] <= vector_frame_start;
        frame_end_fifo[result_tail] <= vector_frame_end;
        result_tail <= result_tail + 2'd1;
        vector_full <= 1'b0;
        if (vector_frame_start)
          status_frame_reset_count <= status_frame_reset_count + 32'd1;
      end

      // Convert the qualified core's pulse output into persistent AXI state.
      if (core_out_valid) begin
        if ((outstanding_count == 3'd0)
            || result_ready[result_produce]) begin
          status_fifo_overflow <= 1'b1;
          status_protocol_error <= 1'b1;
        end else begin
          decision_fifo[result_produce] <= core_decision;
          result_ready[result_produce] <= 1'b1;
          result_produce <= result_produce + 2'd1;
          status_decision_produced_count <=
              status_decision_produced_count + 32'd1;
        end
      end

      if (decision_fire) begin
        result_ready[result_head] <= 1'b0;
        result_head <= result_head + 2'd1;
        status_decision_accepted_count <=
            status_decision_accepted_count + 32'd1;
      end

      case ({core_launch, decision_fire})
        2'b10: outstanding_count <= outstanding_count + 3'd1;
        2'b01: outstanding_count <= outstanding_count - 3'd1;
        default: outstanding_count <= outstanding_count;
      endcase
      if (core_launch && !decision_fire
          && (outstanding_count + 3'd1 > status_max_outstanding))
        status_max_outstanding <= outstanding_count + 3'd1;

      if (core_rec_valid)
        status_recurrent_commit_count <=
            status_recurrent_commit_count + 32'd1;

      // Input accounting and vector formation advance only on AXI transfer.
      if (feature_fire) begin
        feature_bank[collect_index] <=
            $signed(s_axis_feature_tdata[11:0]);
        status_feature_accepted_count <=
            status_feature_accepted_count + 32'd1;

        if (!sign_extension_ok) status_protocol_error <= 1'b1;

        if (collect_index == 6'd0) begin
          vector_frame_start <= s_axis_feature_tuser[0];
          vector_frame_end <= 1'b0;
          if (s_axis_feature_tuser[0] != expect_frame_start) begin
            status_protocol_error <= 1'b1;
            status_vector_error <= 1'b1;
          end
          expect_frame_start <= 1'b0;
        end else if (s_axis_feature_tuser[0]) begin
          status_protocol_error <= 1'b1;
          status_vector_error <= 1'b1;
        end

        if ((collect_index != 6'd47) && s_axis_feature_tuser[1]) begin
          status_protocol_error <= 1'b1;
          status_vector_error <= 1'b1;
        end

        if (s_axis_feature_tlast != (collect_index == 6'd47)) begin
          status_protocol_error <= 1'b1;
          status_vector_error <= 1'b1;
        end

        if (collect_index == 6'd47) begin
          if (s_axis_feature_tuser[0]) begin
            status_protocol_error <= 1'b1;
            status_vector_error <= 1'b1;
          end
          vector_frame_end <= s_axis_feature_tuser[1];
          vector_full <= 1'b1;
          collect_index <= 6'd0;
          status_vector_accepted_count <=
              status_vector_accepted_count + 32'd1;
          if (s_axis_feature_tuser[1]) expect_frame_start <= 1'b1;
        end else begin
          collect_index <= collect_index + 6'd1;
        end
      end
    end
  end

`ifndef SYNTHESIS
  // Protocol diagnostics supplement, but never replace, the synthesizable
  // sticky status above.
  logic input_stalled;
  logic [15:0] stalled_input_data;
  logic stalled_input_last;
  logic [1:0] stalled_input_user;
  logic output_stalled;
  logic [7:0] stalled_output_data;
  logic stalled_output_last;
  logic [0:0] stalled_output_user;

  always_ff @(posedge aclk or negedge aresetn) begin
    if (!aresetn) begin
      input_stalled <= 1'b0;
      output_stalled <= 1'b0;
      stalled_input_data <= '0;
      stalled_input_last <= 1'b0;
      stalled_input_user <= '0;
      stalled_output_data <= '0;
      stalled_output_last <= 1'b0;
      stalled_output_user <= '0;
    end else begin
      if (input_stalled
          && (!s_axis_feature_tvalid
              || s_axis_feature_tdata != stalled_input_data
              || s_axis_feature_tlast != stalled_input_last
              || s_axis_feature_tuser != stalled_input_user))
        $error("S_AXIS_FEATURE changed while TVALID && !TREADY");
      if (output_stalled
          && (!m_axis_decision_tvalid
              || m_axis_decision_tdata != stalled_output_data
              || m_axis_decision_tlast != stalled_output_last
              || m_axis_decision_tuser != stalled_output_user))
        $error("M_AXIS_DECISION changed while TVALID && !TREADY");

      input_stalled <= s_axis_feature_tvalid
                       && !s_axis_feature_tready;
      if (s_axis_feature_tvalid && !s_axis_feature_tready) begin
        stalled_input_data <= s_axis_feature_tdata;
        stalled_input_last <= s_axis_feature_tlast;
        stalled_input_user <= s_axis_feature_tuser;
      end
      output_stalled <= m_axis_decision_tvalid
                        && !m_axis_decision_tready;
      if (m_axis_decision_tvalid && !m_axis_decision_tready) begin
        stalled_output_data <= m_axis_decision_tdata;
        stalled_output_last <= m_axis_decision_tlast;
        stalled_output_user <= m_axis_decision_tuser;
      end

      if (feature_fire && !sign_extension_ok)
        $error("S_AXIS_FEATURE TDATA[15:12] is not sign extension");
      if (feature_fire
          && (s_axis_feature_tlast != (collect_index == 6'd47)))
        $error("S_AXIS_FEATURE TLAST is not exactly on feature 47");
      if (feature_fire && s_axis_feature_tuser[0]
          && (collect_index != 6'd0))
        $error("FRAME_START is not on feature 0");
      if (feature_fire && s_axis_feature_tuser[1]
          && (collect_index != 6'd47))
        $error("FRAME_END is not on feature 47");
      if (core_launch && !vector_full)
        $error("core launch without a complete accepted D48 vector");
      if (core_out_valid
          && ((outstanding_count == 3'd0)
              || result_ready[result_produce]))
        $error("core decision has no safe reserved output slot");
    end
  end
`endif
endmodule
`endif
