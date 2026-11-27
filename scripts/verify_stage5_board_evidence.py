#!/usr/bin/env python3
"""Independently verify future Stage-5 ZedBoard evidence.

The board runner's top-level ``pass`` field is deliberately ignored.  This verifier
recomputes every equality from raw JSON fields, independently decodes the little-endian
decision binaries, compares them with the frozen expected stream, checks cross-run
prefix consistency, and hashes every raw evidence artifact.

No board is needed to run ``--self-test``.  That mode reads only frozen/simulated project
artifacts and creates no board-result file.
"""

from __future__ import print_function

import argparse
import copy
import hashlib
import json
import os
import struct
import sys
from types import SimpleNamespace


ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", ".."))
DEFAULT_ARTIFACTS = os.path.join(ROOT, "artifacts", "stage5_cfo_replay")
DEFAULT_BOARD = os.path.join(DEFAULT_ARTIFACTS, "board")
ABI_ID = 0xA2C12001
VECTORS_PER_FRAME = 510
FEATURES_PER_VECTOR = 48

QUALIFICATION = [
    {
        "id": "frame_000", "increment": -111825737, "raw": 18687, "decim": 4736,
        "nco_crc": 0x50A59254, "srrc_crc": 0x374F9CB9,
        "agc_crc": 0x000ADE1E, "f8_crc": 0x59C0FD05,
    },
    {
        "id": "frame_003", "increment": 55912869, "raw": 18673, "decim": 4733,
        "nco_crc": 0xE0DB7CF4, "srrc_crc": 0xBAE4746F,
        "agc_crc": 0x912D27DB, "f8_crc": 0x38C36AC7,
    },
    {
        "id": "frame_005", "increment": 83902857, "raw": 18686, "decim": 4736,
        "nco_crc": 0x2E09BB45, "srrc_crc": 0x34ACB56F,
        "agc_crc": 0x57353746, "f8_crc": 0x84EB7BC3,
    },
]

ERROR_FIELDS = [
    "a2_protocol_error", "a2_fifo_overflow", "a2_vector_error",
    "d48_window_overrun", "d48_sample_index_error", "raw_s12_range_error",
    "sink_index_error", "agc_energy_overflow", "agc_spacing_error",
    "agc_rsqrt_range_error", "agc_shift_error", "agc_saturation_sticky",
    "agc_align_error", "srrc_engine_overrun", "srrc_out_overflow",
    "decim_phase_error", "flush_range_error", "flush_overlap_error",
    "cfo_command_range_error",
]


def sha256(path):
    h = hashlib.sha256()
    with open(path, "rb") as fh:
        while True:
            chunk = fh.read(1024 * 1024)
            if not chunk:
                break
            h.update(chunk)
    return h.hexdigest()


def artifact_info(path):
    return {
        "path": os.path.abspath(path),
        "bytes": os.path.getsize(path),
        "sha256": sha256(path),
    }


def load_json(path):
    with open(path, "r") as fh:
        return json.load(fh)


def decode_u32le_bytes(blob):
    if len(blob) % 4:
        raise ValueError("decision byte count is not divisible by four")
    return [x[0] for x in struct.iter_unpack("<I", blob)]


def decode_decisions(path):
    with open(path, "rb") as fh:
        return decode_u32le_bytes(fh.read())


def expected_check_map(frame_count):
    frames = QUALIFICATION[:frame_count]
    nd = frame_count * VECTORS_PER_FRAME
    nfeat = nd * FEATURES_PER_VECTOR
    total_raw = sum(x["raw"] for x in frames)
    total_flush = frame_count * 256
    total_decim = sum(x["decim"] for x in frames)
    out = {
        "decisions_returned": nd,
        "raw_replay_in_words": total_raw,
        "raw_source_samples": total_raw,
        "raw_s12_range_error": 0,
        "frames_armed": frame_count,
        "cfo_commands_accepted": frame_count,
        "cfo_command_range_error": 0,
        "cfo_active_increment": frames[-1]["increment"],
        "nco_outputs": total_raw,
        "nco_crc32_words": 2 * frames[-1]["raw"],
        "flush_samples": total_flush,
        "flush_bursts": frame_count,
        "flush_range_error": 0,
        "flush_overlap_error": 0,
        "srrc_total_inputs": total_raw + total_flush,
        "decim_samples": total_raw + total_flush,
        "decim_anchors": total_decim,
        "decim_phase_error": 0,
        "srrc_acc_overflow": 0,
        "srrc_out_saturation": 0,
        "srrc_engine_overrun": 0,
        "srrc_out_overflow": 0,
        "srrc_adapter_out_samples": total_decim,
        "srrc_adapter_overflow": 0,
        "agc_in_samples": total_decim,
        "agc_out_samples": total_decim,
        "agc_state_updates": total_decim,
        "agc_acq_resets": frame_count,
        "agc_floor_clamps": 0,
        "agc_out_saturations": 0,
        "d48_samples_accepted": total_decim,
        "d48_vectors_emitted": nd,
        "d48_features_emitted": nfeat,
        "d48_frames_completed": frame_count,
        "d48_first_window_start": 324,
        "quantizer_out_features": nfeat,
        "quantizer_saturation_count": 0,
        "a2_feature_accepted_count": nfeat,
        "a2_vector_accepted_count": nd,
        "a2_decision_produced_count": nd,
        "a2_decision_accepted_count": nd,
        "a2_frame_reset_count": frame_count,
        "a2_drop_count": 0,
        "output_decision_count": nd,
        "model_abi_id": ABI_ID,
        "self_index_ordered": 1,
        "frame_start_bits": frame_count,
        "frame_end_bits": frame_count,
        "decision_mismatches": 0,
    }
    for frame in frames:
        tag = frame["id"]
        out["nco_crc32_" + tag] = frame["nco_crc"]
        out["srrc_crc32_" + tag] = frame["srrc_crc"]
        out["agc_crc32_" + tag] = frame["agc_crc"]
        out["feature_crc32_" + tag] = frame["f8_crc"]
        out["cfo_increment_" + tag] = frame["increment"]
    for name in ERROR_FIELDS:
        out[name] = 0
    return out


class Audit(object):
    def __init__(self):
        self.errors = []
        self.equalities_checked = 0

    def equal(self, label, actual, expected):
        self.equalities_checked += 1
        if actual != expected:
            self.errors.append("%s: actual %r != expected %r" % (label, actual, expected))

    def require(self, condition, message):
        self.equalities_checked += 1
        if not condition:
            self.errors.append(message)

    def get(self, mapping, key, label):
        if not isinstance(mapping, dict) or key not in mapping:
            self.errors.append("%s: missing key %r" % (label, key))
            return None
        return mapping[key]


def verify_json_document(doc, frame_count, audit, label):
    frames = QUALIFICATION[:frame_count]
    frame_ids = [x["id"] for x in frames]
    raw_counts = [x["raw"] for x in frames]
    flush_counts = [256] * frame_count
    decim_counts = [x["decim"] for x in frames]
    increments = [x["increment"] for x in frames]
    nd = frame_count * VECTORS_PER_FRAME
    nfeat = nd * FEATURES_PER_VECTOR

    audit.equal(label + ".frames", doc.get("frames"), frame_count)
    audit.equal(label + ".qualification_frames", doc.get("qualification_frames"), frame_ids)
    audit.equal(label + ".raw_source_samples", doc.get("raw_source_samples"), raw_counts)
    audit.equal(label + ".flush_samples", doc.get("flush_samples"), flush_counts)
    audit.equal(label + ".increment_codes", doc.get("increment_codes"), increments)
    audit.equal(label + ".decimated_outputs", doc.get("decimated_outputs"), decim_counts)
    audit.equal(label + ".vectors", doc.get("vectors"), nd)
    audit.equal(label + ".features", doc.get("features"), nfeat)

    # Never inspect doc["pass"] as evidence.  Every declared check is recomputed.
    checks = doc.get("checks")
    audit.require(isinstance(checks, dict), label + ".checks is not an object")
    if not isinstance(checks, dict):
        checks = {}
    for name, item in sorted(checks.items()):
        if not isinstance(item, dict) or "actual" not in item or "expected" not in item:
            audit.errors.append("%s.checks.%s is malformed" % (label, name))
            continue
        audit.equal("%s.checks.%s declared equality" % (label, name),
                    item["actual"], item["expected"])

    required = expected_check_map(frame_count)
    for name, expected in sorted(required.items()):
        item = checks.get(name)
        if not isinstance(item, dict):
            audit.errors.append("%s.checks.%s missing" % (label, name))
            continue
        audit.equal("%s.checks.%s.actual" % (label, name), item.get("actual"), expected)
        audit.equal("%s.checks.%s.expected" % (label, name), item.get("expected"), expected)

    counters = doc.get("counters")
    audit.require(isinstance(counters, dict), label + ".counters is not an object")
    if not isinstance(counters, dict):
        counters = {}
    counter_expect = {
        "model_abi_id": ABI_ID,
        "sink_in_decisions": nd,
        "output_decision_count": nd,
        "cfo_commands_accepted": frame_count,
        "raw_source_samples": sum(raw_counts),
        "nco_outputs": sum(raw_counts),
        "flush_samples": sum(flush_counts),
        "decim_anchors": sum(decim_counts),
        "agc_out_samples": sum(decim_counts),
        "d48_vectors_emitted": nd,
        "d48_features_emitted": nfeat,
        "a2_decision_accepted_count": nd,
        "quantizer_saturation_count": 0,
        "srrc_acc_overflow": 0,
        "srrc_out_saturation": 0,
        "srrc_adapter_overflow": 0,
        "a2_drop_count": 0,
    }
    for name in ERROR_FIELDS:
        counter_expect[name] = 0
    for name, expected in sorted(counter_expect.items()):
        audit.equal("%s.counters.%s" % (label, name), counters.get(name), expected)

    per_frame = doc.get("per_frame")
    audit.require(isinstance(per_frame, list), label + ".per_frame is not an array")
    if not isinstance(per_frame, list):
        per_frame = []
    audit.equal(label + ".per_frame length", len(per_frame), frame_count)
    cumulative_raw = cumulative_decim = 0
    for index, frozen in enumerate(frames):
        if index >= len(per_frame) or not isinstance(per_frame[index], dict):
            audit.errors.append("%s.per_frame[%d] missing or malformed" % (label, index))
            continue
        item = per_frame[index]
        cumulative_raw += frozen["raw"]
        cumulative_decim += frozen["decim"]
        prefix = "%s.per_frame[%d]" % (label, index)
        audit.equal(prefix + ".frame", item.get("frame"), frozen["id"])
        audit.equal(prefix + ".increment_code", item.get("increment_code"), frozen["increment"])
        audit.equal(prefix + ".active_increment_readback",
                    item.get("active_increment_readback"), frozen["increment"])
        audit.equal(prefix + ".nco_crc32", item.get("nco_crc32"), frozen["nco_crc"])
        audit.equal(prefix + ".nco_crc32_words", item.get("nco_crc32_words"), 2 * frozen["raw"])
        audit.equal(prefix + ".srrc_crc32", item.get("srrc_crc32"), frozen["srrc_crc"])
        audit.equal(prefix + ".srrc_crc32_words", item.get("srrc_crc32_words"),
                    2 * frozen["decim"])
        audit.equal(prefix + ".agc_crc32", item.get("agc_crc32"), frozen["agc_crc"])
        audit.equal(prefix + ".feature_crc32_frame", item.get("feature_crc32_frame"),
                    frozen["f8_crc"])
        audit.equal(prefix + ".raw_source_samples cumulative",
                    item.get("raw_source_samples"), cumulative_raw)
        audit.equal(prefix + ".nco_outputs cumulative", item.get("nco_outputs"), cumulative_raw)
        audit.equal(prefix + ".flush_samples cumulative", item.get("flush_samples"), 256 * (index + 1))
        audit.equal(prefix + ".srrc_fir_outputs per-frame",
                    item.get("srrc_fir_outputs"), decim_counts[index])
        audit.equal(prefix + ".expected_nco_crc32", item.get("expected_nco_crc32"),
                    frozen["nco_crc"])
        audit.equal(prefix + ".expected_srrc_crc32", item.get("expected_srrc_crc32"),
                    frozen["srrc_crc"])
        audit.equal(prefix + ".expected_agc_crc32", item.get("expected_agc_crc32"),
                    frozen["agc_crc"])
        audit.equal(prefix + ".expected_feature_crc32", item.get("expected_feature_crc32"),
                    frozen["f8_crc"])

    audit.equal(label + ".expected_nco_crc32",
                doc.get("expected_nco_crc32"), ["0x%08X" % x["nco_crc"] for x in frames])
    audit.equal(label + ".expected_srrc_crc32",
                doc.get("expected_srrc_crc32"), ["0x%08X" % x["srrc_crc"] for x in frames])
    audit.equal(label + ".expected_agc_crc32",
                doc.get("expected_agc_crc32"), ["0x%08X" % x["agc_crc"] for x in frames])
    audit.equal(label + ".expected_feature_crc32",
                doc.get("expected_feature_crc32"), ["0x%08X" % x["f8_crc"] for x in frames])


def verify_decision_stream(path, expected, audit, label):
    try:
        got = decode_decisions(path)
    except Exception as exc:
        audit.errors.append("%s: cannot decode: %s" % (label, exc))
        return []
    audit.equal(label + " decision count", len(got), len(expected))
    bad_range = [i for i, value in enumerate(got) if value < 0 or value > 3]
    audit.equal(label + " out-of-range count", len(bad_range), 0)
    mismatches = [i for i, pair in enumerate(zip(got, expected)) if pair[0] != pair[1]]
    if len(got) != len(expected):
        mismatches.extend(range(min(len(got), len(expected)), max(len(got), len(expected))))
    audit.equal(label + " mismatch count", len(mismatches), 0)
    return got


def run_verification(args):
    audit = Audit()
    expected_path = args.expected_decisions
    expected_three = decode_decisions(expected_path)
    audit.equal("frozen expected decision count", len(expected_three), 1530)
    audit.equal("frozen expected out-of-range count",
                len([x for x in expected_three if x < 0 or x > 3]), 0)

    raw_artifacts = {}
    one_doc = load_json(args.one_json)
    verify_json_document(one_doc, 1, audit, "one_frame_json")
    one = verify_decision_stream(args.one_decisions, expected_three[:510], audit,
                                 "one_frame_decisions")
    raw_artifacts["BOARD_RESULT_1f.json"] = artifact_info(args.one_json)
    raw_artifacts["board_decisions_1f.bin"] = artifact_info(args.one_decisions)

    three = []
    if args.mode == "complete":
        three_doc = load_json(args.three_json)
        verify_json_document(three_doc, 3, audit, "three_frame_json")
        three = verify_decision_stream(args.three_decisions, expected_three, audit,
                                       "three_frame_decisions")
        audit.equal("cross-run one-frame == three-frame prefix", one, three[:510])
        raw_artifacts["BOARD_RESULT_3f.json"] = artifact_info(args.three_json)
        raw_artifacts["board_decisions_3f.bin"] = artifact_info(args.three_decisions)

    result = {
        "schema": "STAGE5-BOARD-EVIDENCE-INDEPENDENT-VERIFICATION-v1",
        "mode": args.mode,
        "status": "PASS" if not audit.errors else "FAIL",
        "board_evidence_verified": not audit.errors,
        "runner_pass_field_trusted": False,
        "equalities_checked": audit.equalities_checked,
        "raw_artifacts": raw_artifacts,
        "frozen_expected_decisions": artifact_info(expected_path),
        "errors": audit.errors,
    }
    if args.out:
        with open(args.out, "w") as fh:
            json.dump(result, fh, indent=2, sort_keys=True)
            fh.write("\n")
    return result


def self_test(expected_path=None, dataset_path=None, manifest_path=None,
              all6_expected_path=None, zero_cfo_identity_path=None):
    expected_path = expected_path or os.path.join(DEFAULT_ARTIFACTS,
                                                   "expected_decisions_3frame.bin")
    dataset_path = dataset_path or os.path.join(DEFAULT_ARTIFACTS, "STAGE5_DATASET.json")
    manifest_path = manifest_path or os.path.join(
        DEFAULT_ARTIFACTS, "gate_b_frozen_candidate_2026-08-20",
        "FROZEN_CANDIDATE_MANIFEST.json")
    all6_expected_path = all6_expected_path or os.path.join(
        DEFAULT_ARTIFACTS, "all6_regression", "expected_decisions_all6.bin")
    zero_cfo_identity_path = zero_cfo_identity_path or os.path.join(
        DEFAULT_ARTIFACTS, "all6_regression", "FRAME_002_ZERO_CFO_IDENTITY.json")
    failures = []

    decisions = decode_decisions(expected_path)
    if len(decisions) != 1530 or any(x > 3 for x in decisions):
        failures.append("frozen expected decision stream count/range")
    with open(expected_path, "rb") as fh:
        one_frame_blob = fh.read(510 * 4)
    if decode_u32le_bytes(one_frame_blob) != decisions[:510]:
        failures.append("one-frame expected prefix decode")

    # Simulation-derived all-six evidence must preserve the exact qualification-frame
    # stream ordering [frame_000, frame_003, frame_005].  This exercises the same binary
    # decoder used for future board results without creating or labelling synthetic files
    # as board evidence.
    all6 = decode_decisions(all6_expected_path)
    selected = []
    for frame_index in (0, 3, 5):
        lo = frame_index * VECTORS_PER_FRAME
        selected.extend(all6[lo:lo + VECTORS_PER_FRAME])
    if len(all6) != 6 * VECTORS_PER_FRAME or selected != decisions:
        failures.append("all-six simulation decisions versus frozen qualification stream")

    zero_identity = load_json(zero_cfo_identity_path)
    zero_mismatches = zero_identity.get("mismatches", {})
    if zero_identity.get("frame") != "frame_002" or \
            zero_identity.get("increment_code") != 0 or \
            not isinstance(zero_mismatches, dict) or not zero_mismatches or \
            any(value != 0 for value in zero_mismatches.values()):
        failures.append("frame_002 zero-CFO simulation identity")

    dataset = load_json(dataset_path)
    for frozen in QUALIFICATION:
        row = dataset.get("frames", {}).get(frozen["id"], {})
        expected = {
            "increment_code": frozen["increment"],
            "raw_source_samples": frozen["raw"],
            "decimated_outputs": frozen["decim"],
            "nco_output_crc32": "0x%08X" % frozen["nco_crc"],
            "decimated_crc32": "0x%08X" % frozen["srrc_crc"],
            "agc_output_crc32": "0x%08X" % frozen["agc_crc"],
            "feature_crc32": "0x%08X" % frozen["f8_crc"],
        }
        for name, value in expected.items():
            if row.get(name) != value:
                failures.append("dataset %s.%s" % (frozen["id"], name))

    manifest = load_json(manifest_path)
    frozen_root = os.path.dirname(manifest_path)
    for name, meta in manifest.get("files", {}).items():
        path = os.path.join(frozen_root, name)
        if not os.path.isfile(path) or os.path.getsize(path) != meta.get("bytes") or \
                sha256(path) != meta.get("sha256"):
            failures.append("frozen candidate manifest mismatch: " + name)

    # In-memory unit test only: prove a forged top-level pass cannot hide a bad check.
    expected = expected_check_map(1)
    doc = {
        "checks": dict((k, {"actual": v, "expected": v}) for k, v in expected.items())
    }
    forged = copy.deepcopy(doc)
    forged["pass"] = True
    forged["checks"]["model_abi_id"]["actual"] = 0
    probe = Audit()
    for name, item in forged["checks"].items():
        probe.equal(name, item["actual"], item["expected"])
    if not probe.errors:
        failures.append("tamper detection unit probe")

    # Regression fixtures are the immutable, real board artefacts collected for
    # Stage-5 closure.  Exercise both public modes without writing verifier
    # output: `srrc_fir_outputs` is per-frame retained phase-0 output, whereas
    # `srrc_total_inputs` is full-rate input and `decim_anchors` is cumulative.
    # Keeping all three assertions here prevents either of the two historical
    # schema-semantic confusions from returning unnoticed.
    fixture = SimpleNamespace(
        expected_decisions=expected_path,
        one_json=os.path.join(DEFAULT_BOARD, "BOARD_RESULT_1f.json"),
        one_decisions=os.path.join(DEFAULT_BOARD, "board_decisions_1f.bin"),
        three_json=os.path.join(DEFAULT_BOARD, "BOARD_RESULT_3f.json"),
        three_decisions=os.path.join(DEFAULT_BOARD, "board_decisions_3f.bin"),
        out=None,
    )
    if not all(os.path.isfile(path) for path in (
            fixture.one_json, fixture.one_decisions,
            fixture.three_json, fixture.three_decisions)):
        failures.append("real-board regression fixtures missing")
    else:
        fixture.mode = "1f"
        one_fixture = run_verification(fixture)
        if one_fixture["status"] != "PASS" or one_fixture["equalities_checked"] != 272:
            failures.append("one-frame real-board fixture regression")
        fixture.mode = "complete"
        complete_fixture = run_verification(fixture)
        if complete_fixture["status"] != "PASS" or complete_fixture["equalities_checked"] != 607:
            failures.append("three-frame real-board fixture regression")
        doc = load_json(fixture.three_json)
        actual = [item.get("srrc_fir_outputs") for item in doc.get("per_frame", [])]
        if actual != [4736, 4733, 4736]:
            failures.append("per-frame retained SRRC output semantics")
        checks = doc.get("checks", {})
        if checks.get("srrc_total_inputs", {}).get("actual") != 56814:
            failures.append("full-rate SRRC input total semantics")
        if checks.get("decim_anchors", {}).get("actual") != 14205:
            failures.append("cumulative decimated total semantics")

    print("STAGE5_BOARD_VERIFIER_SELF_TEST: %s" % ("PASS" if not failures else "FAIL"))
    print("  frozen expected decisions: %d, sha256=%s" %
          (len(decisions), sha256(expected_path)))
    print("  all-six simulated decisions: %d, sha256=%s" %
          (len(all6), sha256(all6_expected_path)))
    print("  frame_002 zero-CFO identity boundaries: %d" % len(zero_mismatches))
    print("  qualification metadata rows: %d" % len(QUALIFICATION))
    print("  frozen candidate files rehashed: %d" % len(manifest.get("files", {})))
    print("  forged-pass negative probe: %s" % ("detected" if probe.errors else "MISSED"))
    print("  real-board schema fixtures: 1f/complete, per-frame=[4736,4733,4736], "
          "decim-total=14205, full-rate-input-total=56814")
    for failure in failures:
        print("  FAIL: " + failure)
    return 0 if not failures else 1


def parse_args(argv):
    parser = argparse.ArgumentParser()
    parser.add_argument("--mode", choices=["1f", "complete"], default="complete")
    parser.add_argument("--board-dir", default=DEFAULT_BOARD)
    parser.add_argument("--one-json", default=None)
    parser.add_argument("--one-decisions", default=None)
    parser.add_argument("--three-json", default=None)
    parser.add_argument("--three-decisions", default=None)
    parser.add_argument("--expected-decisions", default=os.path.join(
        DEFAULT_ARTIFACTS, "expected_decisions_3frame.bin"))
    parser.add_argument("--out", default=None)
    parser.add_argument("--self-test", action="store_true")
    args = parser.parse_args(argv)
    if args.one_json is None:
        args.one_json = os.path.join(args.board_dir, "BOARD_RESULT_1f.json")
    if args.one_decisions is None:
        args.one_decisions = os.path.join(args.board_dir, "board_decisions_1f.bin")
    if args.three_json is None:
        args.three_json = os.path.join(args.board_dir, "BOARD_RESULT_3f.json")
    if args.three_decisions is None:
        args.three_decisions = os.path.join(args.board_dir, "board_decisions_3f.bin")
    return args


def main(argv=None):
    args = parse_args(argv)
    if args.self_test:
        return self_test(expected_path=args.expected_decisions)
    needed = [args.one_json, args.one_decisions]
    if args.mode == "complete":
        needed += [args.three_json, args.three_decisions]
    missing = [path for path in needed if not os.path.isfile(path)]
    if missing:
        for path in missing:
            print("MISSING REAL BOARD ARTIFACT: %s" % path, file=sys.stderr)
        return 2
    try:
        result = run_verification(args)
    except Exception as exc:
        print("STAGE5_BOARD_EVIDENCE_VERIFICATION: ERROR: %s" % exc, file=sys.stderr)
        return 2
    print("STAGE5_BOARD_EVIDENCE_VERIFICATION: %s (%d equalities)" %
          (result["status"], result["equalities_checked"]))
    for name, info in sorted(result["raw_artifacts"].items()):
        print("  %s bytes=%d sha256=%s" % (name, info["bytes"], info["sha256"]))
    for error in result["errors"]:
        print("  FAIL: " + error)
    return 0 if result["status"] == "PASS" else 1


if __name__ == "__main__":
    sys.exit(main())
