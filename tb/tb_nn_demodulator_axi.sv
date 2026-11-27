// Full packaged-wrapper qualification for NN_DEMODULATOR.
// Replays all 1,530 decisions in continuous and randomized AXI modes, then
// suppresses only FRAME_START at step 510 for the frozen state-sensitivity
// signature.
module tb_nn_demodulator_axi;
  localparam integer STEPS = 1530;
  localparam integer FEATURES = STEPS * 48;
  localparam integer PHASE_IDLE = 0;
  localparam integer PHASE_PERF = 1;
  localparam integer PHASE_RANDOM = 2;
  localparam integer PHASE_NEGATIVE = 3;

  logic [11:0] golden_feature [0:FEATURES-1];
  logic [15:0] golden_pre [0:STEPS*60-1];
  logic [11:0] golden_hidden [0:STEPS*20-1];
  logic [15:0] golden_cell [0:STEPS*20-1];
  logic [1:0] golden_decision [0:STEPS-1];
  logic [1:0] golden_frame [0:STEPS-1];

  logic aclk = 1'b0;
  logic aresetn = 1'b0;
  logic [15:0] s_axis_feature_tdata;
  logic s_axis_feature_tvalid;
  logic s_axis_feature_tready;
  logic s_axis_feature_tlast;
  logic [1:0] s_axis_feature_tuser;
  logic [7:0] m_axis_decision_tdata;
  logic m_axis_decision_tvalid;
  logic m_axis_decision_tready;
  logic m_axis_decision_tlast;
  logic [0:0] m_axis_decision_tuser;
  logic [31:0] model_abi_id;
  logic [31:0] status_feature_accepted_count;
  logic [31:0] status_vector_accepted_count;
  logic [31:0] status_core_launch_count;
  logic [31:0] status_recurrent_commit_count;
  logic [31:0] status_decision_produced_count;
  logic [31:0] status_decision_accepted_count;
  logic [31:0] status_frame_reset_count;
  logic [31:0] status_core_downstream_stall_count;
  logic [31:0] status_drop_count;
  logic [2:0] status_max_outstanding;
  logic status_protocol_error;
  logic status_fifo_overflow;
  logic status_vector_error;

  NN_DEMODULATOR dut (
      .aclk(aclk), .aresetn(aresetn),
      .s_axis_feature_tdata(s_axis_feature_tdata),
      .s_axis_feature_tvalid(s_axis_feature_tvalid),
      .s_axis_feature_tready(s_axis_feature_tready),
      .s_axis_feature_tlast(s_axis_feature_tlast),
      .s_axis_feature_tuser(s_axis_feature_tuser),
      .m_axis_decision_tdata(m_axis_decision_tdata),
      .m_axis_decision_tvalid(m_axis_decision_tvalid),
      .m_axis_decision_tready(m_axis_decision_tready),
      .m_axis_decision_tlast(m_axis_decision_tlast),
      .m_axis_decision_tuser(m_axis_decision_tuser),
      .model_abi_id(model_abi_id),
      .status_feature_accepted_count(status_feature_accepted_count),
      .status_vector_accepted_count(status_vector_accepted_count),
      .status_core_launch_count(status_core_launch_count),
      .status_recurrent_commit_count(status_recurrent_commit_count),
      .status_decision_produced_count(status_decision_produced_count),
      .status_decision_accepted_count(status_decision_accepted_count),
      .status_frame_reset_count(status_frame_reset_count),
      .status_core_downstream_stall_count(
          status_core_downstream_stall_count),
      .status_drop_count(status_drop_count),
      .status_max_outstanding(status_max_outstanding),
      .status_protocol_error(status_protocol_error),
      .status_fifo_overflow(status_fifo_overflow),
      .status_vector_error(status_vector_error)
  );
  always #5 aclk = ~aclk;

  integer phase;
  integer monitor_enable;
  integer cycle_count;
  integer failures;
  integer mismatch_decision;
  integer mismatch_metadata;
  integer monitor_feature_count;
  integer monitor_vector_count;
  integer monitor_output_count;
  integer monitor_production_count;
  integer monitor_launch_count;
  integer monitor_rec_count;
  integer monitor_logit_count;
  integer monitor_feature_index;
  integer input_tlast_count;
  integer input_frame_start_count;
  integer input_frame_end_count;
  integer output_frame_start_count;
  integer output_tlast_count;
  integer input_backpressure_cycles;
  integer output_backpressure_cycles;

  integer first_vector_start_cycle;
  integer previous_vector_start_cycle;
  integer vector_start_ii_min;
  integer vector_start_ii_max;
  integer first_vector_complete_cycle;
  integer previous_vector_complete_cycle;
  integer vector_complete_ii_min;
  integer vector_complete_ii_max;
  integer first_launch_cycle;
  integer previous_launch_cycle;
  integer launch_ii_min;
  integer launch_ii_max;
  integer first_rec_cycle;
  integer previous_rec_cycle;
  integer rec_ii_min;
  integer rec_ii_max;
  integer first_logit_cycle;
  integer previous_logit_cycle;
  integer logit_ii_min;
  integer logit_ii_max;
  integer first_production_cycle;
  integer previous_production_cycle;
  integer production_ii_min;
  integer production_ii_max;
  integer first_accept_cycle;
  integer previous_accept_cycle;
  integer accept_ii_min;
  integer accept_ii_max;
  integer perf_vector_start_cycle [0:STEPS-1];
  integer first_feature_to_decision_first;
  integer first_feature_to_decision_min;
  integer first_feature_to_decision_max;

  integer negative_pre_mismatch;
  integer negative_hidden_mismatch;
  integer negative_cell_mismatch;
  integer negative_decision_mismatch;
  integer negative_rec_index;
  integer negative_decision_index;

  integer directed_midvector_gap;
  integer directed_before_47_gap;
  integer directed_frame_start_gap;
  integer directed_frame_end_gap;
  integer random_input_gap_cycles;
  integer first_output_stall_observed;
  integer final_output_stall_observed;
  integer long_output_stall_done;
  integer short_output_bursts;
  integer first_stall_count;
  integer final_stall_count;
  integer long_stall_count;
  integer short_stall_remaining;
  logic [31:0] output_prng;

  function automatic [31:0] prng_next(input [31:0] value);
    reg [31:0] work;
    begin
      work = value;
      work = work ^ (work << 13);
      work = work ^ (work >> 17);
      work = work ^ (work << 5);
      prng_next = work;
    end
  endfunction

  task automatic update_interval(
      input integer current_cycle,
      inout integer previous_cycle,
      inout integer minimum_interval,
      inout integer maximum_interval);
    integer interval;
    begin
      interval = current_cycle - previous_cycle;
      if (interval < minimum_interval) minimum_interval = interval;
      if (interval > maximum_interval) maximum_interval = interval;
      previous_cycle = current_cycle;
    end
  endtask

  task automatic reset_metrics;
    begin
      cycle_count = 0;
      mismatch_decision = 0;
      mismatch_metadata = 0;
      monitor_feature_count = 0;
      monitor_vector_count = 0;
      monitor_output_count = 0;
      monitor_production_count = 0;
      monitor_launch_count = 0;
      monitor_rec_count = 0;
      monitor_logit_count = 0;
      monitor_feature_index = 0;
      input_tlast_count = 0;
      input_frame_start_count = 0;
      input_frame_end_count = 0;
      output_frame_start_count = 0;
      output_tlast_count = 0;
      input_backpressure_cycles = 0;
      output_backpressure_cycles = 0;
      first_vector_start_cycle = -1;
      previous_vector_start_cycle = -1;
      vector_start_ii_min = 1000000000;
      vector_start_ii_max = 0;
      first_vector_complete_cycle = -1;
      previous_vector_complete_cycle = -1;
      vector_complete_ii_min = 1000000000;
      vector_complete_ii_max = 0;
      first_launch_cycle = -1;
      previous_launch_cycle = -1;
      launch_ii_min = 1000000000;
      launch_ii_max = 0;
      first_rec_cycle = -1;
      previous_rec_cycle = -1;
      rec_ii_min = 1000000000;
      rec_ii_max = 0;
      first_logit_cycle = -1;
      previous_logit_cycle = -1;
      logit_ii_min = 1000000000;
      logit_ii_max = 0;
      first_production_cycle = -1;
      previous_production_cycle = -1;
      production_ii_min = 1000000000;
      production_ii_max = 0;
      first_accept_cycle = -1;
      previous_accept_cycle = -1;
      accept_ii_min = 1000000000;
      accept_ii_max = 0;
      first_feature_to_decision_first = -1;
      first_feature_to_decision_min = 1000000000;
      first_feature_to_decision_max = 0;
      negative_pre_mismatch = 0;
      negative_hidden_mismatch = 0;
      negative_cell_mismatch = 0;
      negative_decision_mismatch = 0;
      negative_rec_index = 0;
      negative_decision_index = 0;
      directed_midvector_gap = 0;
      directed_before_47_gap = 0;
      directed_frame_start_gap = 0;
      directed_frame_end_gap = 0;
      random_input_gap_cycles = 0;
      first_output_stall_observed = 0;
      final_output_stall_observed = 0;
      long_output_stall_done = 0;
      short_output_bursts = 0;
      first_stall_count = 0;
      final_stall_count = 0;
      long_stall_count = 0;
      short_stall_remaining = 0;
      output_prng = 32'h51A2_8E3D;
    end
  endtask

  task automatic reset_dut;
    begin
      monitor_enable = 0;
      aresetn = 1'b0;
      s_axis_feature_tvalid = 1'b0;
      s_axis_feature_tdata = 16'd0;
      s_axis_feature_tlast = 1'b0;
      s_axis_feature_tuser = 2'd0;
      m_axis_decision_tready = 1'b0;
      repeat (6) @(posedge aclk);
      @(negedge aclk);
      reset_metrics();
      aresetn = 1'b1;
      monitor_enable = 1;
    end
  endtask

  task automatic drive_all_features(
      input integer randomize_gaps,
      input integer suppress_step_510);
    integer beat;
    integer vector_index;
    integer feature_index;
    integer accepted;
    integer gap_cycles;
    logic [31:0] input_prng;
    logic [11:0] feature_word;
    begin
      beat = 0;
      input_prng = 32'hA241_C0DE;
      s_axis_feature_tvalid = 1'b0;
      @(negedge aclk);
      while (beat < FEATURES) begin
        vector_index = beat / 48;
        feature_index = beat % 48;
        gap_cycles = 0;
        if (randomize_gaps) begin
          if ((vector_index == 7) && (feature_index == 17)) begin
            gap_cycles = 5;
            directed_midvector_gap = 1;
          end else if ((vector_index == 8) && (feature_index == 47)) begin
            gap_cycles = 4;
            directed_before_47_gap = 1;
          end else if (((vector_index == 510)
                        || (vector_index == 1020))
                       && (feature_index == 0)) begin
            gap_cycles = 6;
            directed_frame_start_gap = directed_frame_start_gap + 1;
          end else if (((vector_index == 509)
                        || (vector_index == 1019)
                        || (vector_index == 1529))
                       && (feature_index == 47)) begin
            gap_cycles = 6;
            directed_frame_end_gap = directed_frame_end_gap + 1;
          end else begin
            input_prng = prng_next(input_prng);
            if (input_prng[4:0] == 5'd0)
              gap_cycles = 1 + input_prng[7:6];
          end
        end

        repeat (gap_cycles) begin
          s_axis_feature_tvalid = 1'b0;
          s_axis_feature_tlast = 1'b0;
          s_axis_feature_tuser = 2'd0;
          random_input_gap_cycles = random_input_gap_cycles + 1;
          @(posedge aclk);
          @(negedge aclk);
        end

        feature_word = golden_feature[beat];
        s_axis_feature_tdata =
            {{4{feature_word[11]}}, feature_word};
        s_axis_feature_tlast = (feature_index == 47);
        s_axis_feature_tuser = 2'd0;
        if (feature_index == 0)
          s_axis_feature_tuser[0] =
              ((suppress_step_510 != 0) && (vector_index == 510))
              ? 1'b0 : golden_frame[vector_index][0];
        if (feature_index == 47)
          s_axis_feature_tuser[1] = golden_frame[vector_index][1];
        s_axis_feature_tvalid = 1'b1;

        accepted = 0;
        while (!accepted) begin
          @(posedge aclk);
          if (s_axis_feature_tvalid && s_axis_feature_tready)
            accepted = 1;
          @(negedge aclk);
        end
        beat = beat + 1;
      end
      s_axis_feature_tvalid = 1'b0;
      s_axis_feature_tdata = 16'd0;
      s_axis_feature_tlast = 1'b0;
      s_axis_feature_tuser = 2'd0;
    end
  endtask

  // Output-ready generator.  The randomized phase includes a first-decision
  // stall, a 600-cycle capacity-fill stall, short random bursts, and a stall
  // that holds the final TLAST decision stable for nine cycles.
  always @(negedge aclk) begin
    if (!aresetn) begin
      m_axis_decision_tready = 1'b0;
    end else if ((phase == PHASE_PERF) || (phase == PHASE_NEGATIVE)) begin
      m_axis_decision_tready = 1'b1;
    end else if (phase == PHASE_RANDOM) begin
      output_prng = prng_next(output_prng);
      if (!first_output_stall_observed) begin
        m_axis_decision_tready = 1'b0;
        if (m_axis_decision_tvalid) begin
          first_stall_count = first_stall_count + 1;
          if (first_stall_count >= 7)
            first_output_stall_observed = 1;
        end
      end else if (!long_output_stall_done
                   && (status_vector_accepted_count >= 32'd100)) begin
        m_axis_decision_tready = 1'b0;
        long_stall_count = long_stall_count + 1;
        if (long_stall_count >= 600)
          long_output_stall_done = 1;
      end else if (!final_output_stall_observed
                   && (status_decision_accepted_count == 32'd1529)) begin
        m_axis_decision_tready = 1'b0;
        if (m_axis_decision_tvalid && m_axis_decision_tlast) begin
          final_stall_count = final_stall_count + 1;
          if (final_stall_count >= 9)
            final_output_stall_observed = 1;
        end
      end else if (short_stall_remaining > 0) begin
        m_axis_decision_tready = 1'b0;
        short_stall_remaining = short_stall_remaining - 1;
      end else if ((output_prng[5:0] == 6'd0)
                   && (status_decision_accepted_count < 32'd1529)) begin
        m_axis_decision_tready = 1'b0;
        short_stall_remaining = 1 + output_prng[8:7];
        short_output_bursts = short_output_bursts + 1;
      end else begin
        m_axis_decision_tready = 1'b1;
      end
    end else begin
      m_axis_decision_tready = 1'b0;
    end
  end

  always @(posedge aclk) begin
    if (!aresetn) begin
      cycle_count = 0;
    end else if (monitor_enable) begin
      cycle_count = cycle_count + 1;
      if (s_axis_feature_tvalid && !s_axis_feature_tready)
        input_backpressure_cycles = input_backpressure_cycles + 1;
      if (m_axis_decision_tvalid && !m_axis_decision_tready)
        output_backpressure_cycles = output_backpressure_cycles + 1;

      if (s_axis_feature_tvalid && s_axis_feature_tready) begin
        if (monitor_feature_index == 0) begin
          if (first_vector_start_cycle < 0)
            first_vector_start_cycle = cycle_count;
          if ((phase == PHASE_PERF) && (monitor_vector_count < STEPS))
            perf_vector_start_cycle[monitor_vector_count] = cycle_count;
          // Ignore the unavoidable first 48-cycle fill interval when
          // reporting steady vector-start II.
          if (monitor_vector_count > 1)
            update_interval(cycle_count, previous_vector_start_cycle,
                            vector_start_ii_min, vector_start_ii_max);
          else
            previous_vector_start_cycle = cycle_count;
          if (s_axis_feature_tuser[0])
            input_frame_start_count = input_frame_start_count + 1;
        end
        if (s_axis_feature_tlast)
          input_tlast_count = input_tlast_count + 1;
        if (s_axis_feature_tuser[1])
          input_frame_end_count = input_frame_end_count + 1;
        monitor_feature_count = monitor_feature_count + 1;

        if (monitor_feature_index == 47) begin
          if (first_vector_complete_cycle < 0)
            first_vector_complete_cycle = cycle_count;
          if (monitor_vector_count > 1)
            update_interval(cycle_count, previous_vector_complete_cycle,
                            vector_complete_ii_min,
                            vector_complete_ii_max);
          else
            previous_vector_complete_cycle = cycle_count;
          monitor_feature_index = 0;
          monitor_vector_count = monitor_vector_count + 1;
        end else begin
          monitor_feature_index = monitor_feature_index + 1;
        end
      end

      if (dut.core_launch) begin
        if (first_launch_cycle < 0) first_launch_cycle = cycle_count;
        if (monitor_launch_count > 0)
          update_interval(cycle_count, previous_launch_cycle,
                          launch_ii_min, launch_ii_max);
        else
          previous_launch_cycle = cycle_count;
        monitor_launch_count = monitor_launch_count + 1;
      end

      if (dut.core_rec_valid) begin
        if (first_rec_cycle < 0) first_rec_cycle = cycle_count;
        if (monitor_rec_count > 0)
          update_interval(cycle_count, previous_rec_cycle,
                          rec_ii_min, rec_ii_max);
        else
          previous_rec_cycle = cycle_count;
        monitor_rec_count = monitor_rec_count + 1;

        if (phase == PHASE_NEGATIVE) begin
          for (int row = 0; row < 60; row++)
            if (dut.u_core.u_rec.pre[row]
                !== golden_pre[negative_rec_index*60+row])
              negative_pre_mismatch = negative_pre_mismatch + 1;
          for (int hidden = 0; hidden < 20; hidden++) begin
            if (dut.u_core.u_rec.h_out[hidden]
                !== golden_hidden[negative_rec_index*20+hidden])
              negative_hidden_mismatch = negative_hidden_mismatch + 1;
            if (dut.u_core.u_rec.c_out[hidden]
                !== golden_cell[negative_rec_index*20+hidden])
              negative_cell_mismatch = negative_cell_mismatch + 1;
          end
          negative_rec_index = negative_rec_index + 1;
        end
      end

      if (dut.u_core.u_lnfc.logit_reg_valid) begin
        if (first_logit_cycle < 0) first_logit_cycle = cycle_count;
        if (monitor_logit_count > 0)
          update_interval(cycle_count, previous_logit_cycle,
                          logit_ii_min, logit_ii_max);
        else
          previous_logit_cycle = cycle_count;
        monitor_logit_count = monitor_logit_count + 1;
      end

      if (dut.core_out_valid) begin
        if (first_production_cycle < 0)
          first_production_cycle = cycle_count;
        if (monitor_production_count > 0)
          update_interval(cycle_count, previous_production_cycle,
                          production_ii_min, production_ii_max);
        else
          previous_production_cycle = cycle_count;
        if (phase != PHASE_NEGATIVE
            && (dut.core_decision
                !== golden_decision[monitor_production_count]))
          mismatch_decision = mismatch_decision + 1;
        if (phase == PHASE_NEGATIVE) begin
          if (dut.core_decision
              !== golden_decision[negative_decision_index])
            negative_decision_mismatch = negative_decision_mismatch + 1;
          negative_decision_index = negative_decision_index + 1;
        end
        monitor_production_count = monitor_production_count + 1;
      end

      if (m_axis_decision_tvalid && m_axis_decision_tready) begin
        if (first_accept_cycle < 0) first_accept_cycle = cycle_count;
        if (monitor_output_count > 0)
          update_interval(cycle_count, previous_accept_cycle,
                          accept_ii_min, accept_ii_max);
        else
          previous_accept_cycle = cycle_count;

        if (phase != PHASE_NEGATIVE) begin
          if ((m_axis_decision_tdata[7:2] != 6'd0)
              || (m_axis_decision_tdata[1:0]
                  !== golden_decision[monitor_output_count]))
            mismatch_decision = mismatch_decision + 1;
          if (m_axis_decision_tuser[0]
              !== golden_frame[monitor_output_count][0])
            mismatch_metadata = mismatch_metadata + 1;
          if (m_axis_decision_tlast
              !== golden_frame[monitor_output_count][1])
            mismatch_metadata = mismatch_metadata + 1;
        end
        if (m_axis_decision_tuser[0])
          output_frame_start_count = output_frame_start_count + 1;
        if (m_axis_decision_tlast)
          output_tlast_count = output_tlast_count + 1;

        if (phase == PHASE_PERF) begin
          integer latency;
          latency = cycle_count
                    - perf_vector_start_cycle[monitor_output_count];
          if (monitor_output_count == 0)
            first_feature_to_decision_first = latency;
          else begin
            if (latency < first_feature_to_decision_min)
              first_feature_to_decision_min = latency;
            if (latency > first_feature_to_decision_max)
              first_feature_to_decision_max = latency;
          end
        end
        monitor_output_count = monitor_output_count + 1;
      end
    end
  end

  task automatic check_common_positive(input string tag);
    begin
      if (status_feature_accepted_count != FEATURES) failures = failures + 1;
      if (status_vector_accepted_count != STEPS) failures = failures + 1;
      if (status_core_launch_count != STEPS) failures = failures + 1;
      if (status_recurrent_commit_count != STEPS) failures = failures + 1;
      if (status_decision_produced_count != STEPS) failures = failures + 1;
      if (status_decision_accepted_count != STEPS) failures = failures + 1;
      if (status_frame_reset_count != 3) failures = failures + 1;
      if (status_drop_count != 0) failures = failures + 1;
      if (status_protocol_error || status_fifo_overflow
          || status_vector_error) failures = failures + 1;
      if (monitor_feature_count != FEATURES) failures = failures + 1;
      if (monitor_vector_count != STEPS) failures = failures + 1;
      if (monitor_launch_count != STEPS) failures = failures + 1;
      if (monitor_rec_count != STEPS) failures = failures + 1;
      if (monitor_logit_count != STEPS) failures = failures + 1;
      if (monitor_production_count != STEPS) failures = failures + 1;
      if (monitor_output_count != STEPS) failures = failures + 1;
      if (input_tlast_count != STEPS) failures = failures + 1;
      if (input_frame_start_count != 3) failures = failures + 1;
      if (input_frame_end_count != 3) failures = failures + 1;
      if (output_frame_start_count != 3) failures = failures + 1;
      if (output_tlast_count != 3) failures = failures + 1;
      if ((mismatch_decision != 0) || (mismatch_metadata != 0))
        failures = failures + 1;
      $display("NNIP_%s_COUNTS features=%0d vectors=%0d launches=%0d recurrent=%0d logits=%0d produced=%0d accepted=%0d input_tlast=%0d input_fs=%0d input_fe=%0d output_fs=%0d output_tlast=%0d decision_mismatch=%0d metadata_mismatch=%0d",
        tag, monitor_feature_count, monitor_vector_count,
        monitor_launch_count, monitor_rec_count, monitor_logit_count,
        monitor_production_count, monitor_output_count,
        input_tlast_count, input_frame_start_count, input_frame_end_count,
        output_frame_start_count, output_tlast_count,
        mismatch_decision, mismatch_metadata);
    end
  endtask

  initial begin
    $readmemh("feature_input_s12.mem", golden_feature);
    $readmemh("merged_preactivation_s16.mem", golden_pre);
    $readmemh("hidden_state_s12.mem", golden_hidden);
    $readmemh("cell_state_s16.mem", golden_cell);
    $readmemh("argmax_decision_u2.mem", golden_decision);
    $readmemh("frame_control_u2.mem", golden_frame);

    phase = PHASE_IDLE;
    monitor_enable = 0;
    failures = 0;
    s_axis_feature_tvalid = 1'b0;
    s_axis_feature_tdata = 16'd0;
    s_axis_feature_tlast = 1'b0;
    s_axis_feature_tuser = 2'd0;
    m_axis_decision_tready = 1'b0;

    // Phase 1: continuous source and sink.  This is the external service-II
    // qualification, independent of the earlier core-only result.
    phase = PHASE_PERF;
    reset_dut();
    drive_all_features(0, 0);
    wait (status_decision_accepted_count == STEPS);
    repeat (4) @(posedge aclk);
    monitor_enable = 0;
    check_common_positive("PERF");
    if (production_ii_max > 104) failures = failures + 1;
    if (launch_ii_max > 104) failures = failures + 1;
    if (vector_start_ii_max > 104) failures = failures + 1;
    if (vector_complete_ii_max > 104) failures = failures + 1;
    if (accept_ii_max > 104) failures = failures + 1;
    $display("NNIP_PERF_II vector_start_min=%0d vector_start_max=%0d vector_complete_min=%0d vector_complete_max=%0d launch_min=%0d launch_max=%0d recurrent_min=%0d recurrent_max=%0d logit_min=%0d logit_max=%0d production_min=%0d production_max=%0d acceptance_min=%0d acceptance_max=%0d",
      vector_start_ii_min, vector_start_ii_max,
      vector_complete_ii_min, vector_complete_ii_max,
      launch_ii_min, launch_ii_max, rec_ii_min, rec_ii_max,
      logit_ii_min, logit_ii_max, production_ii_min,
      production_ii_max, accept_ii_min, accept_ii_max);
    $display("NNIP_PERF_LATENCY first_feature_cycle=%0d first_launch_cycle=%0d first_recurrent_cycle=%0d first_logit_cycle=%0d first_production_cycle=%0d first_accept_cycle=%0d feature_to_launch=%0d feature_to_recurrent=%0d feature_to_logit=%0d feature_to_production=%0d feature_to_acceptance=%0d steady_feature_to_acceptance_min=%0d steady_feature_to_acceptance_max=%0d",
      first_vector_start_cycle, first_launch_cycle, first_rec_cycle,
      first_logit_cycle, first_production_cycle, first_accept_cycle,
      first_launch_cycle-first_vector_start_cycle,
      first_rec_cycle-first_vector_start_cycle,
      first_logit_cycle-first_vector_start_cycle,
      first_production_cycle-first_vector_start_cycle,
      first_feature_to_decision_first,
      first_feature_to_decision_min, first_feature_to_decision_max);

    // Phase 2: complete replay with deterministic random gaps/backpressure.
    phase = PHASE_RANDOM;
    reset_dut();
    drive_all_features(1, 0);
    wait (status_decision_accepted_count == STEPS);
    repeat (4) @(posedge aclk);
    monitor_enable = 0;
    check_common_positive("RANDOM");
    if (!directed_midvector_gap || !directed_before_47_gap
        || (directed_frame_start_gap != 2)
        || (directed_frame_end_gap != 3)) failures = failures + 1;
    if (!first_output_stall_observed || !final_output_stall_observed
        || !long_output_stall_done || (short_output_bursts == 0))
      failures = failures + 1;
    if ((input_backpressure_cycles == 0)
        || (output_backpressure_cycles == 0)
        || (status_max_outstanding != 3'd4)) failures = failures + 1;
    $display("NNIP_RANDOM_STALL input_gap_cycles=%0d input_backpressure_cycles=%0d output_backpressure_cycles=%0d short_output_bursts=%0d first_stall=%0d long_stall=%0d final_stall=%0d max_outstanding=%0d directed_mid=%0d directed_before47=%0d directed_fs=%0d directed_fe=%0d",
      random_input_gap_cycles, input_backpressure_cycles,
      output_backpressure_cycles, short_output_bursts,
      first_stall_count, long_stall_count, final_stall_count,
      status_max_outstanding, directed_midvector_gap,
      directed_before_47_gap, directed_frame_start_gap,
      directed_frame_end_gap);

    // Phase 3: suppress exactly the step-510 FRAME_START.  The deliberate
    // missing marker is expected to set protocol_error; only the qualified
    // state-sensitive mismatch signature determines this negative pass.
    phase = PHASE_NEGATIVE;
    reset_dut();
    drive_all_features(0, 1);
    wait (status_decision_accepted_count == STEPS);
    repeat (4) @(posedge aclk);
    monitor_enable = 0;
    $display("NNIP_NEGATIVE_SIGNATURE pre=%0d hidden=%0d cell=%0d decision=%0d protocol_error=%0d",
      negative_pre_mismatch, negative_hidden_mismatch,
      negative_cell_mismatch, negative_decision_mismatch,
      status_protocol_error);
    if ((negative_pre_mismatch != 27525)
        || (negative_hidden_mismatch != 7387)
        || (negative_cell_mismatch != 8145)
        || (negative_decision_mismatch != 11)
        || !status_protocol_error) failures = failures + 1;
    if ((status_feature_accepted_count != FEATURES)
        || (status_vector_accepted_count != STEPS)
        || (status_decision_accepted_count != STEPS))
      failures = failures + 1;

    if ((model_abi_id == 32'hA2C1_2001) && (failures == 0))
      $display("NNIP_AXI_RESULT: PASS");
    else
      $display("NNIP_AXI_RESULT: FAIL failures=%0d abi=%08x",
               failures, model_abi_id);
    $finish;
  end

  initial begin
    #200000000;
    $display("NNIP_AXI_RESULT: FAIL timeout");
    $finish;
  end
endmodule
