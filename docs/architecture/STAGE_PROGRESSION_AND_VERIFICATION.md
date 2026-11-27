# Incremental Verification Progression (Stage 1–6) & ZedBoard Closure Summary

## 1. Stage 1–6 Incremental Board Qualification (XC7Z020, 100 MHz)

| Stage | Added PL Hardware Modules | Input Test Format & Source | ZedBoard Board Verification (Gate A) | Routed Resources (100 MHz) |
| --- | --- | --- | --- | --- |
| **Stage 1** | Frozen A2 `NN_DEMODULATOR` + DMA | Pre-quantized D48/F8 vectors (`s12/F8` in 16b container) | `0/510` & `0/1,530` dec; ABI & sticky flags PASS | 138/220 DSP (62.7%), WNS `+0.220 ns` |
| **Stage 2** | `+ d48_window_builder, s12_f8_quantizer` | Post-AGC model-rate IQ (`7.68 MS/s`; Q16 replay / Q25 in S3–5) | `0/1,530` dec; 1 CRC32 (F8) `SW == RTL == BOARD` | 138/220 DSP, WNS `+0.074 ns` |
| **Stage 3** | `+ causal_agc` (`Q28 -> Q25`, 19 DSP) | Post-SRRC decimated IQ (`7.68 MS/s`, `s32/Q28`) | `0/1,530` dec; 2 CRC32 (AGC, F8) exact | 157/220 DSP (71.4%), WNS `+0.093 ns` |
| **Stage 4** | `+ phase0_decimator, srrc_ovsr32_q16` | CFO-corrected raw IQ (`30.72 MS/s`, `s16` + 256 tail flush) | `0/1,530` dec; 3 CRC32 (SRRC, AGC, F8) exact | 187/220 DSP (85.0%), WNS `+0.003 ns` |
| **Stage 5** | `+ cfo_corrector_nco (P36), flush_ins` | Uncorrected raw IQ (`30.72 MS/s`, `s12`) + Host P36 cmd | `0/1,530` dec; 4 CRC32 (NCO..F8), **607 verifier checks** | 21,759 LUT (40.9%), 31,910 FF (30.0%), 34 BRAM (24.3%), **193/220 DSP (87.7%)**, WNS `+0.033 ns` |
| **Stage 6** | Host SW Autonomous Sync + Stage-1 Overlay | 21-point (`-5..+15 dB`) autonomous D48/F8 jobs | **5,339,700 decisions (35 jobs), 0 mismatches, ΔSER = 0** | Track A: 21/21 pts (4.11M dec); Track B: strict sync floor `+3 dB` (1.23M valid dec, 0 mismatch) |

## 2. Stage 5 (Commanded Replay) vs Stage 6 (Autonomous Receiver)

- **Stage 5** verifies the full portable datapath under DDR replay with host-supplied P36 CFO commands and fixed 510-vector framing (`start = 324`).
- **Stage 6** adds closed-loop autonomous synchronization:
  1. Uncorrected observation branch: `257-tap Q16 SRRC -> /4 -> (x)^4 -> N = 32,768 FFT` (`T_obs = 4.2667 ms`, quality gate `>= 14.237 dB`, 2-confirmation within `20 Hz`).
  2. Post-SRRC Header / CPO correlator (`L = 64` symbols = 512 samples, `T = 0.50`, `W = 8`) outputting `theta_hat` and dynamic `d48_origin = header + 784`.
  3. Payload Delay Buffer + CPO phase rotator `exp(-j * theta_hat)`.

## 3. Why ZedBoard Scope Closed & Migrated to RFSoC 4x2

1. **Measured PS CFO Bottleneck (BOARD)**: On ZedBoard ARM Cortex-A9 (`taskset -c 0`, GCC 8.2.0 `-O3 -mcpu=cortex-a9 -mfpu=neon`), the bit-exact `N = 32,768` CFO observation kernel measures **`p50 = 72.817 ms`** (`T_SRRC 30.434 ms` + `T_CFO 42.381 ms` + `T_POLICY 0.004 ms`; `p99 = 73.660 ms`), which is **`17.1x` slower** than the `4.2667 ms` real-time budget (`13.36 obs/s` vs `234.375 obs/s` required; `5,527` lost observations in ~25 s).
2. **Tight XC7Z020 PL Headroom**: Only **27 / 220 DSP48E1** remain free after Stage 5 (`WNS = +0.033 ns`). An all-PL ZedBoard 32k FFT + CPO receiver was never attempted (`NOT TESTED`).
3. **RFSoC 4x2 (`XCZU48DR`) Target**: Provides `4,272 DSP` (`19.4x` XC7Z020) and integrated `4.9152 GS/s` RF-ADC + DDC for the ADR-004 `R1 -> R5` autonomous receiver migration.
