#!/usr/bin/env python3
"""Stage-5 ZedBoard replay:

    UNCORRECTED raw s12 IQ -> cfo_corrector_nco -> flush inserter -> Q16 SRRC
      -> phase-0 /4 -> Stage-3 AGC -> D48 -> s12/F8 -> frozen A2 -> decisions

CONTROLS (gpio_ctrl, four separate bits - four separate lifecycles):
    bit0  frame_arm          D48/NN frame origin + FIR/decimation-phase reset
    bit1  acq_arm            AGC running-power acquisition        (ADR-003 12)
    bit2  nco_replay_reset   NCO SYSTEM reset for frame-local replay (ADR-003 6)
    bit3  cfo_apply          issue the assembled 36-bit CFO command

bit2 is deliberately NOT merged with bit0.  ADR-003 section 6 states that neural
FRAME_START does not reset NCO phase or increment; sharing a wire would silently violate
an accepted decision.  The frame-local NCO reset used here is a REPLAY mechanism that
reproduces phase0 = 0 for each frozen per-frame artifact - it is not live behaviour.

CFO COMMAND (gpio_cfo_cmd + gpio_ctrl bit3) is a 36-bit signed increment delivered
ATOMICALLY: write the low 32 bits, write the high 4 bits, THEN pulse apply.  The register
layout is Stage-5 replay scaffolding and is NOT frozen as a platform ABI (ADR-003 8/19).

NO CFO ESTIMATOR is involved: the host supplies the source-defined accepted correction for
each frame, exactly as the frozen NCO qualification did.

The runner POLLS both DMA channels; the PL interrupt path is not exercised.
Elapsed time is printed for context and is explicitly NOT a throughput or E12 result.
"""
# NOTE: no `from __future__ import annotations` - Python 3.6.5 rejects it.

import argparse
import json
import os
import sys
import time

import numpy as np

VECTORS_PER_FRAME   = 510
FEATURES_PER_VECTOR = 48
S2MM_BYTES_PER_FRAME = VECTORS_PER_FRAME * 4

GPIO_CH1, GPIO_CH2 = 0x0000, 0x0008
GPIO_DATA, GPIO_TRI = 0x0000, 0x0004

CTRL_FRAME_ARM = 0x1
CTRL_ACQ_ARM   = 0x2
CTRL_NCO_RESET = 0x4
CTRL_CFO_APPLY = 0x8

COUNTERS = [
    ("gpio_samples", GPIO_CH1, "decim_source_samples"),
    ("gpio_samples", GPIO_CH2, "d48_samples_accepted"),
    ("gpio_vectors", GPIO_CH1, "d48_vectors_emitted"),
    ("gpio_vectors", GPIO_CH2, "d48_features_emitted"),
    ("gpio_frames",  GPIO_CH1, "d48_frames_completed"),
    ("gpio_frames",  GPIO_CH2, "d48_first_window_start"),
    ("gpio_quant",   GPIO_CH1, "quantizer_out_features"),
    ("gpio_quant",   GPIO_CH2, "quantizer_saturation_count"),
    ("gpio_sig",     GPIO_CH1, "feature_crc32_frame"),
    ("gpio_sig",     GPIO_CH2, "feature_crc32_running"),
    ("gpio_a2_feat", GPIO_CH1, "a2_feature_accepted_count"),
    ("gpio_a2_feat", GPIO_CH2, "a2_vector_accepted_count"),
    ("gpio_a2_dec",  GPIO_CH1, "a2_decision_produced_count"),
    ("gpio_a2_dec",  GPIO_CH2, "a2_decision_accepted_count"),
    ("gpio_a2_frame",GPIO_CH1, "a2_frame_reset_count"),
    ("gpio_a2_frame",GPIO_CH2, "a2_drop_count"),
    ("gpio_sink",    GPIO_CH1, "output_decision_count"),
    ("gpio_sink",    GPIO_CH2, "sink_in_decisions"),
    ("gpio_agc_a",   GPIO_CH1, "agc_in_samples"),
    ("gpio_agc_a",   GPIO_CH2, "agc_out_samples"),
    ("gpio_agc_b",   GPIO_CH1, "agc_acq_resets"),
    ("gpio_agc_b",   GPIO_CH2, "agc_state_updates"),
    ("gpio_agc_c",   GPIO_CH1, "agc_floor_clamps"),
    ("gpio_agc_c",   GPIO_CH2, "agc_out_saturations"),
    ("gpio_agc_d",   GPIO_CH1, "agc_p_min_q24"),
    ("gpio_agc_d",   GPIO_CH2, "agc_p_max_q24"),
    ("gpio_agc_e",   GPIO_CH1, "agc_u_min"),
    ("gpio_agc_e",   GPIO_CH2, "agc_u_max"),
    ("gpio_agc_f",   GPIO_CH1, "agc_crc32"),
    ("gpio_agc_f",   GPIO_CH2, "agc_crc32_words"),
    ("gpio_agc_g",   GPIO_CH1, "raw_replay_in_words"),
    ("gpio_agc_g",   GPIO_CH2, "raw_replay_max_abs_input"),
    ("gpio_s4_a",    GPIO_CH1, "raw_source_samples"),
    ("gpio_s4_a",    GPIO_CH2, "flush_samples"),
    ("gpio_s4_b",    GPIO_CH1, "decim_samples"),
    ("gpio_s4_b",    GPIO_CH2, "decim_anchors"),
    ("gpio_s4_c",    GPIO_CH1, "srrc_fir_outputs"),
    ("gpio_s4_c",    GPIO_CH2, "srrc_out_saturation"),
    ("gpio_s4_d",    GPIO_CH1, "srrc_acc_overflow"),
    ("gpio_s4_d",    GPIO_CH2, "srrc_adapter_overflow"),
    ("gpio_s4_e",    GPIO_CH1, "srrc_crc32"),
    ("gpio_s4_e",    GPIO_CH2, "srrc_crc32_words"),
    ("gpio_s4_f",    GPIO_CH1, "srrc_adapter_out_samples"),
    ("gpio_s4_f",    GPIO_CH2, "srrc_adapter_max_abs_word"),
    ("gpio_s5_a",    GPIO_CH1, "nco_crc32"),
    ("gpio_s5_a",    GPIO_CH2, "nco_crc32_words"),
    ("gpio_s5_b",    GPIO_CH1, "nco_outputs"),
    ("gpio_s5_b",    GPIO_CH2, "srrc_total_inputs"),
    ("gpio_s5_c",    GPIO_CH1, "cfo_commands_accepted"),
    ("gpio_s5_c",    GPIO_CH2, "nco_max_abs_out"),
    ("gpio_s5_d",    GPIO_CH1, "cfo_active_increment_lo"),
    ("gpio_s5_d",    GPIO_CH2, "cfo_active_increment_hi"),
    ("gpio_s5_e",    GPIO_CH1, "cfo_issued_increment_lo"),
    ("gpio_s5_e",    GPIO_CH2, "cfo_issued_increment_hi"),
    ("gpio_s5_f",    GPIO_CH1, "flush_bursts"),
    ("gpio_s5_f",    GPIO_CH2, "frames_armed"),
    ("gpio_flags",   GPIO_CH1, "flags_raw"),
    ("gpio_flags",   GPIO_CH2, "model_abi_id"),
]

FLAG_BITS = ["a2_protocol_error", "a2_fifo_overflow", "a2_vector_error",
             "d48_window_overrun", "d48_sample_index_error",
             "raw_s12_range_error", "sink_index_error",
             "agc_energy_overflow", "agc_spacing_error", "agc_rsqrt_range_error",
             "agc_shift_error", "agc_saturation_sticky", "agc_align_error",
             "srrc_engine_overrun", "srrc_out_overflow", "decim_phase_error",
             "flush_range_error", "flush_overlap_error", "cfo_command_range_error"]
MAX_OUT_SHIFT = 19          # flag_concat In19 carries a2_max_outstanding (3 bits)


def alloc(n_bytes, dtype=np.uint32):
    """Physically contiguous buffer; new PYNQ `allocate`, else legacy `Xlnk`."""
    n = n_bytes // np.dtype(dtype).itemsize
    try:
        from pynq import allocate
        return allocate(shape=(n,), dtype=dtype)
    except Exception:
        from pynq import Xlnk
        return Xlnk().cma_array(shape=(n,), dtype=dtype)


def find_ip(overlay, suffix):
    for key in overlay.ip_dict:
        if key == suffix or key.endswith("/" + suffix):
            return overlay.ip_dict[key]
    raise KeyError("IP %r not found; have: %s" % (suffix, sorted(overlay.ip_dict)))


def clear_empty_dma_interrupt_metadata(overlay, name="axi_dma_nn"):
    """Qualified Stage-1..4 old-PYNQ workaround, reused unchanged.

    The generated HWH gives the DMA interrupt entries an EMPTY controller name.  Old PYNQ
    tries to build an Interrupt('') while materialising the DMA driver and raises
    KeyError: ''.  Stage 5 polls, so the Python-side metadata can be dropped.  Guarded: on
    a PYNQ where the entries are well formed this is a no-op.  It removes IRQ metadata
    only - the PL interrupt path is untouched and remains untested.
    """
    removed = []
    for key, ent in overlay.ip_dict.items():
        if not (key == name or key.endswith("/" + name)):
            continue
        for field in ("interrupts", "gpio"):
            d = ent.get(field)
            if not isinstance(d, dict):
                continue
            for sub in list(d):
                try:
                    ctrl = d[sub].get("controller", None)
                except Exception:
                    ctrl = None
                if ctrl == "" or ctrl is None:
                    d.pop(sub, None)
                    removed.append("%s.%s.%s" % (key, field, sub))
    if removed:
        print("compat: dropped empty-controller DMA IRQ metadata: %s" % ", ".join(removed))
    return removed


def read_counters(overlay, cache):
    from pynq import MMIO
    out = {}
    for inst, off, name in COUNTERS:
        if inst not in cache:
            cache[inst] = MMIO(find_ip(overlay, inst)["phys_addr"], 0x100)
        out[name] = int(cache[inst].read(off)) & 0xFFFFFFFF
    raw = out.pop("flags_raw")
    for i, b in enumerate(FLAG_BITS):
        out[b] = int((raw >> i) & 1)
    out["a2_max_outstanding"] = int((raw >> MAX_OUT_SHIFT) & 0x7)
    return out


def _ctrl(overlay, cache):
    from pynq import MMIO
    if "gpio_ctrl" not in cache:
        cache["gpio_ctrl"] = MMIO(find_ip(overlay, "gpio_ctrl")["phys_addr"], 0x100)
        cache["gpio_ctrl"].write(GPIO_TRI, 0x0)      # all outputs
    return cache["gpio_ctrl"]


def pulse_ctrl(overlay, cache, bits):
    """Pulse gpio_ctrl output bits; every control is edge-detected in RTL."""
    c = _ctrl(overlay, cache)
    c.write(GPIO_DATA, bits)
    c.write(GPIO_DATA, 0x0)


def hold_ctrl(overlay, cache, bits, seconds=0.001):
    """Hold a LEVEL control (the NCO replay reset needs a held, not pulsed, reset)."""
    c = _ctrl(overlay, cache)
    c.write(GPIO_DATA, bits)
    time.sleep(seconds)
    c.write(GPIO_DATA, 0x0)
    time.sleep(seconds)


def issue_cfo_command(overlay, cache, increment):
    """Deliver a signed 36-bit increment ATOMICALLY: shadow both halves, THEN apply.

    A 36-bit value cannot cross a 32-bit register boundary in one write.  Pulsing apply
    only after both halves are stable makes a torn splice of the old and new increments
    unrepresentable - such a splice would be a plausible-looking frequency that matches
    neither command and that no counter would flag.
    """
    from pynq import MMIO
    if "gpio_cfo_cmd" not in cache:
        cache["gpio_cfo_cmd"] = MMIO(find_ip(overlay, "gpio_cfo_cmd")["phys_addr"], 0x100)
        cache["gpio_cfo_cmd"].write(GPIO_TRI, 0x0)
        cache["gpio_cfo_cmd"].write(GPIO_TRI + 0x8, 0x0)
    g = cache["gpio_cfo_cmd"]
    code = int(increment) & ((1 << 36) - 1)
    g.write(GPIO_CH1, code & 0xFFFFFFFF)             # shadow low 32
    g.write(GPIO_CH2, (code >> 32) & 0xF)            # shadow high 4
    pulse_ctrl(overlay, cache, CTRL_CFO_APPLY)       # atomic issue on the rising edge


def sign36(lo, hi):
    v = ((int(hi) & 0xF) << 32) | (int(lo) & 0xFFFFFFFF)
    return v - (1 << 36) if v >= (1 << 35) else v


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--frames", type=int, default=1, choices=[1, 2, 3])
    ap.add_argument("--overlay", default=None)
    ap.add_argument("--vectors", default=None)
    ap.add_argument("--out", default=None)
    args = ap.parse_args()

    here = os.path.dirname(os.path.abspath(__file__))
    vdir = args.vectors or os.path.join(os.path.dirname(here),
                                        "artifacts/stage5_cfo_replay")
    ovl  = args.overlay or os.path.join(vdir, "overlay/stage5_replay.bit")
    outp = args.out or os.path.join(vdir, "BOARD_RESULT.json")

    meta = json.load(open(os.path.join(vdir, "STAGE5_DATASET.json")))
    qframes = meta["qualification_frames"][:args.frames]
    fr = meta["frames"]
    nsrc   = [fr[f]["raw_source_samples"] for f in qframes]
    nflush = [fr[f]["flush_samples"] for f in qframes]
    ndec   = [fr[f]["decimated_outputs"] for f in qframes]
    incs   = [int(fr[f]["increment_code"]) for f in qframes]
    exp_nco  = [int(fr[f]["nco_output_crc32"], 16) for f in qframes]
    exp_srrc = [int(fr[f]["decimated_crc32"], 16) for f in qframes]
    exp_agc  = [int(fr[f]["agc_output_crc32"], 16) for f in qframes]
    exp_f8   = [int(fr[f]["feature_crc32"], 16) for f in qframes]

    iq = np.fromfile(str(os.path.join(vdir, "raw_uncorrected_3frame.bin")), dtype="<i4")
    gold = np.fromfile(str(os.path.join(vdir, "expected_decisions_3frame.bin")), dtype="<u4")
    nd = args.frames * VECTORS_PER_FRAME
    nfeat = nd * FEATURES_PER_VECTOR
    gold = gold[:nd]

    from pynq import Overlay
    print("loading overlay %s" % ovl)
    overlay = Overlay(str(ovl))
    clear_empty_dma_interrupt_metadata(overlay)
    dma = overlay.axi_dma_nn
    cache = {}

    rx = [alloc(S2MM_BYTES_PER_FRAME) for _ in range(args.frames)]
    for b in rx:
        b[:] = 0xDEADBEEF
    got, per_frame = [], []
    t0 = time.time()
    base = 0
    for k in range(args.frames):
        # ONE transfer per frame: real source samples only.  The 256-sample SRRC flush is
        # generated in the PL AFTER the NCO so it never advances the phase accumulator.
        src = alloc(nsrc[k] * 4, dtype=np.int32)
        src[:] = iq[base:base + nsrc[k]]
        base += nsrc[k]
        try:
            src.flush(); rx[k].flush()
        except Exception:
            pass
        dma.recvchannel.transfer(rx[k])
        # 1. frame-local NCO system reset  -> phase 0, increment 0 (replay only)
        hold_ctrl(overlay, cache, CTRL_NCO_RESET)
        # 2. the accepted CFO command, issued BEFORE the first sample so sample 0 uses
        #    phase 0 and the increment is active from the first advance
        issue_cfo_command(overlay, cache, incs[k])
        # 3. FIR/decimation-phase reset, AGC acquisition and the NN frame origin
        pulse_ctrl(overlay, cache, CTRL_FRAME_ARM | CTRL_ACQ_ARM)
        time.sleep(0.001)          # let the 512-cycle SRRC delay-line clear complete
        dma.sendchannel.transfer(src)
        dma.sendchannel.wait()
        dma.recvchannel.wait()
        try:
            rx[k].invalidate()
        except Exception:
            pass
        got.append(np.array(rx[k]))
        # read every signature HERE, after this frame's DMA has drained, so each frame's
        # NCO, SRRC, AGC and F8 CRCs are observed DIRECTLY rather than inferred
        c = read_counters(overlay, cache)
        per_frame.append({"frame": qframes[k],
                          "increment_code": incs[k],
                          "active_increment_readback":
                              sign36(c["cfo_active_increment_lo"],
                                     c["cfo_active_increment_hi"]),
                          "nco_crc32": c["nco_crc32"],
                          "nco_crc32_words": c["nco_crc32_words"],
                          "srrc_crc32": c["srrc_crc32"],
                          "srrc_crc32_words": c["srrc_crc32_words"],
                          "agc_crc32": c["agc_crc32"],
                          "feature_crc32_frame": c["feature_crc32_frame"],
                          "raw_source_samples": c["raw_source_samples"],
                          "nco_outputs": c["nco_outputs"],
                          "flush_samples": c["flush_samples"],
                          "srrc_fir_outputs": c["srrc_fir_outputs"],
                          "expected_nco_crc32": exp_nco[k],
                          "expected_srrc_crc32": exp_srrc[k],
                          "expected_agc_crc32": exp_agc[k],
                          "expected_feature_crc32": exp_f8[k]})
    elapsed = time.time() - t0

    words = np.concatenate(got)
    cls = (words & 0x3).astype(np.uint32)
    idx = (words >> 16) & 0xFFFF
    fsb = (words >> 8) & 1
    feb = (words >> 9) & 1
    ctr = read_counters(overlay, cache)

    exp_idx = np.tile(np.arange(VECTORS_PER_FRAME, dtype=np.uint32), args.frames)
    mism = np.flatnonzero(cls != gold)

    tot_src   = sum(nsrc[:args.frames])
    tot_flush = sum(nflush[:args.frames])
    tot_dec   = sum(ndec[:args.frames])
    checks = {
        "decisions_returned":          (int(words.size), nd),
        "raw_replay_in_words":         (ctr["raw_replay_in_words"], tot_src),
        "raw_source_samples":          (ctr["raw_source_samples"], tot_src),
        "raw_s12_range_error":         (ctr["raw_s12_range_error"], 0),
        "frames_armed":                (ctr["frames_armed"], args.frames),
        "cfo_commands_accepted":       (ctr["cfo_commands_accepted"], args.frames),
        "cfo_command_range_error":     (ctr["cfo_command_range_error"], 0),
        "cfo_active_increment":        (sign36(ctr["cfo_active_increment_lo"],
                                               ctr["cfo_active_increment_hi"]),
                                        incs[args.frames - 1]),
        "nco_outputs":                 (ctr["nco_outputs"], tot_src),
        "nco_crc32_words":             (ctr["nco_crc32_words"],
                                        2 * nsrc[args.frames - 1]),
        "flush_samples":               (ctr["flush_samples"], tot_flush),
        "flush_bursts":                (ctr["flush_bursts"], args.frames),
        "flush_range_error":           (ctr["flush_range_error"], 0),
        "flush_overlap_error":         (ctr["flush_overlap_error"], 0),
        "srrc_total_inputs":           (ctr["srrc_total_inputs"], tot_src + tot_flush),
        "decim_samples":               (ctr["decim_samples"], tot_src + tot_flush),
        "decim_anchors":               (ctr["decim_anchors"], tot_dec),
        "decim_phase_error":           (ctr["decim_phase_error"], 0),
        "srrc_acc_overflow":           (ctr["srrc_acc_overflow"], 0),
        "srrc_out_saturation":         (ctr["srrc_out_saturation"], 0),
        "srrc_engine_overrun":         (ctr["srrc_engine_overrun"], 0),
        "srrc_out_overflow":           (ctr["srrc_out_overflow"], 0),
        "srrc_adapter_out_samples":    (ctr["srrc_adapter_out_samples"], tot_dec),
        "srrc_adapter_overflow":       (ctr["srrc_adapter_overflow"], 0),
        "agc_in_samples":              (ctr["agc_in_samples"], tot_dec),
        "agc_out_samples":             (ctr["agc_out_samples"], tot_dec),
        "agc_state_updates":           (ctr["agc_state_updates"], tot_dec),
        "agc_acq_resets":              (ctr["agc_acq_resets"], args.frames),
        "agc_floor_clamps":            (ctr["agc_floor_clamps"], 0),
        "agc_out_saturations":         (ctr["agc_out_saturations"], 0),
        "d48_samples_accepted":        (ctr["d48_samples_accepted"], tot_dec),
        "d48_vectors_emitted":         (ctr["d48_vectors_emitted"], nd),
        "d48_features_emitted":        (ctr["d48_features_emitted"], nfeat),
        "d48_frames_completed":        (ctr["d48_frames_completed"], args.frames),
        "d48_first_window_start":      (ctr["d48_first_window_start"], 324),
        "quantizer_out_features":      (ctr["quantizer_out_features"], nfeat),
        "quantizer_saturation_count":  (ctr["quantizer_saturation_count"], 0),
        "a2_feature_accepted_count":   (ctr["a2_feature_accepted_count"], nfeat),
        "a2_vector_accepted_count":    (ctr["a2_vector_accepted_count"], nd),
        "a2_decision_produced_count":  (ctr["a2_decision_produced_count"], nd),
        "a2_decision_accepted_count":  (ctr["a2_decision_accepted_count"], nd),
        "a2_frame_reset_count":        (ctr["a2_frame_reset_count"], args.frames),
        "a2_drop_count":               (ctr["a2_drop_count"], 0),
        "output_decision_count":       (ctr["output_decision_count"], nd),
        "model_abi_id":                (ctr["model_abi_id"], 0xA2C12001),
        "self_index_ordered":          (int(np.array_equal(idx, exp_idx)), 1),
        "frame_start_bits":            (int(fsb.sum()), args.frames),
        "frame_end_bits":              (int(feb.sum()), args.frames),
        "decision_mismatches":         (int(mism.size), 0),
    }
    for k in range(args.frames):
        checks["nco_crc32_%s" % qframes[k]] = (per_frame[k]["nco_crc32"], exp_nco[k])
        checks["srrc_crc32_%s" % qframes[k]] = (per_frame[k]["srrc_crc32"], exp_srrc[k])
        checks["agc_crc32_%s" % qframes[k]] = (per_frame[k]["agc_crc32"], exp_agc[k])
        checks["feature_crc32_%s" % qframes[k]] = (per_frame[k]["feature_crc32_frame"],
                                                   exp_f8[k])
        checks["cfo_increment_%s" % qframes[k]] = (
            per_frame[k]["active_increment_readback"], incs[k])
    for b in FLAG_BITS:
        checks[b] = (ctr[b], 0)

    ok = all(a == e for a, e in checks.values())

    print("\n=== Stage-5 board replay: %d frame(s) %s ===" % (args.frames, qframes))
    for k, (a, e) in sorted(checks.items()):
        if "crc32" in k or k == "model_abi_id":
            print("  %-32s 0x%08X  expected 0x%08X  %s"
                  % (k, a, e, "OK" if a == e else "**FAIL**"))
        else:
            print("  %-32s %12s  expected %-12s %s"
                  % (k, a, e, "OK" if a == e else "**FAIL**"))
    print("  %-32s %12.4f s" % ("elapsed (NOT a throughput result)", elapsed))
    print("  %-32s %12d" % ("a2_max_outstanding", ctr["a2_max_outstanding"]))
    print("  %-32s %12d  (s14 limit 8191; rotation bound 2048*sqrt2 = 2897)"
          % ("NCO max |out|", ctr["nco_max_abs_out"]))
    print("  %-32s [%d, %d]  (P ~ value * 2^-24)"
          % ("agc P range q24", ctr["agc_p_min_q24"], ctr["agc_p_max_q24"]))
    print("  %-32s [%d, %d]  (u ~ value * 2^-31)"
          % ("agc u range", ctr["agc_u_min"], ctr["agc_u_max"]))
    print("  %-32s %12d  (s12 limit 2047)"
          % ("raw replay max |code|", ctr["raw_replay_max_abs_input"]))
    print("  %-32s %12d  (limit 2147483647)"
          % ("AGC adapter max |word|", ctr["srrc_adapter_max_abs_word"]))

    if mism.size:
        print("\nfirst 20 decision mismatches:")
        for i in mism[:20]:
            print("  frame %d vector %3d expected %d actual %d"
                  % (i // VECTORS_PER_FRAME, i % VECTORS_PER_FRAME, gold[i], cls[i]))

    print("\nSTAGE5_BOARD_RESULT: %s %d/%d mismatches"
          % ("PASS" if ok else "FAIL", mism.size, nd))

    res = {"frames": args.frames, "qualification_frames": qframes,
           "raw_source_samples": nsrc[:args.frames],
           "flush_samples": nflush[:args.frames],
           "increment_codes": incs[:args.frames],
           "decimated_outputs": ndec[:args.frames], "vectors": nd, "features": nfeat,
           "elapsed_s": elapsed,
           "elapsed_note": "wall clock around the DMA calls; NOT a sustained-throughput/E12 result",
           "pass": bool(ok),
           "checks": dict((k, {"actual": a, "expected": e}) for k, (a, e) in checks.items()),
           "counters": ctr, "per_frame": per_frame,
           "expected_nco_crc32": ["0x%08X" % c for c in exp_nco],
           "expected_srrc_crc32": ["0x%08X" % c for c in exp_srrc],
           "expected_agc_crc32": ["0x%08X" % c for c in exp_agc],
           "expected_feature_crc32": ["0x%08X" % c for c in exp_f8],
           "branch": ("Stage-5 s12-FIRST ordering golden; NOT the Stage-4 Q16 golden, "
                      "which rotated in float BEFORE quantizing"),
           "mismatch_indices": mism[:1000].tolist()}
    open(str(outp), "w").write(json.dumps(res, indent=2) + "\n")
    print("wrote %s" % outp)
    np.array(cls, dtype="<u4").tofile(
        str(os.path.join(os.path.dirname(str(outp)), "board_decisions_%df.bin" % args.frames)))
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
