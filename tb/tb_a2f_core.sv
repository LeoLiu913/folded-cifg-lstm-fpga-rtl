// Integrated folded_v7 replay: every frozen boundary plus the new exact s30
// Stage-L logit register over 1530 recurrent steps, ordered output, measured
// launch/logit/decision intervals, and missing-FRAME_START negative pass.
module tb_a2f_core;
  import a2_fixed_math_pkg::*;
  localparam string GOLDEN_DIR =
    "./artifacts/a2_rtl_contract_model_image/golden";
  localparam integer STEPS=1530;

  logic [11:0] gf[0:73439]; logic [25:0] gW[0:91799];
  logic [24:0] gR[0:91799]; logic [15:0] gP[0:91799];
  logic [11:0] gi[0:30599],gg[0:30599],go[0:30599],gfg[0:30599];
  logic [18:0] gforgetterm[0:30599];
  logic [13:0] ginputterm[0:30599];
  logic [15:0] gc[0:30599]; logic [11:0] gh[0:30599];
  logic [11:0] gtanhc[0:30599];
  logic [15:0] gln[0:30599]; logic [29:0] glg[0:6119];
  logic [1:0] gdec[0:1529],gframe[0:1529];

  logic clk=0,rst_n=0,in_valid,in_ready,frame_start,rec_v,out_valid;
  logic [1:0] decision; logic [31:0] cnt_in,cnt_dec,cnt_downstream_stall;
  logic signed [11:0] x[0:47];
  a2f_core dut(.clk(clk),.rst_n(rst_n),.in_valid(in_valid),.in_ready(in_ready),
    .frame_start(frame_start),.x(x),.rec_v(rec_v),.out_valid(out_valid),
    .decision(decision),.cnt_in(cnt_in),.cnt_dec(cnt_dec),
    .cnt_downstream_stall(cnt_downstream_stall));
  always #5 clk=~clk;

  longint mW,mR,mP,mi,mg,mo,mf,mforgetterm,minputterm;
  longint mc,mcpipe,mtanhc,mh,mln,mlg,mlogitreg,mdec,mdecisionreg;
  integer reports,rec_count,decision_count,cycle_count,suppress_510;
  integer measure_enable;
  integer first_launch_cycle,first_rec_cycle,first_decision_cycle;
  integer previous_launch_cycle,previous_rec_cycle,previous_decision_cycle;
  integer launch_min,launch_max,rec_min,rec_max,decision_min,decision_max;
  integer ln_start_cycle,ln_min,ln_max,ln_jobs;
  integer launch_count_metric;
  integer mvm_done_count,last_mvm_done_cycle;
  integer mvm_latency_min,mvm_latency_max,tail_min,tail_max;
  integer input_backpressure_cycles;
  integer stage_issue_beats,stage_n_beats,stage_f_beats;
  integer term_boundary_beats,c_boundary_beats,tanh_rom_issue_beats;
  integer tc_boundary_beats,h_stage_beats;
  integer term_compare_count,c_pipe_compare_count;
  integer first_term_boundary_cycle,first_c_boundary_cycle;
  integer first_tanh_rom_issue_cycle;
  integer first_tc_capture_cycle,first_h_commit_cycle;
  integer frame_start_accepts,positive_frame_start_accepts;
  longint rec_interval_sum;
  integer logit_job_count,decision_stage_count;
  integer first_logit_cycle,previous_logit_cycle,logit_min,logit_max;
  integer first_decision_stage_cycle,previous_decision_stage_cycle;
  integer decision_stage_min,decision_stage_max;
  integer logit_stage_cycle,output_stage_min,output_stage_max;

  task automatic compare_value(input string name,input longint got,input longint expected,
      inout longint mismatch,input integer step,input integer index);
    if(got!==expected) begin
      mismatch=mismatch+1;
      if(reports<12)begin
        $display("MM %s step=%0d index=%0d got=%0d expected=%0d",name,step,index,got,expected);
        reports=reports+1;
      end
    end
  endtask

  always @(posedge clk) begin
    if(!rst_n) cycle_count<=0;
    else cycle_count<=cycle_count+1;
  end

  always @(posedge clk) if(rst_n && measure_enable && in_valid && in_ready) begin
    if(launch_count_metric==0) first_launch_cycle=cycle_count;
    else begin
      if(cycle_count-previous_launch_cycle<launch_min)
        launch_min=cycle_count-previous_launch_cycle;
      if(cycle_count-previous_launch_cycle>launch_max)
        launch_max=cycle_count-previous_launch_cycle;
    end
    previous_launch_cycle=cycle_count;
    launch_count_metric=launch_count_metric+1;
    if(frame_start) frame_start_accepts=frame_start_accepts+1;
  end

  always @(posedge clk) if(rst_n && measure_enable) begin
    if(in_valid && !in_ready)
      input_backpressure_cycles=input_backpressure_cycles+1;
    if(dut.u_rec.u_mvm.done) begin
      if(cycle_count-previous_launch_cycle<mvm_latency_min)
        mvm_latency_min=cycle_count-previous_launch_cycle;
      if(cycle_count-previous_launch_cycle>mvm_latency_max)
        mvm_latency_max=cycle_count-previous_launch_cycle;
      last_mvm_done_cycle=cycle_count;
      mvm_done_count=mvm_done_count+1;
    end
    if(dut.u_lnfc.normalize_issuing) stage_issue_beats=stage_issue_beats+1;
    if(dut.u_lnfc.n_stage_valid) stage_n_beats=stage_n_beats+1;
    if(dut.u_lnfc.g_stage_valid) stage_f_beats=stage_f_beats+1;
    if(dut.u_rec.valid_term) begin
      if(term_boundary_beats==0) first_term_boundary_cycle=cycle_count;
      term_boundary_beats=term_boundary_beats+1;
    end
    if(dut.u_rec.valid_c) begin
      if(c_boundary_beats==0) first_c_boundary_cycle=cycle_count;
      if(tanh_rom_issue_beats==0) first_tanh_rom_issue_cycle=cycle_count;
      c_boundary_beats=c_boundary_beats+1;
      tanh_rom_issue_beats=tanh_rom_issue_beats+1;
    end
    if(dut.u_rec.valid_cell) begin
      if(tc_boundary_beats==0) first_tc_capture_cycle=cycle_count;
      tc_boundary_beats=tc_boundary_beats+1;
    end
    if(dut.u_rec.valid_tanh) begin
      if(h_stage_beats==0) first_h_commit_cycle=cycle_count;
      h_stage_beats=h_stage_beats+1;
    end
  end

  // Directly verify both new registers at the exact valid_term boundary.
  // The expected memories are generated independently from frozen i/g/f,
  // prior-frame-aware c_prev, h0/c0, and the integer rshr contract.
  always @(posedge clk) if(rst_n && measure_enable && dut.u_rec.valid_term) begin
    compare_value("forget_term",longint'($signed(dut.u_rec.forget_term_reg)),
      sext(longint'(gforgetterm[term_compare_count]),19),mforgetterm,
      term_compare_count/20,term_compare_count%20);
    compare_value("input_term",longint'($signed(dut.u_rec.input_term_reg)),
      sext(longint'(ginputterm[term_compare_count]),14),minputterm,
      term_compare_count/20,term_compare_count%20);
    term_compare_count=term_compare_count+1;
  end

  // Check the new scalar Stage-C register directly, in issue order, against
  // the frozen architectural cell trajectory.  This is independent of the
  // later array comparison at recurrent commit.
  always @(posedge clk) if(rst_n && measure_enable && dut.u_rec.valid_c) begin
    compare_value("c_pipe",longint'($signed(dut.u_rec.c_pipe_reg)),
      sext(longint'(gc[c_pipe_compare_count]),16),mcpipe,
      c_pipe_compare_count/20,c_pipe_compare_count%20);
    c_pipe_compare_count=c_pipe_compare_count+1;
  end

  // Directly check the new Stage-L register, not only the later output port.
  always @(posedge clk) if(rst_n && measure_enable
                            && dut.u_lnfc.logit_reg_valid) begin
    for(int cls=0;cls<4;cls++)
      compare_value("logit_reg",longint'($signed(dut.u_lnfc.logit_reg[cls])),
        sext(longint'(glg[logit_job_count*4+cls]),30),mlogitreg,
        logit_job_count,cls);
    if(logit_job_count==0) first_logit_cycle=cycle_count;
    else begin
      if(cycle_count-previous_logit_cycle<logit_min)
        logit_min=cycle_count-previous_logit_cycle;
      if(cycle_count-previous_logit_cycle>logit_max)
        logit_max=cycle_count-previous_logit_cycle;
    end
    previous_logit_cycle=cycle_count;
    logit_stage_cycle=cycle_count;
    logit_job_count=logit_job_count+1;
  end

  // The Stage-A decision is checked before the later job_done/output pulse.
  always @(posedge clk) if(rst_n && measure_enable
                            && dut.u_lnfc.decision_reg_valid) begin
    compare_value("decision_reg",longint'(dut.u_lnfc.decision),
      longint'(gdec[decision_stage_count]),mdecisionreg,
      decision_stage_count,0);
    if(decision_stage_count==0) first_decision_stage_cycle=cycle_count;
    else begin
      if(cycle_count-previous_decision_stage_cycle<decision_stage_min)
        decision_stage_min=cycle_count-previous_decision_stage_cycle;
      if(cycle_count-previous_decision_stage_cycle>decision_stage_max)
        decision_stage_max=cycle_count-previous_decision_stage_cycle;
    end
    previous_decision_stage_cycle=cycle_count;
    decision_stage_count=decision_stage_count+1;
  end

  always @(posedge clk) if(rst_n && rec_v) begin
    for(int k=0;k<60;k++)begin
      compare_value("accW",longint'($signed(dut.u_rec.accW[k])),
        sext(longint'(gW[rec_count*60+k]),26),mW,rec_count,k);
      compare_value("accR",longint'($signed(dut.u_rec.accR[k])),
        sext(longint'(gR[rec_count*60+k]),25),mR,rec_count,k);
      compare_value("pre",longint'($signed(dut.u_rec.pre[k])),
        sext(longint'(gP[rec_count*60+k]),16),mP,rec_count,k);
    end
    for(int k=0;k<20;k++)begin
      compare_value("i",longint'($signed(dut.u_rec.i_out[k])),
        sext(longint'(gi[rec_count*20+k]),12),mi,rec_count,k);
      compare_value("g",longint'($signed(dut.u_rec.g_out[k])),
        sext(longint'(gg[rec_count*20+k]),12),mg,rec_count,k);
      compare_value("o",longint'($signed(dut.u_rec.o_out[k])),
        sext(longint'(go[rec_count*20+k]),12),mo,rec_count,k);
      compare_value("f",longint'(dut.u_rec.f_out[k]),
        longint'(gfg[rec_count*20+k]),mf,rec_count,k);
      compare_value("c",longint'($signed(dut.u_rec.c_out[k])),
        sext(longint'(gc[rec_count*20+k]),16),mc,rec_count,k);
      compare_value("tanh_c",longint'($signed(dut.u_rec.tanh_c_out[k])),
        sext(longint'(gtanhc[rec_count*20+k]),12),mtanhc,rec_count,k);
      compare_value("h",longint'($signed(dut.u_rec.h_out[k])),
        sext(longint'(gh[rec_count*20+k]),12),mh,rec_count,k);
    end
    if(measure_enable)begin
      if(cycle_count-last_mvm_done_cycle<tail_min)
        tail_min=cycle_count-last_mvm_done_cycle;
      if(cycle_count-last_mvm_done_cycle>tail_max)
        tail_max=cycle_count-last_mvm_done_cycle;
      if(rec_count==0) first_rec_cycle=cycle_count;
      else begin
        if(cycle_count-previous_rec_cycle<rec_min)rec_min=cycle_count-previous_rec_cycle;
        if(cycle_count-previous_rec_cycle>rec_max)rec_max=cycle_count-previous_rec_cycle;
        rec_interval_sum=rec_interval_sum+(cycle_count-previous_rec_cycle);
      end
      previous_rec_cycle=cycle_count;
    end
    rec_count=rec_count+1;
  end

  always @(posedge clk) if(rst_n) begin
    if(measure_enable && dut.lnfc_start) ln_start_cycle=cycle_count;
    if(out_valid)begin
      for(int k=0;k<20;k++)
        compare_value("ln",longint'($signed(dut.u_lnfc.ln_out[k])),
          sext(longint'(gln[decision_count*20+k]),16),mln,decision_count,k);
      for(int k=0;k<4;k++)
        compare_value("logit",longint'($signed(dut.u_lnfc.logits[k])),
          sext(longint'(glg[decision_count*4+k]),30),mlg,decision_count,k);
      compare_value("decision",longint'(decision),longint'(gdec[decision_count]),
                    mdec,decision_count,0);
      if(measure_enable)begin
        if(decision_count==0) first_decision_cycle=cycle_count;
        else begin
          if(cycle_count-previous_decision_cycle<decision_min)
            decision_min=cycle_count-previous_decision_cycle;
          if(cycle_count-previous_decision_cycle>decision_max)
            decision_max=cycle_count-previous_decision_cycle;
        end
        previous_decision_cycle=cycle_count;
        if(cycle_count-ln_start_cycle<ln_min)ln_min=cycle_count-ln_start_cycle;
        if(cycle_count-ln_start_cycle>ln_max)ln_max=cycle_count-ln_start_cycle;
        if(cycle_count-logit_stage_cycle<output_stage_min)
          output_stage_min=cycle_count-logit_stage_cycle;
        if(cycle_count-logit_stage_cycle>output_stage_max)
          output_stage_max=cycle_count-logit_stage_cycle;
        ln_jobs=ln_jobs+1;
      end
      decision_count=decision_count+1;
    end
  end

  integer fed;
  task automatic feed_all;
    begin
      fed=0; in_valid=0; frame_start=0;
      @(negedge clk);
      while(fed<STEPS)begin
        for(int d=0;d<48;d++)x[d]=$signed(gf[fed*48+d]);
        frame_start=(suppress_510 && fed==510)?1'b0:gframe[fed][0];
        in_valid=1;
        @(posedge clk);
        if(in_ready) fed=fed+1;
        @(negedge clk);
      end
      in_valid=0; frame_start=0;
    end
  endtask

  longint positive_total;
  integer positive_decisions,positive_stalls,positive_launch_max;
  initial begin
    $readmemh({GOLDEN_DIR,"/feature_input_s12.mem"},gf);
    $readmemh({GOLDEN_DIR,"/W_accumulation_s26.mem"},gW);
    $readmemh({GOLDEN_DIR,"/R_accumulation_s25.mem"},gR);
    $readmemh({GOLDEN_DIR,"/merged_preactivation_s16.mem"},gP);
    $readmemh({GOLDEN_DIR,"/i_s12.mem"},gi);$readmemh({GOLDEN_DIR,"/g_s12.mem"},gg);
    $readmemh({GOLDEN_DIR,"/o_s12.mem"},go);$readmemh({GOLDEN_DIR,"/f_u12.mem"},gfg);
    $readmemh("expected_forget_term_s19.mem",gforgetterm);
    $readmemh("expected_input_term_s14.mem",ginputterm);
    $readmemh({GOLDEN_DIR,"/cell_state_s16.mem"},gc);
    $readmemh("expected_tanh_c_s12.mem",gtanhc);
    $readmemh({GOLDEN_DIR,"/hidden_state_s12.mem"},gh);
    $readmemh({GOLDEN_DIR,"/layernorm_output_s16.mem"},gln);
    $readmemh({GOLDEN_DIR,"/FC_logits_s30.mem"},glg);
    $readmemh({GOLDEN_DIR,"/argmax_decision_u2.mem"},gdec);
    $readmemh({GOLDEN_DIR,"/frame_control_u2.mem"},gframe);

    in_valid=0;frame_start=0;suppress_510=0;measure_enable=1;reports=0;
    mW=0;mR=0;mP=0;mi=0;mg=0;mo=0;mf=0;
    mforgetterm=0;minputterm=0;mc=0;mcpipe=0;
    mtanhc=0;mh=0;mln=0;mlg=0;mlogitreg=0;mdec=0;mdecisionreg=0;
    rec_count=0;decision_count=0;cycle_count=0;
    launch_count_metric=0;
    mvm_done_count=0;last_mvm_done_cycle=0;input_backpressure_cycles=0;
    stage_issue_beats=0;stage_n_beats=0;stage_f_beats=0;
    term_boundary_beats=0;c_boundary_beats=0;tanh_rom_issue_beats=0;
    tc_boundary_beats=0;h_stage_beats=0;c_pipe_compare_count=0;
    term_compare_count=0;frame_start_accepts=0;
    first_term_boundary_cycle=0;first_c_boundary_cycle=0;
    first_tanh_rom_issue_cycle=0;
    first_tc_capture_cycle=0;first_h_commit_cycle=0;rec_interval_sum=0;
    mvm_latency_min=1000000;mvm_latency_max=0;tail_min=1000000;tail_max=0;
    launch_min=1000000;launch_max=0;rec_min=1000000;rec_max=0;
    decision_min=1000000;decision_max=0;ln_min=1000000;ln_max=0;ln_jobs=0;
    logit_job_count=0;decision_stage_count=0;
    first_logit_cycle=0;previous_logit_cycle=0;logit_min=1000000;logit_max=0;
    first_decision_stage_cycle=0;previous_decision_stage_cycle=0;
    decision_stage_min=1000000;decision_stage_max=0;
    logit_stage_cycle=0;output_stage_min=1000000;output_stage_max=0;
    for(int d=0;d<48;d++)x[d]='0;
    repeat(5)@(posedge clk);rst_n=1;@(posedge clk);
    feed_all(); wait(decision_count==STEPS); repeat(3)@(posedge clk);
    positive_total=mW+mR+mP+mi+mg+mo+mf+mforgetterm+minputterm
                   +mc+mcpipe+mtanhc+mh+mln+mlg+mlogitreg+mdec
                   +mdecisionreg;
    positive_decisions=decision_count;positive_stalls=cnt_downstream_stall;
    positive_launch_max=launch_max;
    positive_frame_start_accepts=frame_start_accepts;
    $display("A2F_V7_POSITIVE accW=%0d accR=%0d pre=%0d i=%0d g=%0d o=%0d f=%0d forget_term=%0d input_term=%0d c=%0d c_pipe=%0d tanh_c=%0d h=%0d ln=%0d logits=%0d logit_reg=%0d decision=%0d decision_reg=%0d",
      mW,mR,mP,mi,mg,mo,mf,mforgetterm,minputterm,
      mc,mcpipe,mtanhc,mh,mln,mlg,mlogitreg,mdec,mdecisionreg);
    $display("A2F_V7_BITTRUE comparisons=627300 mismatches=%0d",
      positive_total);
    $display("A2F_V7_COUNTS launches=%0d rec_commits=%0d logit_jobs=%0d decision_stage_jobs=%0d decisions=%0d cnt_in=%0d cnt_dec=%0d",
      fed,rec_count,logit_job_count,decision_stage_count,decision_count,
      cnt_in,cnt_dec);
    $display("A2F_V7_FRAME_START accepted=%0d expected_steps=0/510/1020",
      positive_frame_start_accepts);
    $display("A2F_V7_CYCLES launch_II_min=%0d launch_II_max=%0d rec_II_min=%0d rec_II_max=%0d logit_II_min=%0d logit_II_max=%0d decision_stage_II_min=%0d decision_stage_II_max=%0d decision_II_min=%0d decision_II_max=%0d",
      launch_min,launch_max,rec_min,rec_max,logit_min,logit_max,
      decision_stage_min,decision_stage_max,decision_min,decision_max);
    $display("A2F_V7_LATENCY first_launch=%0d first_rec_commit=%0d first_logit_reg=%0d first_decision_stage=%0d first_decision=%0d rec_latency=%0d logit_latency=%0d decision_stage_latency=%0d decision_latency=%0d",
      first_launch_cycle,first_rec_cycle,first_logit_cycle,
      first_decision_stage_cycle,first_decision_cycle,
      first_rec_cycle-first_launch_cycle,
      first_logit_cycle-first_launch_cycle,
      first_decision_stage_cycle-first_launch_cycle,
      first_decision_cycle-first_launch_cycle);
    $display("A2F_V7_LN_OCCUPANCY jobs=%0d min=%0d max=%0d output_stage_min=%0d output_stage_max=%0d downstream_stall_cycles=%0d",
      ln_jobs,ln_min,ln_max,output_stage_min,output_stage_max,
      cnt_downstream_stall);
    $display("A2F_V7_STAGES issue_beats=%0d n_boundary_beats=%0d f_commit_beats=%0d",
      stage_issue_beats,stage_n_beats,stage_f_beats);
    $display("A2F_V7_RECURRENT_PIPELINE term_boundary_beats=%0d c_boundary_beats=%0d tanh_rom_issue_beats=%0d tc_boundary_beats=%0d h_stage_beats=%0d term_compares=%0d c_pipe_compares=%0d recurrent_wait_bubble_cycles=%0d",
      term_boundary_beats,c_boundary_beats,tanh_rom_issue_beats,
      tc_boundary_beats,h_stage_beats,term_compare_count,c_pipe_compare_count,
      rec_interval_sum-longint'(rec_count-1)*longint'(rec_min));
    $display("A2F_V7_RECURRENT_STAGE_CYCLES first_term_boundary=%0d first_c_boundary=%0d first_tanh_rom_issue=%0d first_tc_capture=%0d first_h_commit=%0d offsets_from_launch=%0d/%0d/%0d/%0d/%0d",
      first_term_boundary_cycle,first_c_boundary_cycle,first_tanh_rom_issue_cycle,
      first_tc_capture_cycle,first_h_commit_cycle,
      first_term_boundary_cycle-first_launch_cycle,
      first_c_boundary_cycle-first_launch_cycle,
      first_tanh_rom_issue_cycle-first_launch_cycle,
      first_tc_capture_cycle-first_launch_cycle,
      first_h_commit_cycle-first_launch_cycle);
    $display("A2F_V7_RECURRENT_DETAIL mvm_done=%0d mvm_latency_min=%0d mvm_latency_max=%0d tail_min=%0d tail_max=%0d input_backpressure_cycles=%0d",
      mvm_done_count,mvm_latency_min,mvm_latency_max,tail_min,tail_max,
      input_backpressure_cycles);

    // Negative pass: suppress exactly FRAME_START at global step 510.
    rst_n=0;in_valid=0;suppress_510=1;measure_enable=0;reports=0;
    mW=0;mR=0;mP=0;mi=0;mg=0;mo=0;mf=0;
    mforgetterm=0;minputterm=0;mc=0;mcpipe=0;
    mtanhc=0;mh=0;mln=0;mlg=0;mlogitreg=0;mdec=0;mdecisionreg=0;
    rec_count=0;decision_count=0;
    repeat(5)@(posedge clk);rst_n=1;@(posedge clk);
    feed_all();wait(decision_count==STEPS);repeat(3)@(posedge clk);
    $display("A2F_V7_NEGATIVE pre=%0d hidden=%0d cell=%0d decision=%0d",
             mP,mh,mc,mdec);
    if(positive_total==0 && positive_decisions==STEPS && positive_launch_max<=104
       && stage_issue_beats==STEPS*20 && stage_n_beats==STEPS*20
       && stage_f_beats==STEPS*20
       && positive_frame_start_accepts==3
       && term_boundary_beats==STEPS*20
       && c_boundary_beats==STEPS*20 && tanh_rom_issue_beats==STEPS*20
       && tc_boundary_beats==STEPS*20 && h_stage_beats==STEPS*20
       && term_compare_count==STEPS*20
       && c_pipe_compare_count==STEPS*20
       && logit_job_count==STEPS && decision_stage_count==STEPS
       && mP==27525 && mh==7387 && mc==8145 && mdec==11)
      $display("A2F_V7_CORE_RESULT: PASS");
    else
      $display("A2F_V7_CORE_RESULT: FAIL positive=%0d decisions=%0d II=%0d frame_starts=%0d stages=%0d/%0d/%0d term_c_ta_tc_h=%0d/%0d/%0d/%0d/%0d term_compares=%0d c_pipe_compares=%0d logit_jobs=%0d decision_stage_jobs=%0d negative=%0d/%0d/%0d/%0d",
        positive_total,positive_decisions,positive_launch_max,
        positive_frame_start_accepts,
        stage_issue_beats,stage_n_beats,stage_f_beats,
        term_boundary_beats,c_boundary_beats,tanh_rom_issue_beats,
        tc_boundary_beats,h_stage_beats,term_compare_count,
        c_pipe_compare_count,logit_job_count,decision_stage_count,
        mP,mh,mc,mdec);
    $finish;
  end
  initial begin #200000000;$display("A2F_V7_CORE_RESULT: FAIL timeout");$finish;end
endmodule
