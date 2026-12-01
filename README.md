# Folded CIFG-LSTM QPSK Neural Demodulator (FPGA RTL) & RFSoC 4x2 Capture Bring-Up

Bit-exact **SystemVerilog RTL** implementation of a folded **H=20 CIFG-LSTM + LayerNorm** neural QPSK demodulator (`user.org:user:nn_demodulator:2.0`, ABI `0xA2C12001`) with a portable fixed-point digital receiver frontend (`P36 CFO NCO -> 257-tap SRRC -> Causal AGC -> D48 -> F8`) qualified on **ZedBoard (`XC7Z020`)**, alongside the next-generation **RFSoC 4x2 (`XCZU48DR`)** RF-ADC capture bring-up and autonomous Stage-6 receiver migration contract.

> **Related Publication & Companion Edge Benchmark**
> - **Journal Paper (*Advances in Space Research*, 2026)**: DOI: [10.1016/j.asr.2026.05.094](https://doi.org/10.1016/j.asr.2026.05.094) · [ScienceDirect](https://www.sciencedirect.com/science/article/pii/S0273117726007659)
> - **Embedded GPU / ARM Baseline**: [`LeoLiu913/jetson-orin-nano-qpsk-lstm-demod`](https://github.com/LeoLiu913/jetson-orin-nano-qpsk-lstm-demod) — Jetson Orin Nano 15W ONNX Runtime / TensorRT evaluation (`0.912 ms` / `0.559 Msym/s` at `B=1`, `4.93 W` mean) that quantified the sequential recurrent launch bottleneck motivating this FPGA RTL accelerator.

| Metric | Verified Hardware Result |
| --- | --- |
| **Target FPGAs** | Avnet ZedBoard (`XC7Z020`, Vivado 2019.2) & RealDigital RFSoC 4x2 (`XCZU48DR`, Vivado 2024.1) |
| **Neural Core Architecture** | Folded **H=20 CIFG-LSTM + LayerNorm + FC4 + Exact Argmax** (`w12a12_c16`, 4,264 params) |
| **Clock & Throughput** | `100.0 MHz` \| **`II = 104 cycles`** (`0.9615 Mvec/s` vs `0.9600 Mvec/s` nominal, `+0.16%` margin) |
| **ZedBoard Routed Resources** | A2 IP: **138 DSP, 12 BRAM** \| Full Stage-5 Replay: **193/220 DSP (87.7%), 21,759 LUT (40.9%), WNS `+0.033 ns`** |
| **Board Decision Parity** | **5,339,700 ZedBoard decisions vs SW reference: 0 mismatches (`ΔSER = 0`)** across 21 SNR points (`-5..+15 dB`) |
| **RFSoC 4x2 Capture Bring-Up** | `4.9152 GS/s -> 307.2 MS/s` DDC, **11+2 Safe CDC** (`0` Unsafe), Step 2 50 Ω **Noise RMS `-72.79 dBFS`** (WNS `+2.385 ns`) |

---

## 1. Why CIFG-LSTM for XC7Z020?
<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/figures/cifg_vs_lstm.png">
    <source media="(prefers-color-scheme: light)" srcset="docs/figures/light/cifg_vs_lstm_light.png">
    <img alt="CIFG vs Standard LSTM" src="docs/figures/light/cifg_vs_lstm_light.png">
  </picture>
</p>


- **25% Matrix-Multiply Elimination**: Coupling the forget gate (`f_t = 1 - i_t`, implemented in RTL as exact unsigned `u12` subtraction `f = 2048 - i` with 0 DSP / 0 ROM) removes the entire forget-gate MVM (`4H = 80` rows -> `3H = 60` rows, `-24.5%` parameters, `-24.6%` MACs).
- **Fits Tight 220-DSP Budget**: Enables full Stage-5 receiver closure on `XC7Z020` at **193 / 220 DSP48E1 (87.7%)** and `100 MHz` (`II = 104`) with only `+0.00167` FP32 SER shift (`0.20090 -> 0.20257`).

---

## 2. Hardware Architecture & Overlapped Pipeline

### Stage-5 ZedBoard Complete Receiver Datapath
<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/figures/stage5_receiver_github.png">
    <source media="(prefers-color-scheme: light)" srcset="docs/figures/light/stage5_receiver_github_light.png">
    <img alt="Stage-5 Receiver Blueprint" src="docs/figures/light/stage5_receiver_github_light.png" width="100%">
  </picture>
</p>

- **Portable Fixed-Point Frontend**: Phase-continuous P36 CFO NCO (`6 DSP`), tail-flush isolator (`+256` zeros downstream of NCO), `257-tap Q16` symmetric SRRC with phase-0 `/4` retention (`30 DSP`), causal AGC (`19 DSP`), D48 circular window builder, and ties-away `s12/F8` quantizer.
- **Zero-Stall Observability**: Four passive CRC32 handshaking monitors (`NCO`, `SRRC`, `AGC`, `Feature`) verify cycle-accurate parity between SW golden, RTL xsim, and real ZedBoard hardware. Routed utilization, timing, and power sign-off: [docs/reports/ROUTED_TIMING_AND_CDC_SUMMARY.md](docs/reports/ROUTED_TIMING_AND_CDC_SUMMARY.md).

### `NN_DEMODULATOR` Internal Micro-Architecture (`A2 V8-COMB`)
<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/figures/nn_demodulator_github.png">
    <source media="(prefers-color-scheme: light)" srcset="docs/figures/light/nn_demodulator_github_light.png">
    <img alt="NN_DEMODULATOR Internal Architecture" src="docs/figures/light/nn_demodulator_github_light.png" width="100%">
  </picture>
</p>

- **Row-Parallel Folded MVM (`60×68`)**: `10 × (68×72b)` weight ROM banks (`20 RAMB18E1`) stream into `120 DSP48E1` (`PREG=0`) with serial prefix-proven overflow-free accumulators (`accW s26/F19`, `accR s25/F21`).
- **Stall-Safe 4-Slot Reservation FIFO**: Bridges the pulse-only `a2f_core` to a fully backpressurable `M_AXIS_DECISION` output (verified under 600-cycle DMA stalls with `0` drops and `0` mismatches).
- **Exact Fixed-Point LayerNorm & Activations**: Pair-LUT linear interpolation (`2 RAMB36E1`) for `σ`/`tanh`, exact `div20` (3c), floor `isqrt` (16c), and `udiv` (24c) (`11 DSP`). Full bit-width & rounding contract: [docs/architecture/A2_FIXED_POINT_CONTRACT.md](docs/architecture/A2_FIXED_POINT_CONTRACT.md).

### Cycle-Accurate Overlapped Core Schedule (`II = 104 cycles`)
<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/figures/a2_overlapped_timeline.png">
    <source media="(prefers-color-scheme: light)" srcset="docs/figures/light/a2_overlapped_timeline_light.png">
    <img alt="A2 Overlapped Timeline" src="docs/figures/light/a2_overlapped_timeline_light.png" width="100%">
  </picture>
</p>

- `a2f_recurrent(n+1)` (`102 cyc`) executes concurrently with `a2f_ln_fc(n)` (`102 cyc`), overlapping input collection with core launch (`F0 -> F48 -> F150 -> F254`) for steady-state **`II = 104 cycles`** at `100 MHz`.

---

## 3. Incremental Verification (Stage 1–6) & Board Results

| Stage | Added PL Hardware | Input Test Format & Source | ZedBoard Result (Gate A) |
| --- | --- | --- | --- |
| **Stage 1** | Frozen A2 `NN_DEMODULATOR` + DMA | Pre-quantized D48/F8 (`s12/F8` in 16b) | `0/510` & `0/1,530` dec; ABI & flags PASS |
| **Stage 2** | `+ d48_window_builder, f8_quantizer` | Post-AGC IQ (`7.68 MS/s`; Q16 / Q25 in S3–5) | `0/1,530` dec; 1 CRC32 (F8) exact |
| **Stage 3** | `+ causal_agc` (`Q28 -> Q25`, 19 DSP) | Post-SRRC decimated IQ (`7.68 MS/s`, `s32/Q28`) | `0/1,530` dec; 2 CRC32 (AGC, F8) exact |
| **Stage 4** | `+ phase0_decim, 257-tap Q16 SRRC` | CFO-corrected raw IQ (`30.72 MS/s`, `s16` + flush) | `0/1,530` dec; 3 CRC32 (SRRC..F8) exact |
| **Stage 5** | `+ cfo_nco (P36), flush_ins` | Uncorrected raw IQ (`30.72 MS/s`, `s12`) + Host P36 cmd | `0/1,530` dec; 4 CRC32 (NCO..F8), **607 verifier checks** |
| **Stage 6** | Host SW Autonomous Sync + **Stage-1 Overlay** | 21-pt (`-5..+15 dB`) autonomous D48/F8 jobs | **5,339,700 dec (35 jobs), 0 mismatch, `ΔSER = 0`** |

> **Why Stage-6 uses Stage-1 Overlay**: Stage-5 hardcodes fixed 510-vector framing (`start = 324`) and host-supplied P36 CFO commands, whereas Stage-6 autonomous sync uses dynamic `origin + 784` timing from a `32,768`-point FFT CFO estimator and `L = 64` Header/CPO detector. Running the autonomous frontend in host SW and streaming D48/F8 features into the Stage-1 overlay proves bit-exact hardware equivalence of the frozen A2 IP across `-5..+15 dB`.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/figures/stage6_21point_ser.png">
  <source media="(prefers-color-scheme: light)" srcset="docs/figures/light/stage6_21point_ser_light.png">
  <img alt="Stage-6 21-Point Board SER Equivalence" src="docs/figures/light/stage6_21point_ser_light.png">
</picture>

- **Why ZedBoard Scope Closed**: Measured Cortex-A9 C+NEON PS CFO observation (`N = 32,768`) takes **`p50 = 72.817 ms`** vs the `4.2667 ms` real-time window (`17.1×` short; `5,527` backlog in 25 s), while `XC7Z020` has only `27` DSPs free after Stage-5. Full closure & feasibility details: [docs/architecture/STAGE_PROGRESSION_AND_VERIFICATION.md](docs/architecture/STAGE_PROGRESSION_AND_VERIFICATION.md).

---

## 4. Next-Gen Platform: RFSoC 4x2 Bring-Up (`XCZU48DR`)

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/figures/rfsoc_capture_dataflow.png">
  <source media="(prefers-color-scheme: light)" srcset="docs/figures/light/rfsoc_capture_dataflow_light.png">
  <img alt="RFSoC Capture Dataflow & CDC" src="docs/figures/light/rfsoc_capture_dataflow_light.png">
</picture>

- **Verified Capture Chain & Static CDC**: Tile 224 ADC0 (`4.9152 GS/s -> 16× DDC -> 307.2 MS/s`, 128b @ `38.400 MHz`) crosses via a `2048×128b` async BRAM FIFO into `100.000 MHz` IOPLL fabric (`axis_packetizer` + AXI DMA S2MM). Post-route timing closes cleanly (`WNS +2.385 ns` no-mixer / `+2.250 ns` 2.4 GHz Fine Mixer; `1.56%` LUT, `0%` DSP) with **`report_cdc`: 11+2 Safe, 0 Unsafe/Unknown** — see [docs/reports/ROUTED_TIMING_AND_CDC_SUMMARY.md](docs/reports/ROUTED_TIMING_AND_CDC_SUMMARY.md).
- **On-Board Step 1–2 Baseline (50 Ω Termination)**: Single-shot `16 KiB` (`8,192 × int16`, `26.67 μs`) DMA S2MM capture on ADC-D measures **Noise RMS `7.5125 codes (-72.79 dBFS)`**, **DC `-2.3071 codes (-83.05 dBFS)`**, and a flat broadband `8,192`-point Hann FFT (`37.5 kHz/bin`) with no dominant narrowband spur.

<table>
  <tr>
    <td><img src="docs/figures/step2_time_domain_cropped.png" alt="Step 2 Time Domain"/></td>
    <td><img src="docs/figures/step2_fft_spectrum_cropped.png" alt="Step 2 FFT Spectrum"/></td>
  </tr>
</table>

- **Target Stage-6 Autonomous Migration ([ADR-004](docs/architecture/ADR_004_STAGE6_FINAL_RECEIVER_AND_RFSOC_DEPLOYMENT.md))**: Pending Step 3 (known CW injection via SMA + attenuator & 2.4 GHz I/Q unpacking), followed by `R1 -> R5` deployment (`R1` A2 replay parity -> `R2` portable frontend -> `R3` PL 32k FFT + Header/CPO + payload delay -> `R4` RFDC shell bridging `307.2 MS/s -> 30.72 MS/s` canonical IQ -> `R5` sustained live RF).

---

## 5. Repository Layout

```text
folded-cifg-lstm-fpga-rtl/
├── README.md
├── rtl/
│   ├── nn_demodulator_ip/      # Frozen A2 V8-COMB: 12 core .sv + NN_DEMODULATOR.sv + a2f_paths.svh + 18 .mem ROMs
│   ├── zedboard_frontend/      # P36 CFO NCO, 257-tap SRRC, Causal AGC, D48 Builder, F8 Quantizer, 4 CRC32 monitors
│   └── rfsoc_capture/          # Zero-latency backpressure-safe axis_packetizer.sv
├── tb/                         # Self-checking SystemVerilog testbenches (A2 AXI/core, NCO, Stage-5 chain, packetizer)
├── scripts/                    # PYNQ replay runners, independent 607-check Stage-5 verifier, RFSoC capture analyzer
└── docs/
    ├── figures/                # Dual-theme (light/ & dark) architectural blueprints and measured hardware plots
    ├── architecture/           # ADR-004 migration contract, A2 fixed-point spec, Stage 1-6 verification summary
    └── reports/                # Routed Vivado utilization/power reports & timing/CDC sign-off table
```

---

## 6. Related Publication & Companion Repository

- **Companion Embedded Edge Benchmark**: [`LeoLiu913/jetson-orin-nano-qpsk-lstm-demod`](https://github.com/LeoLiu913/jetson-orin-nano-qpsk-lstm-demod) — Evaluates the frozen `H=32` QPSK LSTM receiver on NVIDIA Jetson Orin Nano (15W) across `CPU`, `CUDA`, and `TensorRT` execution providers, demonstrating why single-stream (`B=1`) recurrent latency (`0.912 ms` vs. `0.2656 ms` frame budget at `1.92 Msym/s`) motivates a dedicated cycle-overlapped FPGA RTL datapath.

This FPGA RTL architecture extends the end-to-end neural QPSK demodulation framework published in:

> G.-L. Liu, C.-Y. Shih, and C. Y. Lin, "End-to-End Deep Learning Quadrature Phase Shift Keying Demodulation with Channel and Receiver Impairments," *Advances in Space Research*, vol. 78, no. 4, pp. 3655–3672, 2026.  
> DOI: [https://doi.org/10.1016/j.asr.2026.05.094](https://doi.org/10.1016/j.asr.2026.05.094) · ScienceDirect: [https://www.sciencedirect.com/science/article/pii/S0273117726007659](https://www.sciencedirect.com/science/article/pii/S0273117726007659)

```bibtex
@article{liu2026qpsk_lstm_demod,
  author  = {Liu, G.-L. and Shih, C.-Y. and Lin, C. Y.},
  title   = {End-to-End Deep Learning Quadrature Phase Shift Keying Demodulation with Channel and Receiver Impairments},
  journal = {Advances in Space Research},
  volume  = {78},
  number  = {4},
  pages   = {3655--3672},
  year    = {2026},
  doi     = {10.1016/j.asr.2026.05.094},
  url     = {https://www.sciencedirect.com/science/article/pii/S0273117726007659}
}
```
