#!/usr/bin/env python3
"""ZedBoard Stage-6 A2 replay runner - RUN ON THE BOARD (PYNQ, root).

Generalisation of the qualified `run_stage1_feature_replay_board_tested.py` to an
arbitrary frame count, streamed in bounded chunks so a whole Es/N0 point fits in the
ZedBoard's contiguous-memory budget.  The DATAPATH, the overlay, the A2 IP, the adapters
and the counter map are the Stage-1 ones, unmodified:

  PS DDR -> AXI DMA MM2S -> stage1_feature_replay_adapter -> NN_DEMODULATOR
         -> stage1_decision_adapter -> AXIS FIFO -> AXI DMA S2MM -> PS DDR

FRAME CONTRACT PRESERVED: one frame is exactly 510 vectors; the adapter asserts
FRAME_START on feature 0 of vector 0 and FRAME_END on the last vector, and A2 resets only
its recurrent h/c state there.  Chunking happens ONLY on frame boundaries, so no frame is
ever split and no vector-level reset is introduced.

  sudo python3 run_stage6_a2_21point_board_replay.py --features F.bin --expected D.bin \
       --out R.json --decisions-out B.bin [--frames-per-chunk 24]
"""
import argparse, json, sys, time
from pathlib import Path

import numpy as np

FEATURES_PER_VECTOR = 48
VECTORS_PER_FRAME   = 510
WORDS_PER_FRAME     = FEATURES_PER_VECTOR * VECTORS_PER_FRAME // 2   # 12240
S2MM_BYTES_PER_FRAME = VECTORS_PER_FRAME * 4                          # 2040
GPIO_CH1, GPIO_CH2 = 0x0000, 0x0008
EXPECTED_MODEL_ABI = 0xA2C12001

COUNTERS = [
    ("gpio_beats",     GPIO_CH1, "adapter_accepted_feature_beats"),
    ("gpio_beats",     GPIO_CH2, "a2_vector_accepted_count"),
    ("gpio_a2_feat",   GPIO_CH1, "a2_feature_accepted_count"),
    ("gpio_a2_feat",   GPIO_CH2, "adapter_completed_vectors"),
    ("gpio_a2_dec",    GPIO_CH1, "a2_decision_produced_count"),
    ("gpio_a2_dec",    GPIO_CH2, "a2_decision_accepted_count"),
    ("gpio_a2_frame",  GPIO_CH1, "a2_frame_reset_count"),
    ("gpio_a2_frame",  GPIO_CH2, "a2_drop_count"),
    ("gpio_sink",      GPIO_CH1, "output_decision_count"),
    ("gpio_sink",      GPIO_CH2, "sink_in_decisions"),
    ("gpio_markers",   GPIO_CH1, "frame_start_count"),
    ("gpio_markers",   GPIO_CH2, "frame_end_count"),
    ("gpio_flags",     GPIO_CH1, "flags_raw"),
    ("gpio_flags",     GPIO_CH2, "model_abi_id"),
]
FLAG_BITS = ["a2_protocol_error", "a2_fifo_overflow", "a2_vector_error",
             "adapter_input_tlast_misaligned", "adapter_sign_extension_error",
             "sink_index_error"]


def alloc(n_bytes, dtype=np.uint32):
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
    raise KeyError("IP %r not found; available: %s" % (suffix, sorted(overlay.ip_dict)))


def read_counters(overlay, mmios):
    from pynq import MMIO
    out = {}
    for inst, off, name in COUNTERS:
        if inst not in mmios:
            mmios[inst] = MMIO(find_ip(overlay, inst)["phys_addr"], 0x100)
        out[name] = int(mmios[inst].read(off)) & 0xFFFFFFFF
    raw = out.pop("flags_raw")
    for i, b in enumerate(FLAG_BITS):
        out[b] = int((raw >> i) & 1)
    out["a2_max_outstanding"] = int((raw >> 6) & 0x7)
    return out


_PARTIAL_TX = {}


def partial_tx(n_words):
    """A PARTIAL chunk needs its own correctly-sized contiguous buffer.

    Slicing a PYNQ ContiguousArray returns a plain ndarray view that has lost the
    `cacheable` attribute, and pynq.lib.dma.transfer() calls array.flush() on it.  Track A
    never hit this (384 frames = 16 x 24 exactly); Track B frame counts are not multiples
    of the chunk size.  Allocating per distinct partial size is correct and cheap.
    """
    if n_words not in _PARTIAL_TX:
        _PARTIAL_TX[n_words] = alloc(n_words * 4)
    return _PARTIAL_TX[n_words]


def run_job(overlay, dma, mmios, tx, rxs, fpc, job):
    """One replay job on an already-loaded overlay."""
    class A(object):
        pass
    args = A()
    for k, v in job.items():
        setattr(args, k.replace("-", "_"), v)
    feats = np.fromfile(args.features, dtype="<u4")
    golds = np.fromfile(args.expected, dtype="<u4")
    assert feats.size % WORDS_PER_FRAME == 0, feats.size
    n_frames = feats.size // WORDS_PER_FRAME
    assert golds.size == n_frames * VECTORS_PER_FRAME, (golds.size, n_frames)
    n_dec = int(golds.size)

    base = read_counters(overlay, mmios)   # free-running since PL load -> use DELTAS
    all_words = np.empty(n_dec, dtype=np.uint32)
    n_dma_tx = 0
    n_chunks = 0
    written = 0
    t0 = time.time()
    for c0 in range(0, n_frames, fpc):
        nf = min(fpc, n_frames - c0)
        nw = nf * WORDS_PER_FRAME
        buf = tx if nw == tx.shape[0] else partial_tx(nw)
        buf[:] = feats[c0 * WORDS_PER_FRAME:(c0 + nf) * WORDS_PER_FRAME]
        for k in range(nf):
            rxs[k][:] = 0xDEADBEEF
        try:
            buf.flush()
            for k in range(nf):
                rxs[k].flush()
        except Exception:
            pass
        # ordering: arm S2MM before starting MM2S (Stage-1 §10 contract)
        dma.recvchannel.transfer(rxs[0])
        dma.sendchannel.transfer(buf)
        n_dma_tx += 1 + nf
        for k in range(nf):
            dma.recvchannel.wait()
            try:
                rxs[k].invalidate()
            except Exception:
                pass
            all_words[written:written + VECTORS_PER_FRAME] = np.array(rxs[k])
            written += VECTORS_PER_FRAME
            if k + 1 < nf:
                dma.recvchannel.transfer(rxs[k + 1])
        dma.sendchannel.wait()
        n_chunks += 1
        if c0 + nf >= n_frames:
            print("  %s chunk %d: %d/%d frames (%.1fs)"
                  % (args.label, n_chunks, c0 + nf, n_frames, time.time() - t0), flush=True)
    elapsed = time.time() - t0

    cls = (all_words & 0x3).astype(np.uint32)
    fsb = (all_words >> 8) & 1
    feb = (all_words >> 9) & 1
    idx = (all_words >> 16) & 0xFFFF

    ctr = read_counters(overlay, mmios)
    delta = {k: (int(ctr[k]) - int(base[k])) & 0xFFFFFFFF
             for k in ctr if k not in ("model_abi_id", "a2_max_outstanding") + tuple(FLAG_BITS)}

    exp_idx = np.tile(np.arange(VECTORS_PER_FRAME, dtype=np.uint32), n_frames)
    mism = np.flatnonzero(cls != golds)

    checks = {
        "decisions_returned":             (int(all_words.size), n_dec),
        "adapter_accepted_feature_beats": (delta["adapter_accepted_feature_beats"], n_dec * FEATURES_PER_VECTOR),
        "adapter_completed_vectors":      (delta["adapter_completed_vectors"], n_dec),
        "a2_feature_accepted_count":      (delta["a2_feature_accepted_count"], n_dec * FEATURES_PER_VECTOR),
        "a2_vector_accepted_count":       (delta["a2_vector_accepted_count"], n_dec),
        "a2_decision_produced_count":     (delta["a2_decision_produced_count"], n_dec),
        "a2_decision_accepted_count":     (delta["a2_decision_accepted_count"], n_dec),
        "output_decision_count":          (delta["output_decision_count"], n_dec),
        "frame_start_count":              (delta["frame_start_count"], n_frames),
        "frame_end_count":                (delta["frame_end_count"], n_frames),
        "a2_frame_reset_count":           (delta["a2_frame_reset_count"], n_frames),
        "a2_drop_count":                  (delta["a2_drop_count"], 0),
        "model_abi_id":                   (ctr["model_abi_id"], EXPECTED_MODEL_ABI),
        "self_index_ordered":             (int(np.array_equal(idx, exp_idx)), 1),
        "frame_start_bits":               (int(fsb.sum()), n_frames),
        "frame_end_bits":                 (int(feb.sum()), n_frames),
        "decision_mismatches":            (int(mism.size), 0),
    }
    for b in FLAG_BITS:
        checks[b] = (ctr[b], 0)
    ok = all(a == e for a, e in checks.values())

    print("=== %s : %d frames / %d decisions ===" % (args.label, n_frames, n_dec))
    for k, (a, e) in checks.items():
        if a != e:
            print("  **FAIL** %-34s %12s expected %s" % (k, a, e))
    print("  %s  mismatches %d/%d  elapsed %.2f s"
          % ("PASS" if ok else "FAIL", mism.size, n_dec, elapsed))

    Path(args.out).parent.mkdir(parents=True, exist_ok=True)
    Path(args.out).write_text(json.dumps({
        "label": args.label, "frames": int(n_frames), "vectors": n_dec,
        "features": int(n_dec * FEATURES_PER_VECTOR),
        "frames_per_chunk": fpc, "dma_transactions": int(n_dma_tx),
        "chunks": int(n_chunks), "elapsed_s": elapsed, "pass": bool(ok),
        "checks": {k: {"actual": int(a), "expected": int(e)} for k, (a, e) in checks.items()},
        "counters_delta": delta, "counters_final": ctr,
        "mismatch_indices": mism[:5000].tolist(),
        "mismatch_total": int(mism.size),
    }, indent=2) + "\n")
    np.array(cls, dtype="<u4").tofile(args.decisions_out)
    return bool(ok), int(mism.size), int(n_dec)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--jobs", required=True, help="JSON list of replay jobs")
    ap.add_argument("--overlay", default="./overlays/stage1_replay.bit")
    ap.add_argument("--frames-per-chunk", type=int, default=24)
    args = ap.parse_args()
    jobs = json.loads(Path(args.jobs).read_text())

    from pynq import Overlay
    print("loading overlay %s" % args.overlay, flush=True)
    overlay = Overlay(args.overlay)
    overlay._ip_map._description["ip"]["axi_dma_nn"]["interrupts"] = {}
    dma = getattr(overlay, "axi_dma_nn", None) or overlay.__getattr__("axi_dma_nn")
    mmios = {}
    fpc = max(1, int(args.frames_per_chunk))
    tx = alloc(fpc * WORDS_PER_FRAME * 4)
    rxs = [alloc(S2MM_BYTES_PER_FRAME) for _ in range(fpc)]

    all_ok = True
    tot_mism = tot_dec = 0
    t0 = time.time()
    for j, job in enumerate(jobs, 1):
        job.setdefault("frames_per_chunk", fpc)
        ok, mism, ndec = run_job(overlay, dma, mmios, tx, rxs, fpc, job)
        all_ok &= ok
        tot_mism += mism
        tot_dec += ndec
        print("  [%d/%d] %s -> %s  (%.0fs elapsed)"
              % (j, len(jobs), job.get("label", ""), "PASS" if ok else "FAIL",
                 time.time() - t0), flush=True)
    print("\nALL JOBS: %s   total mismatches %d / %d decisions   %.1f s"
          % ("PASS" if all_ok else "FAIL", tot_mism, tot_dec, time.time() - t0))
    return 0 if all_ok else 1


if __name__ == "__main__":
    sys.exit(main())
