# Post-Route Timing, Utilization, Power & Static CDC Summary

| Design / Platform | Vivado | Clocks | LUT | FF | BRAM | DSP | WNS / WHS | Est. Power | Static CDC / DRC |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| **ZedBoard Stage-5 Replay** (`XC7Z020`) | 2019.2 | `100.0 MHz` single domain | 21,759 (40.9%) | 31,910 (30.0%) | 34.0 / 140 (24.3%) | **193 / 220 (87.7%)** | **`+0.033 ns` / `+0.007 ns`** (`0` failing, 4/4 trials `+0.032..+0.033 ns`) | 2.386 W (`2.218 W` dyn, `0.168 W` static) | `0` DRC errors |
| **RFSoC 4x2 No-Mixer Capture** (`XCZU48DR`) | 2024.1 | `38.400 MHz` RFADC + `100.000 MHz` IOPLL | 6,651 (1.56%) | 7,289 (0.86%) | 10.0 / 1,080 (0.93%) | 0 / 4,272 (0.00%) | **`+2.385 ns` / `+0.018 ns`** (`0` failing) | 2.684 W (`Tj = 26.7 °C`) | `report_cdc`: **11+2 Safe, 0 Unsafe/Unknown, 0 No ASYNC_REG** |
| **RFSoC 4x2 2.4 GHz Fine Mixer** (`XCZU48DR`) | 2024.1 | `38.400 MHz` RFADC + `100.000 MHz` IOPLL | 6,653 (1.56%) | 7,289 (0.86%) | 10.0 / 1,080 (0.93%) | 0 / 4,272 (0.00%) | **`+2.250 ns` / `+0.020 ns`** (`0` failing) | 2.768 W (`Tj = 26.8 °C`, `+0.083 W` RFADC dyn) | Same CDC topology (`axis_data_fifo_0` 2048×128b) |
