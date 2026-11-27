# ADR-004: Stage-6 Final Autonomous Receiver and RFSoC 4x2 Deployment Contract

**Status:** Accepted
**Date:** 2026-08-22
**Accepted:** 2026-08-22
**Depends on:** ADR-001, ADR-002, ADR-003

---

## 0. Status, scope, and what this ADR does not do

ADR-004 freezes the architecture that exists **after** Stage-6 software closure and **after**
ZedBoard validation closure. It is the first ADR written from a position where the complete
autonomous receiver algorithm is closed and real ZedBoard hardware evidence exists at the
frozen neural feature boundary.

**This ADR decides:**

* the frozen Stage-6 autonomous receiver algorithm contract;
* the frozen deployment neural target;
* the normative platform roles (Stage-6 software / ZedBoard / RFSoC 4x2);
* the RFSoC deployment and migration contract;
* which earlier ADR-001 / ADR-003 statements are superseded, and which remain.

**This ADR does NOT:**

* modify ADR-001, ADR-002, ADR-003, `ARCHITECTURE.md` or `AGENTS.md` (§27 integrity proof);
* create, modify or qualify any RTL, IP, bitstream or HWH;
* claim any RFSoC hardware, RFDC, hardware-FFT or live-RF result;
* freeze RFSoC micro-architecture, register maps, FFT fixed-point, buffer depth, clocking
  or PS/PL micro-partition;
* reopen or change the frozen Stage-6 algorithm.

**Accepted architecture does not mean every implementation item is qualified.** Labels used
throughout:

| label | meaning |
|---|---|
| **ARCHITECTURAL CONTRACT** | binding structural/semantic decision |
| **FROZEN ALGORITHM CONTRACT** | binding numerical/behavioural decision; may not change without a new ADR |
| **QUALIFIED EXISTING HARDWARE** | real board evidence exists |
| **IMPLEMENTATION OPEN** | decided in principle, not yet built or measured |
| **PLANNED DEPLOYMENT** | future target; **not evidence** |

Evidence classes are used strictly and are never promoted: **SOFTWARE**, **SIMULATION**,
**IMPLEMENTATION**, **BOARD**, **NONE / PLANNED**.

---

## 1. Context

ADR-001 established the V0 baseline, the `D=48` feature geometry, stateful-LSTM semantics
and the real-time II contract. ADR-002 established the portable-IP boundary and the Vivado
BD architecture across ZedBoard + AD9361 and RFSoC4x2. ADR-003 established the live OVSR32
portable receiver frontend contract — CFO responsibility, pre-SRRC correction location,
estimator/corrector separation, NCO phase continuity, validity gating, the SRRC/AGC/D48
golden references, and the system-reset vs neural-FRAME_START state split — while explicitly
leaving the CFO **estimator candidate** unfrozen and the **live frame origin** unresolved.

Since ADR-003 the project has closed both of those open items in software, hardened the CFO
observation length, and obtained real ZedBoard evidence:

* the complete autonomous Stage-6 receiver algorithm was closed in software;
* the CFO observation length was hardened from the ADR-003 experimental N = 16,384 to
  **N = 32,768** with a requalified validity threshold, moving the strict autonomous
  synchronization floor from +5 dB to **+3 dB**;
* the live frame origin was resolved as **`D48_START = detected_header_origin + 784`**;
* a PS-side CFO observation partition was implemented and **measured on the real ZedBoard
  and rejected** for sustained real-time operation;
* the frozen A2 was qualified on the real ZedBoard against the software reference over
  **5,339,700 decisions with 0 mismatches**;
* the ZedBoard validation scope was formally closed.

ADR-004 records the architecture that results, and the decision to complete the remaining
integration on RFSoC 4x2 rather than on ZedBoard.

---

## 2. Evidence basis

| Evidence | Class | What it establishes |
|---|---|---|
| `STAGE6_COMPLETE_RECEIVER_SOFTWARE_CLOSURE.md` | **SOFTWARE** | complete autonomous receiver algorithm closed (at the historical N = 16,384 configuration) |
| `STAGE6_LOW_ESN0_CFO_ACQUISITION_HARDENING.md` | **SOFTWARE** | **authoritative** final CFO configuration N = 32,768, threshold 14.23708 dB, floor +3 dB |
| `STAGE6_ZEDBOARD_PS_CFO_OBSERVATION_FEASIBILITY.md` | **BOARD** | the tested ZedBoard PS CFO partition is not real-time feasible |
| `ZEDBOARD_STAGE6_A2_21POINT_REPLAY_RESULTS.md` | **BOARD** | frozen A2 hardware equivalence, 5,339,700 decisions, 0 mismatches |
| `ZEDBOARD_STAGE6_FINAL_CLOSURE.md` | consolidation | ZedBoard scope closed; RFSoC 4x2 transition |
| `ZEDBOARD_STAGE1…STAGE5_*_RESULTS.md` | **BOARD** | Gate A replay qualification of A2, D48/F8, AGC, SRRC + /4, and the pre-SRRC P36 CFO corrector |
| RFSoC 4x2 | **NONE / PLANNED** | **no Stage-6 receiver hardware qualification evidence exists on RFSoC 4x2 yet** |

Every numeric constant in this ADR was re-verified against the accepted Stage-6 source and
artifacts at the time of writing, not copied from an earlier document.

---

## 3. Decision index

| § | Decision | Freeze class |
|---|---|---|
| 5 | Stage-6 software is the algorithmic golden reference | **ARCHITECTURAL CONTRACT** |
| 6 | Final deployment neural target = frozen A2 H20 stateful CIFG + LayerNorm | **FROZEN ALGORITHM CONTRACT** |
| 7 | Complete Stage-6 autonomous receiver chain frozen | **FROZEN ALGORITHM CONTRACT** |
| 8 | CFO N = 32,768 hardening supersedes the ADR-003 experimental N = 16,384 candidate | **FROZEN ALGORITHM CONTRACT** |
| 8.4 | CFO *implementation* (FFT IP, widths, scaling, partition) explicitly **not** frozen | **IMPLEMENTATION OPEN** |
| 9 | Header / CPO parameters and complex-correlation semantics frozen | **FROZEN ALGORITHM CONTRACT** |
| 10 | Header/CPO causal geometry (+579 / +784 / 205 samples) frozen | **FROZEN ALGORITHM CONTRACT** |
| 11 | `D48_START = header_origin + 784`, stride 8, 24-sample window | **FROZEN ALGORITHM CONTRACT** |
| 11.2 | `HEADER_ORIGIN_VALID` ≠ `FEATURE_FRAME_START` | **ARCHITECTURAL CONTRACT** |
| 12 | Payload-delay mechanism required; depth **not** frozen | **ARCHITECTURAL CONTRACT** / **IMPLEMENTATION OPEN** |
| 13 | Autonomous state order `CFO_ACQUIRE → CFO_LOCKED → HEADER/CPO/D48_ORIGIN → SYNC` | **ARCHITECTURAL CONTRACT** |
| 14 | ZedBoard role = FPGA validation platform, scope **closed** | **ARCHITECTURAL CONTRACT** |
| 14 | RFSoC 4x2 role = primary and final deployment target | **PLANNED DEPLOYMENT** |
| 15 | ADR-002 portable boundary preserved and extended, not replaced | **ARCHITECTURAL CONTRACT** |
| 16 | RFSoC digital replay path is mandatory | **ARCHITECTURAL CONTRACT** |
| 17 | RFDC integration follows replay qualification | **ARCHITECTURAL CONTRACT** |
| 19 | Exact RFSoC PS/PL micro-partition remains implementation work | **IMPLEMENTATION OPEN** |
| 21 | Hardware evidence may not be inferred from architecture decisions | **ARCHITECTURAL CONTRACT** |

---

## 4. Historical compatibility and supersession

**ADR-001, ADR-002 and ADR-003 are not rewritten and remain valid historical decisions.**
This section states precisely which of their statements ADR-004 supersedes *for current
Stage-6 deployment work*, and which remain binding.

### 4.1 ADR-001 / older `ARCHITECTURE.md` product target — SUPERSEDED for deployment

ADR-001 names **V0-P = H32 full stateful LSTM** as the product target and **V0-R = H20 full
LSTM, `w16a16_c4`** as the compatibility reference.

**For current Stage-6 deployment work, the frozen deployment neural target is the A2
(H20 stateful CIFG + LayerNorm, D48, existing accepted fixed-point / model ABI), and this
supersedes the earlier H32 V0-P product-target direction.**

This is a change of deployment target, not a retraction. **V0-R and V0-P historical evidence
is not erased**: the recurrence ablations, the II analysis, the compatibility-anchor
reasoning and every measurement recorded in ADR-001 remain valid records of what was
measured. Should an H32-class target be revived, ADR-001 remains its starting point and a
new ADR would be required.

### 4.2 ADR-003 §9 estimator candidate — RESOLVED, not wrong

ADR-003 §9 recorded the estimator candidate (`N = 16,384`, 16,384-point 1× FFT, post-MF
tap, `T_obs = 2.133 ms`) and explicitly labelled the tap, `N`, FFT size, oversampling,
cadence, quality threshold and acquisition algorithm as **"Experimental / Unresolved —
must NOT be frozen by this ADR."**

**ADR-003 was correct to leave those open.** Stage-6 qualification subsequently resolved
them. ADR-004 supersedes the experimental configuration with the final software-qualified
one:

| quantity | ADR-003 experimental | **ADR-004 frozen** |
|---|---|---|
| observation length `N_post` | 16,384 | **32,768** |
| observation duration `T_obs` | 2.133333 ms | **4.266666 ms** |
| quality threshold | not frozen | **14.23708 dB** |
| acquisition | not frozen | **two-confirmation** |
| consistency criterion | not frozen | **20 Hz** |
| strict autonomous floor | not established | **+3 dB** |

Values from the two configurations are **never merged**. Documents predating the hardening —
including `STAGE6_COMPLETE_RECEIVER_SOFTWARE_CLOSURE.md`, which records N = 16,384 and a
+5 dB floor — remain valid historical evidence for what they measured.

### 4.3 ADR-003 §16 live frame origin — RESOLVED

ADR-003 §16 left the live frame origin unresolved with a semantic freeze only. It is now
resolved: **`D48_START = detected_header_origin + 784` model samples** (§11).

### 4.4 ADR-003 decisions that REMAIN BINDING

The following ADR-003 decisions are **preserved unchanged** and are re-affirmed by ADR-004:

* **CFO is a frontend responsibility, not an NN responsibility** (ADR-003 §3);
* **CFO correction is applied pre-SRRC** (§4);
* **estimator and corrector are separate blocks**; their filtering may differ (§5);
* **continuous-phase NCO**: an accepted update changes the **increment only** and never
  re-zeros phase (§6);
* **an invalid/rejected update holds the previous accepted command** (§7);
* **neural FRAME_START does not reset NCO phase, NCO increment, SRRC delay line,
  decimation phase or AGC running power** (§15);
* **SYSTEM RESET and neural FRAME_START are distinct events with distinct state
  ownership** (§15);
* the OVSR32 SRRC golden reference (§10), continuous SRRC/decimator state (§11), AGC
  ownership and continuous state (§12), the D48 geometry contract (§13) and the A2 s12/F8
  feature boundary (§14).

### 4.5 ADR-002 — PRESERVED IN FULL

ADR-002 remains **authoritative** for the portable-system boundary. ADR-004 **extends** the
portable receiver definition with the now-frozen Stage-6 autonomous synchronization
architecture; it does **not** replace ADR-002. See §15.

---

## 5. Decision — Stage-6 software is the algorithmic golden reference

**ARCHITECTURAL CONTRACT.**

The accepted Stage-6 software receiver is the **algorithmic golden reference**. It defines
the accepted algorithm behaviour against which every hardware implementation is qualified.

Any hardware implementation — ZedBoard, RFSoC 4x2 or future — is correct only insofar as it
reproduces the software reference's decisions on the same input, to the tolerance stated in
its own qualification. Hardware may not redefine the algorithm.

---

## 6. Decision — frozen deployment neural target

**FROZEN ALGORITHM CONTRACT.**

| property | value |
|---|---|
| model | **A2** |
| hidden size | **H20** |
| recurrent architecture | **stateful CIFG** (`i, g, o`; `f = 1 − i`) |
| normalization | **LayerNorm** |
| input | **D48** (3 symbols × 8 complex samples × 2 real components) |
| output | FC4 → argmax → QPSK class 0…3 |
| parameters | 4,264 |
| arithmetic ABI | `A2-CIFG-H20-D48-W12A12C16-ARITH-v1` |
| model-image ABI | `A2-CIFG-H20-D48-W12A12C16-IMG-v1` |
| model ABI id (read back from PL) | **`0xA2C12001`** |

**Recurrent state semantics (binding):**

* hidden/cell state **persists across vectors within a frame**;
* `FEATURE_FRAME_START` **reloads `h/c` to the frozen initial state** per the accepted
  contract;
* **`h/c` are never reset per vector.**

**Hardware equivalence evidence — BOARD:** across the final 21-point Stage-6 A2 hardware
replay qualification, **5,339,700 ZedBoard decisions** were compared against the
corresponding software A2 decisions and **0 mismatches** were observed; **21/21** Track-A
Es/N0 points passed, and **all valid Track-B autonomous decisions were identical**.

> This establishes **A2 hardware inference equivalence**. It does **not** establish a
> complete autonomous ZedBoard receiver (§14.2).

---

## 7. Decision — frozen Stage-6 autonomous receiver chain

**FROZEN ALGORITHM CONTRACT.** Canonical logical receiver, verified block-by-block against
the accepted Stage-6 source:

```text
raw complex IQ  (30.72 MS/s, signed complex baseband)
   |
   +--> UNCORRECTED CFO OBSERVATION BRANCH
   |        -> observation filtering / phase-0 decimation by 4
   |        -> fourth-power operation
   |        -> N = 32768 spectral estimator
   |        -> bounded peak search / parabolic interpolation / quality metric
   |        -> validity decision (threshold)
   |        -> two-confirmation / 20-Hz consistency
   |        -> accepted P36 CFO command  ------------------+
   |                                                       |
   +--> MAIN PATH                                          |
            phase-continuous pre-SRRC CFO NCO / corrector <+
         -> main 257-tap Q16 SRRC
         -> phase-0 decimation by 4
         -> 7.68 MS/s, 8 samples/symbol model-rate stream
         -> header-origin / CPO subsystem (post-CFO-lock)
         -> payload-delay alignment
         -> negative CPO rotation,  y = x · exp(−j·theta_hat)
         -> causal AGC
         -> D48 window builder
         -> F8 / s12 feature quantizer
         -> frozen A2 H20 stateful CIFG + LayerNorm
         -> QPSK decision
```

No block appears here that is not present in the frozen software receiver. The observation
branch and the main path are **separate**: the observation branch consumes the
**uncorrected** stream, which is what makes the estimate causally independent of the
correction it produces.

---

## 8. Decision — final CFO contract

### 8.1 Frozen observation and validity semantics — FROZEN ALGORITHM CONTRACT

| quantity | frozen value |
|---|---|
| observation length `N_post` | **32,768** complex samples at 7.68 MS/s |
| observation duration `T_obs = 32768 / 7.68e6` | **4.266666… ms** |
| corresponding raw samples (accepted /4 geometry) | **131,072** raw complex samples |
| validity threshold | **14.23708 dB** |
| acquisition rule | **two** valid, mutually consistent observations |
| consistency criterion | **20 Hz** |
| command representation | **P36** phase-increment code, `Fs = 30.72 MS/s` |

### 8.2 Frozen behavioural rules — FROZEN ALGORITHM CONTRACT

* the estimator branch observes **uncorrected** signal information;
* **an observation cannot causally correct itself** — the command derived from an
  observation block is applied only from a later block;
* **post-lock CFO estimation and tracking continue**; acquisition is not a one-shot event;
* an **invalid observation holds the current accepted NCO increment** (ADR-003 §7);
* **NCO phase remains continuous**; only the frequency/increment is updated (ADR-003 §6);
* CFO correction is applied **pre-SRRC** (ADR-003 §4).

### 8.3 Frozen autonomous qualification floor — FROZEN ALGORITHM CONTRACT

* **+3 dB Es/N0 is the final strict synchronized floor**, under the accepted
  16/16-held-out-trajectory point-validity rule.
* **+2 dB is PARTIAL** (12/16 trajectories) in held-out qualification and is **not** a valid
  strict full point.
* **UNSYNC semantics shall not be weakened merely to produce decisions.** A receiver that
  cannot establish valid CFO, header origin and CPO shall remain UNSYNC and emit no
  synchronized decisions.

### 8.4 NOT frozen by this ADR — IMPLEMENTATION OPEN

The following are deliberately **left open** and shall be decided by RFSoC implementation
and measurement (§17 R3):

* FFT IP selection and configuration;
* FFT fixed-point width and **scaling schedule**;
* exact PL FFT architecture;
* exact observation FIR hardware architecture;
* exact BRAM organization;
* exact clock frequency;
* exact DSP parallelism;
* exact PS/PL split of estimator sub-functions.

### 8.5 The ZedBoard PS partition result, and its exact scope — BOARD

The tested ZedBoard Cortex-A9 **PS Option-A** implementation is **rejected for sustained
real-time operation**:

| quantity | measured |
|---|---:|
| `T_TOTAL` p50 (C/NEON, `taskset -c 0`) | **72.817 ms** |
| required observation period | **4.2667 ms** |
| measured sustained rate | **13.36 observations/s** |
| required rate | **234.375 observations/s** |

The optimized C/NEON implementation was **numerically equivalent to the accepted software
reference**, so this is a **throughput / architecture-partition** result, not an
algorithm-correctness failure.

> **This rejects that specific ZedBoard PS partition. It does NOT prove that every
> implementation of the estimator is impossible.** A complete dedicated all-PL ZedBoard CFO
> path was never implemented, simulated, synthesized or qualified; its status is
> **NOT TESTED / NOT QUALIFIED** — neither PASS nor FAIL.

**For RFSoC:** the final system **shall** provide a sustained real-time implementation of
the frozen CFO estimator contract. The legacy ZedBoard Cortex-A9 Option-A path **shall not**
be treated as the deployment architecture. The RFSoC implementation may use PL or a
separately qualified hybrid partition. A hardware FFT such as **AMD/Xilinx FFT IP is a
preferred candidate, not pre-qualified evidence**. **No RFSoC FFT currently exists.**

---

## 9. Decision — final header / CPO contract

**FROZEN ALGORITHM CONTRACT.** Verified against the accepted Stage-6 source.

| property | frozen value |
|---|---|
| detection gating | physical header-origin detection **after CFO lock** |
| waveform configuration used for qualification | `modcod = 1`, `short_frame = True`, `pilots = False` |
| complete DVB-S2 PL header | **90 symbols** |
| CPO correlation span | **first 64 known header symbols** |
| those 64 symbols | **all 26 SOF symbols + the first 38 PLS symbols** |
| correlation length `L` | **64** (512 model samples at 8 SPS) |
| detector threshold `T` | **0.50** |
| local peak confirmation window `W` | **8** |
| holdoff | **256** |
| CPO estimates per frame | **one** |
| applied correction | **negative** phase rotation, `y = x · exp(−j·theta_hat)` |

### 9.1 Complex-correlation semantics — binding distinction

The header correlator produces a **complex** correlation `C`. Its two parts have different
roles and must not be conflated:

* **`|C|`** (normalized magnitude metric) = **header-likeness / detection strength**. It is
  what the threshold `T = 0.50` tests.
* **`angle(C)`** = the **CPO estimate**.

**`W = 8` does not compute CPO.** It is a local peak-confirmation window: after the metric
first crosses `T`, the detector searches `W` further lags and selects the local maximum.
**The angle at the selected complex peak provides the CPO.**

### 9.2 Configuration dependence — recorded, not hidden

The 26 SOF symbols are configuration-independent; the additional 38 PLS symbols are
**deterministic only given the MODCOD / frame-type / pilot configuration**. The current
64-symbol CPO/header template is qualified **only** for the frozen configuration used
throughout this ADR: `modcod = 1, short_frame = True, pilots = False`.

**SOF-only (L = 26) header detection has NOT been qualified as part of the frozen Stage-6
receiver and is not an accepted fallback.** If a future deployment varies MODCOD, frame
type, or pilot configuration, template handling must become configuration-aware, or a
different detection strategy must be separately qualified. ADR-004 does **not** freeze that
future multi-configuration implementation, and the frozen L = 64 Stage-6 contract (§9) is
unchanged.

---

## 10. Decision — header / CPO causal geometry

**FROZEN ALGORITHM CONTRACT.** In model samples relative to the detected header origin:

```text
last required header/CPO declaration point = header_origin + 579
first D48 start                            = header_origin + 784
pure data-availability credit  784 − 579   = 205 model samples
                                           = 820 raw samples
                                           ≈ 26.69 microseconds
```

> **This is algorithmic sample-availability margin only.** It is **not** a claim that any
> software or PS implementation completes the header/CPO computation within 26.69 µs.

Consequently, **the implementation requires a payload-delay mechanism** whenever the
CPO/header control decision arrives after the un-delayed payload sample would have passed
the CPO rotator (§12).

---

## 11. Decision — D48 / frame-origin contract

### 11.1 Frozen geometry — FROZEN ALGORITHM CONTRACT

| property | frozen value |
|---|---|
| `D48_START` | **detected_header_origin + 784** model samples |
| D48 stride | **8** model samples (1 symbol) |
| D48 window | **24 complex samples** = 3 symbols × 8 samples/symbol |
| feature vector | **48 real interleaved I/Q features** |
| vectors per neural frame | **510** |

**The historical `+324` constant shall not be revived as the live origin.** `+324` is the
**frame-relative golden index of a different coordinate system** (a 32-guard-symbol frame,
`B + 33·8`), not a live absolute-stream origin. It may be cited only as that historical
coordinate system.

### 11.2 `HEADER_ORIGIN_VALID` is not `FEATURE_FRAME_START` — ARCHITECTURAL CONTRACT

These are **different events** and must remain distinct in any implementation.

Normative semantics:

1. Receiver synchronization establishes the **physical header origin `H`**
   (`HEADER_ORIGIN_VALID`).
2. The receiver scheduler derives **`D48_START = H + 784`**.
3. When samples `H+784 … H+807` form the first D48 vector and feature 0 of vector 0 is
   emitted, **`feature_axis FRAME_START` is asserted**.
4. `FRAME_START` **resets the A2 recurrent `h/c` state**.

`FRAME_START` **does NOT reset**:

* CFO NCO **phase**;
* CFO NCO **increment**;
* SRRC delay-line state;
* decimation phase;
* AGC continuous running power.

This re-affirms ADR-003 §15 and is unchanged by ADR-004.

---

## 12. Decision — payload-delay buffer contract

**ARCHITECTURAL CONTRACT (need) / IMPLEMENTATION OPEN (depth).**

The **need** for a payload-delay mechanism is frozen. Its **depth is not**.

Canonical location in the main path:

```text
main CFO NCO -> main SRRC /4 -> PAYLOAD DELAY -> CPO rotator -> AGC -> D48/F8 -> A2
```

Binding rules:

* the sample stream **must remain continuous**;
* the receiver **must not** solve CPO/header latency by stopping or stalling the physical
  input stream;
* the buffer sits **after** the decimator, so SRRC state is untouched.

Sizing relation (retained, not frozen as a number):

```text
depth >= ceil(T_total · 7.68e6) − 205 + safety_margin
```

where `T_total` is the relevant control / computation / transport latency **of the
implementation under qualification**, and `205` is the §10 availability credit.

> **No BRAM depth is frozen by ADR-004.** The historical provisional ZedBoard sizing is
> **not** final. Buffer depth is a deployment implementation item **to be measured and
> frozen on RFSoC** (§17 R3/R5).

---

## 13. Decision — autonomous state order

**ARCHITECTURAL CONTRACT.** The high-level synchronization ordering is frozen:

```text
CFO_ACQUIRE  ->  CFO_LOCKED  ->  HEADER / CPO / D48_ORIGIN  ->  SYNC
```

Binding semantics:

* **header/CPO acquisition must not be treated as valid before CFO lock.** A header
  observation made before lock is not merely weak; the correlation is degraded and the
  returned angle is not the carrier phase.
* **neural inference must not be declared synchronized** before the required origin/CPO
  information is valid;
* **UNSYNC must remain an explicit receiver state**, and invalid decisions must be gated.

**The exact RTL encoding of the state machine is not frozen** — only the semantic ordering.

**Loss-of-sync / reacquisition beyond the already-qualified initial acquisition policy
remains an implementation and qualification item.** No completed hardware reacquisition
policy exists, and none is invented here.

---

## 14. Decision — platform roles

**ARCHITECTURAL CONTRACT.** These roles are an architectural decision, not a
project-management note.

### 14.1 Stage-6 software — ALGORITHMIC GOLDEN REFERENCE

Defines accepted algorithm behaviour; used to qualify all hardware. See §5.

### 14.2 ZedBoard — FPGA VALIDATION PLATFORM, SCOPE CLOSED

ZedBoard remains the source of **historical real-board evidence** (**BOARD**) for:

frontend replay stages · fixed-point contracts · the pre-SRRC P36 CFO corrector ·
SRRC + phase-0 /4 · causal AGC · D48/F8 · the frozen A2 · the 510-vector recurrent frame
contract · software-to-hardware decision equivalence.

**ZedBoard is no longer the primary target for complete Stage-6 integration.**

> **ZedBoard is not described as failed and is not fundamentally incapable.** The tested PS
> CFO partition was rejected on measured throughput grounds (§8.5); an all-PL ZedBoard CFO
> path was never attempted and carries no verdict. The scope was **completed and closed**
> because the project's final deployment target is RFSoC 4x2 and the remaining integration
> would otherwise have to be built twice.

**Explicitly NOT qualified on ZedBoard:** complete autonomous single-design Stage-6
integration; sustained complete-receiver real-time operation; payload-delay buffer
implementation; live AD9361 Stage-6 receiver; loss-of-sync / reacquisition hardware policy;
live-RF qualification.

### 14.3 RFSoC 4x2 — PRIMARY HARDWARE DEVELOPMENT PLATFORM AND FINAL DEPLOYMENT TARGET

**PLANNED DEPLOYMENT.** The complete remaining integration shall be performed on RFSoC 4x2:
complete autonomous Stage-6 real-time integration; hardware CFO estimation; hardware FFT;
complete synchronization/control; RF Data Converter integration; sustained-throughput
qualification; live-RF qualification.

**No Stage-6 receiver hardware qualification evidence exists on RFSoC 4x2 yet.** RFSoC 4x2
platform bring-up has occurred outside this Stage-6 receiver qualification scope; that
bring-up is not Stage-6 receiver hardware evidence and is not characterized further by this
ADR.

---

## 15. Decision — portable boundaries preserved and extended

**ARCHITECTURAL CONTRACT.** ADR-002 remains authoritative. The portable chain is preserved
verbatim:

```text
Platform-specific shell
   -> platform_iq_axis
   -> source select / replay
   -> portable receiver / frontend
   -> feature_axis
   -> portable neural demodulator
   -> decision_axis
   -> platform output / PS
```

**The portable receiver shall not depend on whether the IQ source is** ZedBoard + AD9361,
RFSoC RF Data Converter, digital replay, or simulation. The **mandatory replay/bypass path**
of ADR-002 is preserved (§16).

**ADR-004 extends** the portable receiver definition to include the now-frozen Stage-6
autonomous synchronization architecture of §7–§13: the CFO observation branch, validity and
tracking control, header/CPO acquisition, payload-delay alignment, and dynamic D48 origin
scheduling are **portable receiver functions**, not platform-shell functions.

**Model-sensitive processing shall not be collapsed into an RFSoC-specific shell.**

### 15.1 RFSoC platform-shell contract

The RFSoC-specific shell **may own**: RF Data Converter configuration; RFDC native format
extraction; RFDC/DDC configuration required to create canonical complex baseband; native
RFDC clocking; CDC; platform FIFO; overflow/drop accounting; platform-specific AXI/DMA/debug
plumbing; conversion to canonical `platform_iq_axis`.

It **must not** independently redefine model-sensitive receiver arithmetic.

The canonical portable boundary remains **`platform_iq_axis`**, with logical semantics
equivalent to **30.72-MS/s signed complex baseband IQ, before the model-sensitive main
SRRC/decimation chain**, unless a later accepted ADR explicitly changes that boundary after
RFDC qualification.

> **RFDC internal DDC and the model's /4 decimation are not equivalent operations and must
> not silently be treated as such.**

---

## 16. Decision — replay mode is mandatory on RFSoC

**ARCHITECTURAL CONTRACT.**

RFSoC **must** first support:

```text
PS DDR / digital replay -> AXI DMA -> portable hardware path
```

**before** live RFDC input is allowed to become the only source. The architecture **must
preserve the ability to distinguish RF/platform problems from portable-receiver problems**.

**Replay mode shall not be deleted after RFDC bring-up** unless a later ADR explicitly
authorizes it.

---

## 17. Decision — RFSoC migration order

**ARCHITECTURAL CONTRACT** (sequence) / **IMPLEMENTATION OPEN** (details). The qualification
*sequence* is frozen; arbitrary implementation details are not.

### R1 — A2 replay equivalence

Use **exactly the already-qualified frozen replay vectors**. Minimum replay shell:
`PS DDR -> AXI DMA -> portable A2 / feature interface -> decision path -> AXI DMA -> PS`.

**Required result:** `software decisions == ZedBoard decisions == RFSoC decisions`.
**Do not start with the RF Data Converter.**

### R2 — portable RTL migration

Port the already-qualified portable blocks; verify arithmetic and interface parity. **Do not
redesign algorithms merely because the device changed.**

### R3 — complete Stage-6 autonomous frontend integration

Complete the remaining CFO estimator, FFT, header/CPO control, payload delay, dynamic
scheduling and autonomous control on RFSoC.

### R4 — RFDC integration

**Only after replay closure**, connect live RF Data Converter IQ to `platform_iq_axis`.
Retain a replay/bypass mode (§16).

### R5 — final deployment qualification

Measure: sustained throughput; no unbounded backlog; no silent sample loss; autonomous
acquisition; tracking; frame operation; loss-of-sync/reacquisition when implemented;
long-run stability; live-RF operation.

> **Live-RF success shall not substitute for missing digital-replay equivalence.**

---

## 18. Implementation status matrix

Columns: **A** algorithm frozen · **B** existing RTL · **C** ZedBoard board-qualified ·
**D** RFSoC implementation status.

| Block | A — algorithm | B — RTL exists | C — ZedBoard | D — RFSoC |
|---|---|---|---|---|
| P36 CFO NCO / corrector | **frozen** | **yes** | **board-qualified (replay, host-supplied command)** | migration pending |
| Main 257-tap Q16 SRRC | **frozen** | **yes** | **board-qualified (replay)** | migration pending |
| Phase-0 /4 decimator | **frozen** | **yes** | **board-qualified (replay)** | migration pending |
| Causal AGC | **frozen** | **yes** | **board-qualified (replay)** | migration pending |
| D48 window builder | **frozen** | **yes** | **board-qualified (replay)** | migration pending |
| F8 / s12 quantizer | **frozen** | **yes** | **board-qualified (replay)** | migration pending |
| A2 H20 CIFG + LayerNorm | **frozen** | **yes** | **board-qualified — 5,339,700 decisions, 0 mismatches** | migration pending (R1) |
| Decision path / transport | frozen semantics | **yes** | **board-qualified** | migration pending |
| CFO observation estimator | **frozen in software** | **no complete RTL** | **PS candidate measured and REJECTED for sustained real-time**; all-PL **not tested** | **pending (R3)** |
| Fourth-power frontend | **frozen in software** | no | not implemented | pending (R3) |
| N = 32768 FFT | **frozen as algorithm** | **no** | not implemented | **pending (R3); no FFT exists** |
| CFO validity / tracking control | **frozen in software** | no complete RTL | PS candidate only | pending (R3) |
| Header detector | **frozen in software** | no | not implemented | pending (R3) |
| CPO estimator | **frozen in software** | no | not implemented | pending (R3) |
| CPO rotator | frozen numeric candidate | not integrated | not board-qualified | pending (R3) |
| Payload delay buffer | **need frozen; depth NOT frozen** | no | not implemented | pending (R3/R5) |
| D48 dynamic origin scheduler | **frozen (`origin + 784`)** | no dynamic control RTL | static replay only | pending (R3) |
| Complete autonomous state / control | **semantic order frozen** | no | **not completed** | pending (R3) |
| RFDC shell | n/a (platform) | no | n/a | **pending (R4)** |

> The CFO **subsystem** must not be described as having "no RTL": the **P36 corrector exists
> and is board-qualified**. It is the **estimator/observation/control** portion that has no
> qualified RTL.

---

## 19. Decision — PS / PL ownership, deliberately not over-frozen

**ARCHITECTURAL CONTRACT** (principles) / **IMPLEMENTATION OPEN** (assignment).

ADR-004 distinguishes **architectural responsibility** from **current software location**.
It does **not** say "everything not yet RTL shall run on PS", does not freeze the final
RFSoC receiver into PS, and does not freeze unresolved functions into PL without evidence.

Frozen principles:

* **sample-rate / deterministic datapath operations must meet sustained real-time
  requirements**;
* **low-rate orchestration/control may use PS where qualified**;
* **bulk sample transport uses AXI4-Stream / DMA** where appropriate;
* **low-rate command/status uses AXI4-Lite** or an equivalent explicit control interface.

The exact RFSoC PS/PL implementation of still-unqualified estimator/control sub-functions
**remains subject to R3 measurement**.

> The ZedBoard Cortex-A9 CFO Option-A failure is **evidence against reusing that specific
> partition**, not a universal prohibition on PS involvement.

---

## 20. Decision — control / command semantics

**ARCHITECTURAL CONTRACT.**

Estimator/control and the real-time corrector remain **separate** (ADR-003 §5). Control
updates **must be atomic and observable**.

Where commands cross PS/PL or clock-domain boundaries, an explicit transaction contract is
preferred: **command payload · sequence number · commit/valid · acknowledgement/status**.

**Not frozen:** register addresses; a specific software language. Python/PYNQ, C/C++ or
another implementation may be used for orchestration **provided the accepted numerical and
control semantics are preserved**.

---

## 21. Evidence boundary

**ARCHITECTURAL CONTRACT.** Hardware evidence may **not** be inferred from an architecture
decision.

* **BOARD evidence for the Stage-6 receiver currently exists for ZedBoard only.**
* **RFSoC 4x2 currently has PLANNED deployment status for the Stage-6 receiver.** No
  Stage-6 receiver hardware qualification evidence — RTL, synthesis, or board execution —
  was found in the repository at the time of writing. This does not address RFSoC 4x2
  platform bring-up performed outside Stage-6 receiver qualification scope.

The statement *"RFSoC is the final deployment target"* must never be converted into
*"the RFSoC receiver is implemented."*

**The following are explicitly NOT claimed:** a hardware FFT exists; an RFDC receiver works;
full RFSoC Stage-6 RTL exists; live-RF qualification exists.

---

## 22. Open implementation items after ADR-004

The algorithm architecture is frozen; the following **implementation** items remain open:

* RFSoC **R1 replay shell**;
* RFSoC **clock/reset plan**;
* **RFDC-to-`platform_iq_axis` adapter**;
* **CFO observation hardware architecture**;
* **FFT IP / configuration / fixed-point / scaling schedule**;
* **estimator memory / buffering**;
* **exact RFSoC PS/PL partition**;
* **header/CPO runtime implementation**;
* **payload-delay buffer depth**;
* **CPO rotator hardware format**;
* **command/control register map**;
* **CDC structures**;
* **complete autonomous state-machine RTL**;
* **sustained timing / resource closure**;
* **loss-of-sync / reacquisition hardware qualification**;
* **live-RF qualification**.

> These are **implementation questions**. They **must not reopen the frozen Stage-6
> algorithm** merely because implementation work remains.

---

## 23. Consequences

**Positive**

* no duplicated complete ZedBoard **and** RFSoC integration effort;
* the accepted Stage-6 algorithm does not need to be redesigned during migration;
* ZedBoard remains useful as trusted historical board evidence, including a
  5.34-million-decision hardware equivalence anchor for the frozen A2;
* RFSoC development begins from **known digital vectors** with a known-correct expected
  answer, rather than from RF;
* RFDC can be introduced only after portable-path correctness is established, so RF problems
  and receiver problems stay separable;
* platform-specific RF changes remain outside the portable model ABI.

**Costs**

* RFSoC must still implement several blocks that exist only in software today — the CFO
  observation/estimator chain, header/CPO, payload delay, dynamic D48 scheduling and the
  complete autonomous control;
* **hardware FFT and its fixed-point/scaling qualification remain entirely open**;
* buffer sizing, control/command transport and CDC work remain;
* **final sustained real-time and live-RF evidence does not yet exist**;
* the 64-symbol CPO span carries a MODCOD-configuration dependence (§9.2) that a
  multi-MODCOD link would have to resolve.

---

## 24. Required questions

| # | question | answer |
|---:|---|---|
| 1 | Final Stage-6 algorithmic golden reference? | The accepted **Stage-6 software receiver**; it defines the behaviour all hardware is qualified against. |
| 2 | Final neural model? | **A2 — H20 stateful CIFG + LayerNorm, D48**, ARITH ABI `A2-CIFG-H20-D48-W12A12C16-ARITH-v1`, image ABI `…-IMG-v1`, model ABI id `0xA2C12001`, 4,264 parameters. |
| 3 | What receiver chain is frozen? | The §7 chain: uncorrected CFO observation branch → validity/two-confirmation → P36 command → phase-continuous pre-SRRC NCO → 257-tap SRRC → /4 → 8-SPS → header/CPO → payload delay → negative CPO rotation → AGC → D48 → F8 → A2 → QPSK. |
| 4 | Final CFO estimator configuration? | **N_post = 32,768** (131,072 raw), `T_obs` = **4.266666 ms**, threshold **14.23708 dB**, **two-confirmation**, **20 Hz** consistency, **P36** command. |
| 5 | Does post-lock CFO tracking continue? | **Yes.** Acquisition is not one-shot; estimation and tracking continue after lock, and invalid observations hold the previous accepted increment. |
| 6 | Is the observation signal corrected or uncorrected? | **Uncorrected.** The observation branch never sees the NCO output, and an observation cannot causally correct itself. |
| 7 | Where is CFO correction applied? | **Pre-SRRC**, by the phase-continuous P36 NCO/corrector (ADR-003 §4, preserved). |
| 8 | Header/CPO parameters? | DVB-S2 PL header 90 symbols at `modcod=1, short_frame=True, pilots=False`; correlation over the **first 64** symbols (**26 SOF + first 38 PLS**); `T = 0.50`; `W = 8` peak confirmation; holdoff 256; **one** CPO estimate per frame; **negative** rotation. `|C|` = detection strength, `angle(C)` = CPO. |
| 9 | What is `D48_START`? | **`detected_header_origin + 784` model samples**, stride 8, 24-sample window, 48 features, 510 vectors/frame. |
| 10 | What exactly does `FEATURE_FRAME_START` mean? | The instant feature 0 of vector 0 of a frame is emitted on `feature_axis`, after the scheduler has derived `D48_START = H + 784` from a valid header origin `H`. It **communicates** an already-established origin; it does not detect one. |
| 11 | What continuous states are NOT reset by `FEATURE_FRAME_START`? | **CFO NCO phase, CFO NCO increment, SRRC delay line, decimation phase, AGC running power.** Only the A2 recurrent `h/c` are reloaded. |
| 12 | Why is a payload-delay mechanism required? | The header/CPO decision is available only **205 model samples (26.69 µs)** before the first D48 sample is needed, and that credit is **sample availability only** — it does not include control/computation/transport latency. When that latency exceeds the credit, the payload must be delayed rather than the input stream stalled. |
| 13 | Is its final depth frozen? | **No.** Only the sizing relation `depth ≥ ceil(T_total·7.68e6) − 205 + safety` is retained. Depth is measured and frozen on RFSoC. |
| 14 | What did ZedBoard qualify? | **BOARD:** the frozen A2 in PL (5,339,700 decisions, 0 mismatches, 21/21 points), the D48/F8 feature ABI, the 510-vector recurrent frame contract, `FRAME_START` h/c reset, output ordering, and Gate-A replay qualification of D48/F8, AGC, SRRC + /4 and the pre-SRRC P36 CFO corrector. |
| 15 | What did ZedBoard NOT qualify? | Complete autonomous single-design Stage-6 integration; sustained complete-receiver real-time operation; payload-delay buffer implementation; live AD9361 Stage-6 receiver; loss-of-sync/reacquisition hardware policy; live-RF qualification. |
| 16 | Which ZedBoard CFO partition was rejected? | The **PS Option-A** partition: raw IQ → DMA → PS DDR → PS 257-tap Q16 SRRC → phase-0 /4 → N = 32,768 fourth-power estimator → validity/two-confirmation/20-Hz → P36 command. Measured `T_TOTAL` p50 **72.817 ms** vs **4.2667 ms** required; **13.36** vs **234.375** obs/s. |
| 17 | Does that prove full PL CFO is impossible? | **NO.** |
| 18 | ZedBoard's final project role? | **FPGA implementation, fixed-point, frame-contract and A2 hardware-replay validation platform — scope closed.** |
| 19 | RFSoC 4x2's final project role? | **Primary hardware development platform and final complete autonomous real-time receiver deployment target.** |
| 20 | Is RFSoC hardware already qualified? | **NO** — no Stage-6 receiver hardware qualification evidence exists on RFSoC 4x2 yet; platform bring-up outside Stage-6 receiver scope is separate and not addressed here. |
| 21 | What portability contract remains authoritative? | **ADR-002**, preserved in full and extended by §15 with the frozen Stage-6 synchronization architecture. |
| 22 | Is replay mode mandatory on RFSoC? | **YES.** |
| 23 | First RFSoC milestone? | **R1 — A2 replay equivalence**: `software == ZedBoard == RFSoC` decisions on the already-qualified frozen vectors, using the minimum DMA replay shell. **Not** the RF Data Converter. |
| 24 | Which implementation details remain open? | The §22 list: replay shell, clock/reset, RFDC adapter, CFO observation hardware, FFT IP/fixed-point/scaling, estimator memory, PS/PL partition, header/CPO runtime, buffer depth, rotator format, register map, CDC, autonomous state-machine RTL, timing/resource closure, reacquisition, live RF. |

---

## 25. Normative summary

1. **Stage-6 software is the algorithmic golden reference.**
2. **The frozen deployment NN is A2 — H20 stateful CIFG + LayerNorm**, D48 input, existing
   accepted fixed-point / model ABI (`0xA2C12001`).
3. **The complete Stage-6 autonomous receiver architecture is frozen at the
   algorithm/semantic level** — §7 chain, §8 CFO contract (N = 32,768 / 14.23708 dB /
   two-confirmation / 20 Hz), §9 header/CPO contract (L = 64 / T = 0.50 / W = 8 /
   holdoff 256), §10 causal geometry, §11 `D48_START = origin + 784`, §13 state order.
4. **ZedBoard completed and closed its FPGA validation role.**
5. **RFSoC 4x2 is the primary and final deployment platform.**
6. **ADR-002 portable interfaces remain authoritative**, extended but not replaced.
7. **RFSoC development begins with digital replay equivalence, not RFDC.**
8. **Remaining implementation work must preserve the frozen Stage-6 behavior.**
9. **Open implementation details must not silently change the algorithm contract.**
10. **No Stage-6 receiver RFSoC hardware qualification or live-RF result is claimed yet.**

Supersession, precisely: ADR-001's **H32 V0-P deployment direction** is superseded by the
frozen A2 target for current Stage-6 work (historical V0-R/V0-P evidence preserved);
ADR-003 **§9's experimental estimator configuration** is superseded by the N = 32,768
hardening, and **§16's unresolved live frame origin** is resolved by `origin + 784`. **All
other ADR-001 / ADR-002 / ADR-003 decisions remain in force.**

---

# ADR-004 ACCEPTED — STAGE-6 FINAL RECEIVER CONTRACT FROZEN; RFSOC 4x2 IS THE PRIMARY DEPLOYMENT TARGET
