#!/usr/bin/env python3
"""RFSoC 4x2 PYNQ capture and 50-ohm termination baseline analysis (Step 1-2).

Target overlay: rfsoc_adc_capture.{bit,hwh} (No-Mixer real mode, 307.2 MS/s,
128-bit AXIS = 8 int16 words/beat, 1024 beats = 8192 samples = 16 KiB).
"""
import argparse
import numpy as np


def analyze_capture(samples: np.ndarray, fs_hz: float = 307.2e6, full_scale: float = 32768.0) -> dict:
    x = np.asarray(samples, dtype=np.float64)
    mean_code = float(np.mean(x))
    noise_rms = float(np.sqrt(np.mean((x - mean_code) ** 2)))
    total_rms = float(np.sqrt(np.mean(x ** 2)))
    window = np.hanning(len(x))
    spec = np.fft.rfft((x - mean_code) * window)
    freqs_mhz = np.fft.rfftfreq(len(x), d=1.0 / fs_hz) / 1e6
    mag_db = 20.0 * np.log10(np.abs(spec) + 1e-12)
    return {
        "n_samples": len(x),
        "min_code": int(np.min(x)),
        "max_code": int(np.max(x)),
        "pk_pk": int(np.max(x) - np.min(x)),
        "mean_code": mean_code,
        "dc_dbfs": 20.0 * np.log10(max(abs(mean_code), 1e-12) / full_scale),
        "noise_rms_codes": noise_rms,
        "noise_rms_dbfs": 20.0 * np.log10(max(noise_rms, 1e-12) / full_scale),
        "total_rms_codes": total_rms,
        "total_rms_dbfs": 20.0 * np.log10(max(total_rms, 1e-12) / full_scale),
        "bin_khz": (fs_hz / len(x)) / 1e3,
        "freqs_mhz": freqs_mhz,
        "mag_db": mag_db,
    }


def main() -> None:
    parser = argparse.ArgumentParser(description="Capture 16 KiB from RFSoC 4x2 ADC-D via AXI DMA S2MM.")
    parser.add_argument("--overlay", default="rfsoc_adc_capture.bit", help="Path to RFSoC .bit overlay")
    parser.add_argument("--beats", type=int, default=1024, help="Packetizer beat count (default: 1024)")
    parser.add_argument("--words-per-beat", type=int, default=8, help="16-bit words per 128-bit beat (default: 8)")
    args = parser.parse_args()

    from pynq import Overlay, allocate

    ol = Overlay(args.overlay)
    dma = ol.axi_dma_0
    n_words = args.beats * args.words_per_beat
    buf = allocate(shape=(n_words,), dtype=np.int16)
    dma.recvchannel.transfer(buf)
    dma.recvchannel.wait()

    res = analyze_capture(buf)
    print(f"Samples     : {res['n_samples']} ({res['n_samples'] * 2} bytes)")
    print(f"Min/Max/PkPk: {res['min_code']} / {res['max_code']} / {res['pk_pk']} codes")
    print(f"Mean (DC)   : {res['mean_code']:.4f} codes ({res['dc_dbfs']:.2f} dBFS)")
    print(f"Noise RMS   : {res['noise_rms_codes']:.4f} codes ({res['noise_rms_dbfs']:.2f} dBFS)")
    print(f"Total RMS   : {res['total_rms_codes']:.4f} codes ({res['total_rms_dbfs']:.2f} dBFS)")
    print(f"FFT Bin     : {res['bin_khz']:.2f} kHz/bin")


if __name__ == "__main__":
    main()
