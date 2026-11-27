# A2 H20 CIFG-LSTM Fixed-Point Bit-Width & Rounding Contract (`A2-W12A12C16`)

Model ABI: `0xA2C12001` | Packaged IP: `user.org:user:nn_demodulator:2.0` | Target Clock: `100 MHz` (`II = 104 cycles`, core latency `205 cycles`).

## 1. Datapath Bit-Width Table

| Datapath Node | Format | Bit-True RTL Arithmetic & Saturation Rule | Safety / Rounding Note |
| --- | --- | --- | --- |
| Feature input `x[48]` | `s12 / F8` | Wrapper slices low 12 bits of 16-bit container and verifies sign extension | Quantizer uses ties-away-from-zero round, sat `[-2048, +2047]` |
| Weights `W` / `R` | `s12 / F11`, `s12 / F10` | `10 x (68 x 72b)` ROM banks (`20 RAMB18E1`, 6 weights/word) | Frozen `.mem` images; no runtime weight port |
| MVM accumulators `accW` / `accR` | `s26 / F19`, `s25 / F21` | Direct fixed-width accumulation over 48 `W` cols / 20 `R` cols (`120 DSP48E1`, `PREG=0`) | Serial prefix proof guarantees 0 wrap for frozen weights (must re-prove if retrained) |
| Merged pre-activations `pre[60]` | `s16 / F12` | `rshr(accW, 7) + rshr(accR, 9) + b[60] -> 21b sum -> sat_s16` | Core `rshr`: add half-LSB then arithmetic right shift (ties -> `+inf`) |
| Gates `i, g, o` and coupled `f` | `s12 / F11`, `u12 / F11` | `2 x RAMB36E1` pair-LUT + 6b/5b linear interpolation; `f = 2048 - i` kept unsigned `u12` | Unsigned `u12` preserves exact `+2048` (`1.0`); never cast `f` to signed `s12` |
| Cell `c_t` & Hidden `h_t` | `s16 / F11`, `s12 / F11` | `c = sat(rshr(f*c_prev, 11) + rshr(i*g, 11))`; `h = sat(rshr(o*tanh(c), 11))` (`7 DSP`) | `0` cell/hidden saturations across 48,960-decision qualification |
| LayerNorm statistics | `s12 / F11`, `u30 / F22` | Exact `div20` (3 cyc) -> floor `isqrt(var + 42) >= 1` (16 cyc) -> `udiv` (24 cyc) | `invSigma` in `u22/F12`; centered `h` in `s13/F11` |
| LayerNorm `gamma/beta` & FC4 | `s16 / F12 -> s30 / F23` | `norm s20/F12 -> gamma(s16/F14) + beta(s16/F12)`; 4 FC lanes acc `s30` + bias `s32` (`11 DSP`) | `s33` sum -> `sat_s30`; exact argmax breaks ties to lower class index |

## 2. Three Distinct Rounding Rules Across the Receiver Chain

1. **A2 Core (`rshr`)**: round-half-up (ties toward `+inf`).
2. **`s12_f8_quantizer`**: magnitude round (ties away from `0`), saturated to `[-2048, +2047]`.
3. **`srrc_ovsr32_q16`**: direct arithmetic right shift (`>> 16`, floor truncation).

## 3. Overlapped Execution Schedule (`II = 104 cycles`)

- **Recurrent step (`a2f_recurrent`)**: `102 cycles` (`73` cycles folded `60x68` MVM + `29` cycles serial 20-channel CIFG update).
- **Classifier step (`a2f_ln_fc`)**: `102 cycles` (exact `div20` + `isqrt` + `udiv` + `gamma/beta` + 4-lane FC + exact argmax).
- **Zero-bubble overlap**: `a2f_recurrent(n+1)` overlaps `a2f_ln_fc(n)`, yielding `II = 104 cycles` (`0.961538 Mvec/s` local capacity vs `0.960000 Mvec/s` OVSR32 nominal rate, `+0.16%` margin).
- **Stall-safe AXI4-Stream wrapper (`NN_DEMODULATOR.sv`)**: 4-slot reservation FIFO bridges pulse-only `a2f_core` to backpressurable `M_AXIS_DECISION` (verified against 600-cycle output stalls with `0` mismatches).
