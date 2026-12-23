# Engineering Roadmap: Phase 1 Completion & Submission Signoff

**Submission update, 2026-12-23.** The submitted GDS passed all 10 checks in [Tiny Tapeout's hosted `ttihp27a` precheck](../../tinytapeout/README.md#hosted-precheck-2026-12-23). Submissions are open, and the entry has not been submitted yet.

**Submission update, 2026-12-13.** The current [4×4 submission](../../tinytapeout/README.md) closes at 60 MHz in LibreLane post-route timing on IHP SG13CMOS5L. The [matrix](../PROTOCOLS.md) covers 62 profiles. The [evidence manifest](EVIDENCE_MANIFEST.json) tracks 65 OCaml specifications, 62 certified images, 85 SV benches, 61 black-box tests and 44 FPGA captures.

### Historical planning snapshot, 2026-11-22

> **Target Submission Date:** January 18, 2027 (updated Nov 22, 2026)  
> **Target Process:** IHP 130nm SG13CMOS5L via Tiny Tapeout (**`8x4` competition tile allocation**, `1724.16 × 710.64 µm`, with `256×64` SRAM macro; upgraded from `6x4` in the Twelfth Harden)  
> **Hardware Status:** **Frozen Gate `G1` RTL (`18493a2`, empty `git diff`) hardened at Twelfth Harden (`8x4` Signoff)** (**`+3.613 ns` slow / `61.02 MHz`**, `+5.19 ns` typ, `+5.70 ns` fast @ 50 MHz; `18,045` stdcells, `1,580` flops, `27.94%` utilization, `0` DRC/LVS/Antenna, `9/9` prechecks, **unbounded Yosys+ABC `dprove` RTL↔GL equivalence**, **`32/32` black-box GL cocotb PASS**); Tang Nano 20K FPGA at **50.143 MHz `rPLL`** (3-seed $F_{\max} = 93.96\text{–}114.44\text{ MHz}$, avg $103.90\text{ MHz}$; **`35/35` live Rigol MHO954 scope captures PASS** + live Metro RP2350 Arm SWD up to `8.357 MHz`).  
> **Compiler & Protocol Status:** OCaml EDSL 3-layer compiler (`compiler/proto-dsl/`, **`36/36` specs**, **`33/33` bit-exact `.hex` & `Timing_cert` CERTIFIED**, Hardcaml `SBB-03`, **`330/330` checks**), `#![no_std]` Rust Typestate & Zero-Copy Codec generator + Kani `0.68.0` formal proofs (`5/5` harnesses, `307/307` CBMC checks, `38` unit + `2` e2e tests), `tools/pemctl` (`9/9`), and **all 36 verified protocols** (16 baseline/early post-freeze + **20/20** pre-registered post-freeze census in [`POST_FREEZE_CENSUS.md`](POST_FREEZE_CENSUS.md)) complete and verified (**`56/56`** SV regression benches PASS, `tb_proto_core_crv.sv` `36/36` coverage bins, full mutation suite **`162/162 = 100.0%`** non-equivalent killed).

---

## 1. High-Level Workstream Architecture

To parallelize development across the remaining runway, hardware integration and software toolchain development proceed concurrently along two decoupled tracks:

```mermaid
flowchart TD
    subgraph Hardware ["Hardware Track (Collaborator)"]
        SBB06["1. SBB-06 TX/RX FIFOs (Depth 4)<br/>• Depth-4 TX & RX FIFOs replacing holding reg<br/>• Wire RX deserializer to CMD_RX_FIFO<br/>• Set TX_FIFO_DEPTH = 4<br/>• Hardware DREQ gate: ucode_dma_sticky & (dma_dir | tx_space)<br/>• TLA+ RX delivery model (closes REQ-VER-TLA-01)<br/>• Physical UART RX demo via Rusty Probe Lite"]
        SBB04["2. SBB-04 I/O Crossbar<br/>• Per-pin output enable & open-drain drive<br/>• Pin muxing wired to existing CSR registers<br/>• Physical SPI Flash (4-wire) demo<br/>• Physical I2C EEPROM (open-drain) demo"]
        SBB06 --> SBB04
    end

    subgraph Software ["Software & Toolchain Track (Antigravity)"]
        ASM["3. Rust Microcode Assembler (compiler/proto-asm)<br/>• SBB-08 64-bit VLIW horizontal bundler<br/>• Strict delay-slot validator (bans branch-in-delay-slot)<br/>• Multi-target emission (hex, raw binary, Rust/Python arrays)<br/>• Validated against UART hardware demo & tests/golden_vectors"]
        PROTOS["4. Native Protocol Programs<br/>• Clean UART TX & RX in assembly<br/>• SPI master/slave programs in assembly<br/>• I2C master program in assembly"]
        DSL["5. SBB-09 Declarative Protocol DSL<br/>• High-level protocol state machine compiler<br/>• Automatic lowering: DSL -> Timed CFG -> VLIW Microcode"]
        ASM --> PROTOS --> DSL
    end

    subgraph Verification ["Verification & Depth Track"]
        VERIF["6. Comprehensive Verification Depth<br/>• SymbiYosys SVA property proofs per block (REQ-VER-SVA-02)<br/>• Constrained-random cocotb testbenches against golden vectors"]
    end

    subgraph Stretch ["Phase 2 Stretch & Brief Candidate Protocols"]
        SBB02["7. Headline Stretch Protocols (DONE)<br/>• CAN 2.0A/2.0B (245-word unified RX+TX)<br/>• 10BASE-T Ethernet (CSMA/CD + NLP)<br/>• USB 1.1 Low-Speed (1.5 Mbit/s, 0 RTL edits)"]
        CAND["8. Remaining Brief Candidate Protocols (Zero RTL Edits)<br/>• ARM SWD (ADIv5 DP IDCODE Read + 1-bit parity)<br/>• IEEE 1149.1 JTAG (4-wire TAP IDCODE Readout)<br/>• PS/2 Keyboard/Mouse (Ext falling-edge CLK + odd parity)"]
        SBB02 --> CAND
    end

    subgraph Submission ["Signoff & Submission Track"]
        SUBMIT["9. Pre-Submission Checklist<br/>• OCAML-DSL-AMENDMENTS.md applied at C7 (DONE)<br/>• Top module rename: tt_um_<handle>_proto_emu<br/>• Complete Tiny Tapeout datasheet<br/>• Register on Jane Street submission form"]
    end

    Hardware --> Ingest["Phase 1 Full Integration & Fourth Harden"]
    Software --> Ingest
    Ingest --> VERIF
    VERIF --> SBB02
    CAND --> SUBMIT
```

---

## 2. Workstream Breakdown & Deliverables

### Workstream 1: SBB-06 Split FIFOs & RX Flow Control
* **Owner:** Collaborator
* **Scope:**
  1. Implement depth-4 circular FIFOs for TX and RX in `rtl/sbb06_fifo/`.
  2. Wire RX deserializer (`rx_holding_reg`) into the RX FIFO upon `RX_FRAME_DONE` (or manual `RX_FIFO_PUSH`).
  3. Wire host `CMD_RX_FIFO` streaming path from the RX FIFO head to `uo_out[5:0]`.
  4. Configure `sbb07_host` parameter `TX_FIFO_DEPTH = 4`.
  5. Implement hardware DREQ gating in `sbb07_host.sv`:
     ```systemverilog
     wire host_dreq = (dma_en & (dma_dir ? rx_ready : tx_ready))
                    | (ucode_dma_sticky & (dma_dir | tx_space));
     ```
     This makes F2 overflow-freedom unconditional in hardware and retires the microcode constraint.
  6. Expand TLA+ specification in `formal/tla/` with `SBB07RxStream.tla`, proving exactly-once delivery and closing `REQ-VER-TLA-01`.
  7. Validate full-duplex UART on Tang Nano 20K hardware using the Rusty Probe Lite.

### Workstream 2: SBB-04 I/O Crossbar & Pin Plumbing
* **Owner:** Collaborator
* **Scope:**
  1. Implement `sbb04_crossbar.sv` connecting core signals to `uio_out`, `uio_oe`, and `uio_in`.
  2. Implement per-pin output enable multiplexing driven by `CSR_CHx_OE_SRC` (`0x31`, `0x33`, `0x35`, `0x37`).
  3. Implement open-drain emulation for I2C (drive low when bit is 0, float/high-Z when bit is 1).
  4. Implement input muxing driven by `CSR_IO_CROSSBAR_CHx` (`0x38`–`0x3B`).
  5. Validate physical SPI Flash read (4-wire) and I2C EEPROM transactions on hardware.

### Workstream 3: Rust Microcode Assembler (`compiler/proto-asm`)
* **Owner:** Antigravity
* **Scope:**
  1. Create Rust CLI crate `compiler/proto-asm`.
  2. Parse human-readable assembly syntax for 64-bit horizontal VLIW microcode words according to [SBB-08.md](../architecture/SBB-08.md).
  3. Enforce architectural constraints:
     - Strict delay-slot validator: compile-time error if any branch, jump, trap, or loop-branch is scheduled inside a delay slot.
     - Immediate operand allocator (`IMM[7:0]` and `IMM_DEST[1:0]`).
  4. Multi-format emission:
     - Intel HEX / raw binary (for SRAM macro bootloader).
     - Rust array literals (for Embassy driver).
     - Python byte lists (for hardware demo scripts).
  5. Re-encode the 7-instruction UART demo from `scripts/demo_uart_hardware.py` and verify byte-for-byte equivalence.
  6. Assemble test suites against `tests/golden_vectors/` (UART, SPI, I2C).

### Workstream 4: SBB-09 Declarative Protocol DSL
* **Owner:** Antigravity
* **Scope:**
  1. Implement frontend compiler lowering declarative protocol state machines (`.proto`) to the VLIW microcode representation.
  2. Synthesize Fractional-N timing reload values ($N + F/256$) automatically from baud rate and system clock specifications.
  3. Emit accompanying static CSR initialization tables (`0x00`–`0x7F`).

### Workstream 5: Formal & Dynamic Verification Depth
* **Scope:**
  1. SymbiYosys formal proofs per block (REQ-VER-SVA-02):
     - SBB-01: Shift register equivalence and Galois CRC polynomial correctness.
     - SBB-03: Sequencer branch-delay invariant and loop stack depth.
     - SBB-05: Frac-N jitter bounds and down-counter abort safety.
     - SBB-06: FIFO push/pop invariants and overrun protection.
  2. Constrained-random cocotb testbenches exercising full protocols against `tests/golden_vectors/`.

### Workstream 6: Headline Stretch Protocols (`CAN 2.0B`, `10BASE-T`, `USB 1.1 Low-Speed` & `USB Full-Speed`) — **COMPLETED**
* **Status:** **Done & Verified (`35/35` regression benches PASS, `163/163` OCaml compiler checks PASS).**
* **Deliverables Completed:**
  1. **CAN 2.0A/2.0B (`1 Mbit/s`):** Unified 254-word RX+TX transceiver ([`can.pasm`](../../compiler/proto-asm/examples/can.pasm), [`can_2_0b_spec`](../../compiler/proto-dsl/lib/specs.ml)) + Layer-1 `CanFaultConfinement` ([`can.rs`](../../firmware/host-bus/src/can.rs)), verified across 18 RX and 18 TX frame layouts in [`tb_proto_core.sv`](../../sim/regress/tb_proto_core.sv) Tests 15–19.
  2. **10BASE-T Ethernet (`10 Mbit/s`):** Manchester CSMA/CD + 16 ms NLP link-pulse `/16` $\leftrightarrow$ `/1` prescaler switching + 2-bit-time event-latch carrier deferral + 32-bit jam ([`eth_10baset.pasm`](../../compiler/proto-asm/examples/eth_10baset.pasm), [`eth_10baset_spec`](../../compiler/proto-dsl/lib/specs.ml), [`tb_eth_10baset.sv`](../../sim/regress/tb_eth_10baset.sv), [`tb_eth_10baset_16ms.sv`](../../sim/regress/tb_eth_10baset_16ms.sv)).
  3. **USB 1.1 Low-Speed (`1.5 Mbit/s`) & USB 1.1/2.0 Full-Speed (`12 Mbit/s` @ `48 MHz`):** Implemented **after** the `F7` RTL freeze with **zero hardware modifications** ([`usb_ls.pasm`](../../compiler/proto-asm/examples/usb_ls.pasm), [`usb_ls_spec`](../../compiler/proto-dsl/lib/specs.ml), [`tb_usb_ls.sv`](../../sim/regress/tb_usb_ls.sv), [`usb_fs.pasm`](../../compiler/proto-asm/examples/usb_fs.pasm), [`tb_usb_fs.sv`](../../sim/regress/tb_usb_fs.sv)), verifying 32-bit `SETUP` token TX, 96-bit 3-word chained `DATA0` TX with 6-ones bit stuffing, exact `2.0`-bit `SE0` + `1.0`-bit `J` EOP, and device `ACK` (`0xD2`) + bit-stuffed packet RX at both `1.5 Mbit/s` and `12 Mbit/s`.

---

### Workstream 7: Remaining Brief Candidate Protocols (`ARM SWD`, `IEEE 1149.1 JTAG`, `PS/2`) & Upper-Layer Typestate Stack — **COMPLETED**
* **Owner:** Antigravity
* **Status:** **Done & Verified (`15/15` protocols in `Specs.all_specs`, `163/163` OCaml checks PASS, `37/37` unit + `2` e2e Rust tests PASS, `5/5` Kani formal proofs PASS, `35/35` SV regression benches PASS).**
* **Objective:** Implement the final three candidate protocols listed in [`JANE_STREET_CHALLENGE.md` §2.3](JANE_STREET_CHALLENGE.md) (**ARM SWD**, **IEEE 1149.1 JTAG**, and **PS/2**) in VLIW microcode (`.pasm`), the OCaml EDSL ([`compiler/proto-dsl/lib/specs.ml`](../../compiler/proto-dsl/lib/specs.ml)), `#![no_std]` Rust typestate & zero-copy codecs ([`firmware/host-bus/src/generated_host.rs`](../../firmware/host-bus/src/generated_host.rs)), and self-checking SystemVerilog regression testbenches against [`tests/golden_vectors/swd_jtag_golden.json`](../../tests/golden_vectors/swd_jtag_golden.json).

#### 7.1 Hardware Sufficiency Analysis (Conclusion: **Zero New Hardware Functions Required**)

A detailed audit of [`rtl/sbb01_shift/`](../../rtl/sbb01_shift/sbb01_shift.sv), [`rtl/sbb03_seq/`](../../rtl/sbb03_seq/sbb03_seq.sv), and [`rtl/sbb04_io/`](../../rtl/sbb04_io/sbb04_io.sv) confirms that the frozen `F7` silicon already contains every datapath, clock-edge detector, parity engine, and bidirectional I/O control needed for all three protocols:

1. **ARM Serial Wire Debug (`SWD`, ADIv5 — 2-Wire Bidirectional Clock + Data with Turnaround & 33rd-Bit Parity):**
   - **Protocol Requirements ([`swd_jtag_golden.json`](../../tests/golden_vectors/swd_jtag_golden.json)):**
     - `SWCLK` (output clock on `uio[1]`) and `SWDIO` (half-duplex bidirectional data on `uio[0]`).
     - `SWD_DP_IDCODE_READ`: 8-bit host request (`0xA5` LSB-first) $\to$ 1-clock turnaround (`Trn`, host releases `SWDIO`) $\to$ 3-bit target `ACK` (`0b001` = `1, 0, 0` LSB-first) $\to$ 32-bit `IDCODE` (`0x0BC12477` LSB-first) $\to$ 1-bit **even parity** (`0`) $\to$ 1-clock turnaround (`Trn`, host re-asserts `SWDIO`).
   - **How Frozen Hardware Supports It with Zero RTL Changes:**
     - **Single-Cycle Bus Turnaround (`Trn`):** `SBB-04` `pin_latch` (`CSR_CH0_OE_SRC = 0`) switches `uio_oe[0]` (`SWDIO`) from output (`pin_oe 0x1`) to high-impedance input (`pin_out 0x1`) in a single microcode instruction on the exact turnaround clock edge.
     - **33-Bit Data + Parity Reception on a 32-Bit Deserializer:** While `sbb01_rx_deserializer` is 32 bits wide (`CSR_RX_FRAME_LEN = 0` = 32 bits), `sbb01_galois_crc` supports **1-bit Galois LFSR mode** (`CSR_CRC_CONFIG = 0x00` $\to$ `width = 1`, `CSR_CRC_POLY_B0 = 0x01`, `CSR_CRC_SEED_B0 = 0x00`, `CSR_CRC_EXPECT_B0 = 0x00`), which computes running XOR even parity. Enabling `CSR_RX_SHIFTER_CTRL[6] = 1` (`rx_crc_step`) steps all 32 `IDCODE` bits into the 1-bit CRC while capturing the 32-bit `IDCODE` (`0x0BC12477`) in `rx_holding_reg`. On the **33rd clock (`data_parity_bit`)**, microcode pulses `crc_en` once: per [`sbb01_shift.sv:275–277`](../../rtl/sbb01_shift/sbb01_shift.sv#L275-L277) (`eff_crc_data = ... raw_deser_pin`), the 33rd wire bit steps directly into the 1-bit CRC so `crc_valid == 1` iff the 32-bit `IDCODE` + parity bit satisfy even parity.

2. **IEEE 1149.1 JTAG (4-Wire Synchronous TAP Controller: `TCK`, `TMS`, `TDI`, `TDO`):**
   - **Protocol Requirements ([`swd_jtag_golden.json`](../../tests/golden_vectors/swd_jtag_golden.json)):**
     - 4 wires: `TCK` (`uio[0]` out), `TMS` (`uio[1]` out), `TDI` (`uio[2]` out), `TDO` (`uio[3]` in).
     - `JTAG_TAP_IDCODE_Readout` (43 `TCK` cycles): 5 clocks with `TMS = 1` (`Test-Logic-Reset`) $\to$ `TMS = 0, 1, 0, 0` to enter `Shift-DR` $\to$ 32 clocks shifting out `IDCODE` (`0x00000001` LSB-first) on `TDO` (with `TMS = 1` on the 32nd bit to exit into `Exit1-DR`) $\to$ `TMS = 1, 0` (`Update-DR` $\to$ `Run-Test/Idle`).
   - **How Frozen Hardware Supports It with Zero RTL Changes:**
     - **Simultaneous Multi-Pin TAP Control:** `SBB-04` maps `Ch0` $\to$ `uio[0]` (`TCK`), `Ch1` $\to$ `uio[1]` (`TMS`), and `Ch2` $\to$ `uio[2]` (`TDI`). A single VLIW instruction updates `{TCK, TMS, TDI}` simultaneously via `pin_oe` / `pin_out` while `SBB-03` hardware loops (`loop_load 4` for reset, `loop_load 30` for `Shift-DR`) compact the 43-cycle TAP schedule into ~25 words.
     - **Autonomous 32-Bit `TDO` Capture on `TCK` Rising Edges:** Per [`sbb01_shift.sv:131–145`](../../rtl/sbb01_shift/sbb01_shift.sv#L131-L145), `sbb01_rx_deserializer` has a dedicated external shift-clock mode (`CSR_RX_SHIFTER_CTRL = 0x03` = `SHIFT_CLK_EXT_PIN`, `CSR_SHIFT_CLK_PIN = 0x00` = rising edge of `uio[0]` `TCK`, `CSR_DESER_IN_PIN = 3` = `uio[3]` `TDO`, `CSR_RX_FRAME_LEN = 0` = 32 bits). Because `sync_uio_in[0]` observes the `TCK` edges driven onto `uio[0]`, enabling `CSR_RX_SHIFTER_CTRL = 0x03` upon entering `Shift-DR` causes `sbb01_rx_deserializer` to sample all 32 `TDO` bits automatically on `TCK` rising edges and latch the 32-bit `IDCODE` into `rx_holding_reg`.

3. **PS/2 Keyboard / Mouse Interface (2-Wire Open-Drain Device-Clocked 11-Bit Odd-Parity Frame):**
   - **Protocol Requirements:**
     - `PS2_CLK` (`uio[0]`, open-drain clock generated by device at `10–16.7 kHz`; sampled on the **falling edge**) and `PS2_DATA` (`uio[1]`, open-drain data).
     - 11-bit frame: `1` start bit (`0`), `8` data bits (LSB-first scan code), `1` **odd parity** bit, and `1` stop bit (`1`).
   - **How Frozen Hardware Supports It with Zero RTL Changes:**
     - **Falling-Edge External Clock Detector:** Per [`sbb01_shift.sv:143–145`](../../rtl/sbb01_shift/sbb01_shift.sv#L143-L145), setting `CSR_SHIFT_CLK_PIN = 8'h08` (`csr_shift_clk_edge = 1` falling edge, `csr_shift_clk_pin = 0` `PS2_CLK`) and `CSR_DESER_IN_PIN = 1` (`PS2_DATA`) clocks `sbb01_rx_deserializer` directly on falling edges of the external device's `PS2_CLK`.
     - **Open-Drain Bus Conditioning:** `SBB-04` `OE_SRC = 3` (open-drain) on `Ch0` (`PS2_CLK`) and `Ch1` (`PS2_DATA`) allows both passive reception and host clock-inhibit / request-to-send.
     - **8-Bit Scan-Code Alignment + Hardware Odd-Parity Verification:** Configuring `sbb01_galois_crc` for 1-bit odd parity (`CSR_CRC_CONFIG = 0x00`, `poly = 0x01`, `seed = 0x00`, `expect = 0x01`) with `CSR_RX_FRAME_LEN = 8` and `CSR_RX_SHIFTER_CTRL = 0x43` (`ExtPin` falling edge + `rx_crc_step = 1`) captures the clean 8-bit scan code in `rx_holding_reg` while stepping all 8 data bits and the 9th parity bit into the 1-bit CRC (`crc_valid == 1` iff odd parity holds).

#### 7.2 Deliverables for Workstream 7
1. Author `compiler/proto-asm/examples/swd.pasm` (`.hex`), `jtag.pasm` (`.hex`), and `ps2.pasm` (`.hex`).
2. Add `swd_spec`, `jtag_spec`, and `ps2_spec` to [`compiler/proto-dsl/lib/specs.ml`](../../compiler/proto-dsl/lib/specs.ml) and verify bit-for-bit `.hex` equivalence in `dune runtest`.
3. Create self-checking regression testbenches `sim/regress/tb_swd.sv`, `sim/regress/tb_jtag.sv` (verified against [`tests/golden_vectors/swd_jtag_golden.json`](../../tests/golden_vectors/swd_jtag_golden.json)), and `sim/regress/tb_ps2.sv`.
4. **Upper-Layer MCU Typestate Session & Zero-Copy Codec Generation ([`docs/plans/UPPER-LAYER-TYPESTATE.md`](../plans/UPPER-LAYER-TYPESTATE.md)):** Extend `compiler/proto-dsl/lib/{ast,lower,specs}.ml` to emit `#![no_std]` Rust typestate session machines (`ZST` phase markers + `#[must_use]` outcome enums) and zero-copy `u32` FIFO word codecs across all **15/15 protocols** into [`firmware/host-bus/src/generated_host.rs`](../../firmware/host-bus/src/generated_host.rs).

---

### Workstream 8: Pre-Submission Signoff
* **Scope:**
  1. **COMPLETED:** Execute Milestone `C7` documentation update: applied [`docs/plans/OCAML-DSL-AMENDMENTS.md`](../plans/OCAML-DSL-AMENDMENTS.md) (`A1–A10`, `B1–B5`, `C1`, `D1–D4`, `E`) to `ARS.md`, `ADD.md`, `SBB-08.md`, and `SBB-09.md`.
  2. **COMPLETED:** Complete Tiny Tapeout user documentation and datasheet ([`tinytapeout/docs/info.md`](../../tinytapeout/docs/info.md)) covering all 15 verified protocols, CSR/FIFO/boot protocol, and the 3-layer OCaml $\to$ Silicon/PIO/Rust toolchain.
  3. **COMPLETED:** Renamed top module to `tt_um_jfabienke_proto_emu` in [`tinytapeout/info.yaml`](../../tinytapeout/info.yaml), [`tinytapeout/src/tt_um_proto_emu.sv`](../../tinytapeout/src/tt_um_proto_emu.sv), and [`tinytapeout/test/tb.v`](../../tinytapeout/test/tb.v).
  4. Register on the official Jane Street competition submission form before January 18, 2027.

---

## 3. `6x4` vs. `8x4` Tile Budget Evaluation (November 9, 2026 Competition Update)

Following Jane Street's November 9, 2026 confirmation that the maximum competition footprint is **`8x4` (`32` tiles, $1724.16\,\mu\text{m} \times 710.64\,\mu\text{m}$)** on IHP SG13CMOS5L, we evaluated keeping our hardened **`6x4` (`24` tiles, $1289.28\,\mu\text{m} \times 710.64\,\mu\text{m}$)** layout versus expanding to `8x4`:

| Metric | Current `6x4` (`24` Tiles — Eleventh Harden `F7`) | Optional `8x4` (`32` Tiles) | Engineering Verdict |
| :--- | :---: | :---: | :--- |
| **Die Dimensions** | $1289.28\,\mu\text{m} \times 710.64\,\mu\text{m}$ ($0.916\text{ mm}^2$) | $1724.16\,\mu\text{m} \times 710.64\,\mu\text{m}$ ($1.225\text{ mm}^2$) | **`6x4` uses 25% less silicon area** (leaves 8 tiles unused) |
| **Standard-Cell Utilization** | `37.29%` (`18,029` cells + `256×64` SRAM macro) | `~26.5%` | `6x4` is already comfortably uncongested (`PL_TARGET_DENSITY_PCT = 60`) |
| **Timing Slack @ 50 MHz (`20 ns`)** | `+1.204 ns` (slow `1.08V 125°C`), `+5.446 ns` (typ), `+5.880 ns` (fast) | Slightly longer horizontal wireloads across $1724\,\mu\text{m}$ span | **`6x4` keeps critical SRAM-to-sequencer nets shorter and faster** |
| **Physical Signoff (`DRC`/`LVS`/`Antenna`)** | `0` DRC, `0` LVS, `0` Antenna, `9/9` TT prechecks, `6/6` GL cocotb PASS | Requires re-running full LibreLane PnR + signoff | **Historical Nov 16 recommendation (superseded below)** |

> **Resolution Update (2026-11-21, Twelfth Harden — `8x4` Adopted for Final Submission):** Because the competition specification sets `tiles: "8x4"` as the target tile allocation, we re-hardened the exact same frozen Gate `G1` RTL (`18493a2`) on `8x4`. Contrary to the earlier wireload estimate above, expanding to `8x4` relieved placement congestion around the SRAM-to-sequencer paths, **cutting total routed wirelength by `14.4%`** (`908.38 mm` → `777.98 mm`), reducing slow-corner max-slew warnings from `57` to `6`, dropping utilization from `37.29%` to **`27.94%`**, and **tripling slow-corner setup margin** from `+1.204 ns` (`53.20 MHz`) to **`+3.613 ns` (`61.02 MHz`)** — with `0` DRC/LVS/antenna, `9/9` TT prechecks, unbounded Yosys+ABC `dprove` RTL↔GL equivalence, and `32/32` black-box GL cocotb tests passing. See [`tinytapeout/README.md`](../../tinytapeout/README.md) and [`docs/claude/TT_HARDENING.md`](../claude/TT_HARDENING.md) §14.

> **Resolution Update (2026-12-01, Thirteenth Harden, `4x4` submitted):** This replaces the `8x4` decision above. The same frozen RTL was laid out again in `4x4` tiles (`854.40 × 710.64 µm`) at a `60 MHz` target. It halves the `8x4` die area and closes with `+0.268 ns` slow-corner setup slack (`61.01 MHz`), against `61.02 MHz` for `8x4`. Utilization is `56.44%`, with `0` DRC, LVS or antenna errors. The full record is in [`tinytapeout/README.md`](../../tinytapeout/README.md).
