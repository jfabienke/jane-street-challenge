# Upper-Layer MCU Typestate Session Machines & Zero-Copy Frame Codecs

> **Status:** Architectural & Detailed Design Specification  
> **Parent Documents:** [`docs/architecture/SBB-09.md` (§7)](../architecture/SBB-09.md), [`docs/plans/OCAML-DSL.md`](OCAML-DSL.md), [`docs/project/ROADMAP.md`](../project/ROADMAP.md)  
> **Requirements Covered:** `REQ-FR-COMP-07`, `REQ-FR-COMP-09`, `REQ-INT-DMA-02` ([`docs/architecture/ARS.md`](../architecture/ARS.md))  
> **Target Files:** [`compiler/proto-dsl/lib/ast.ml`](../../compiler/proto-dsl/lib/ast.ml), [`compiler/proto-dsl/lib/specs.ml`](../../compiler/proto-dsl/lib/specs.ml), [`compiler/proto-dsl/lib/lower.ml`](../../compiler/proto-dsl/lib/lower.ml), [`firmware/host-bus/src/generated_host.rs`](../../firmware/host-bus/src/generated_host.rs)

---

## 1. Executive Summary

Our protocol compiler (`compiler/proto-dsl`) already lowers each OCaml `protocol_spec` to:
1. **Tier 1 (ASIC Hardware & Microcode):** `.pasm` $\to$ `.hex` (`64-bit` VLIW words) + `.csr.json` (`128`-byte CSR init table),
2. **Tier 2 (RP2040/RP2350 PIO):** `ParallelHostBus` beat timing & `16.8` fractional clock divider + `.pio` protocol lanes (`--out-pio`),
3. **Tier 3a (MCU Link-Layer & TLA+ Contracts):** `Layer1Driver<B>` integration with TLA+ `F1` (read-before-W1C), `F2` (beat legality), and `F3` (`HOST_DREQ`-paced TX streaming).

This specification extends **Tier 3 (`Lower.lower_to_rust_host`)** to generate **Upper-Layer MCU Typestate Session Machines and Zero-Copy Frame Codecs** across all **15 protocols** (the 12 implemented protocols in `Specs.all_specs` plus the 3 Workstream 7 roadmap protocols: `ARM SWD`, `IEEE 1149.1 JTAG`, and `PS/2`).

---

## 2. Core Design Principles

1. **Compile-Time Typestates via Rust Affine Move Semantics (`0` Bytes of RAM Overhead):**
   - Protocol session states (`UsbIdle`, `UsbTokenSent`, `UsbData0Sent`, `EthIdle`, `EthInFlight`, `EthBackoffRequired`, `CanErrorActive`, `CanErrorPassive`, `CanBusOff`, etc.) are generated as Zero-Sized Types (`ZST`s).
   - Every transition method consumes `self` by value (`pub async fn step(self, ...) -> Result<NextSession, ...>`), so calling an out-of-order step or reusing a consumed state is rejected at compile time by `rustc`.
2. **Exhaustive `#[must_use]` Sum-Type Outcomes for Wire-Dependent Branches:**
   - When a transition branches on a physical wire event reported via the 33-bit Layer-1 `RxStatus` word or `CSR_IRQ_STATUS` (such as `ACK` vs. `NAK` vs. `STALL`, clean TX vs. CSMA/CD collision, or `ErrorActive` vs. `BusOff`), the method returns a `#[must_use] pub enum <Proto>Outcome` whose variants wrap the distinct next typestates.
3. **Zero-Copy `u32` FIFO Word Codecs (`REQ-INT-DMA-02`):**
   - Every protocol's bit-level packing into the 32-bit `u32` words consumed/produced by the ASIC's `SBB-06` TX/RX FIFOs (including token CRC-5, data CRC-16, SMBus CRC-8 PEC, SAE J2716 CRC-4, LIN $P_0/P_1$ parity + enhanced checksum, SWD even parity, and CAN 11/29-bit ID packing) is generated directly into `generated_host.rs`.

---

## 3. Complete 15-Protocol Upper-Layer Typestate & Codec Matrix

| # | Protocol | Pattern | Typestate Graph (`Session<B, State>`) | Generated Codec Struct & FIFO Word Packing |
| :---: | :--- | :---: | :--- | :--- |
| 1 | `usb_ls` | **P1: Control/Handshake** | `UsbIdle` $\to$ `UsbTokenSent` $\to$ `UsbData0Sent` $\to$ `UsbOutcome { Ack(UsbIdle), Nak(UsbRetry), Stall }` | `UsbTokenPacket` (`1 × u32`), `UsbSetupPacket` (`3 × u32` with CRC-16) |
| 2 | `swd` *(WS7)* | **P1: Control/Handshake** | `SwdIdle` $\to$ `SwdReqSent` $\to$ `SwdOutcome { Ok(u32, SwdIdle), Wait(SwdRetry), Fault }` | `SwdRequest` (`0xA5` `DP_IDCODE_READ`, even parity) + `crc_valid` 33rd-bit parity check |
| 3 | `jtag` *(WS7)* | **P1: Control/Handshake** | `JtagReset` $\to$ `JtagRunTestIdle` $\to$ `JtagShiftDr` $\to$ `(JtagIdcode, JtagRunTestIdle)` | `JtagIdcode` (`version`, `part_num`, `mfg_id`, `lsb_one`) |
| 4 | `eth_10baset` | **P2: Contention/Fault** | `EthIdle` $\to$ `EthInFlight` $\to$ `EthTxOutcome { Sent(EthIdle), Collided(EthBackoffRequired) }` | `EthernetFrameCodec` (preamble + SFD + 60B pad), `ArpPacket` (`Req` $\to$ `Reply`) |
| 5 | `can_2_0b` | **P2: Contention/Fault** | `CanErrorActive` $\leftrightarrow$ `CanErrorPassive` $\to$ `CanBusOff` *(no `.transmit()` in `CanBusOff`)* | `CanFrame20B { id, ide, rtr, dlc, data }` $\leftrightarrow$ `[u32; 4]` |
| 6 | `i2c_eeprom` | **P3: Cmd/ACK/CRC** | `I2cIdle` $\to$ `I2cInFlight` $\to$ `I2cOutcome { Acked(I2cIdle), NackAborted(I2cIdle) }` | `I2cEepromWrite { dev_addr7, mem_addr8, data }` $\to$ `u32` |
| 7 | `i2c_eeprom_looped` | **P3: Cmd/ACK/CRC** | `I2cIdle` $\to$ `I2cInFlight` $\to$ `I2cOutcome { Acked(I2cIdle), NackAborted(I2cIdle) }` | `I2cEepromWrite { dev_addr7, mem_addr8, data }` $\to$ `u32` |
| 8 | `smbus_pec_write` | **P3: Cmd/ACK/CRC** | `SmbusIdle` $\to$ `SmbusInFlight` $\to$ `SmbusOutcome { PecVerified(SmbusIdle), NackOrPecErr }` | `SmbusWriteBytePec` (`addr_w`, `cmd`, `data`, `pec` CRC-8 `poly=0x07`) |
| 9 | `spi_flash` | **P3: Cmd/ACK/CRC** | `SpiIdle` $\to$ `SpiCmdIssued` $\to$ `(u32, SpiIdle)` | `SpiFlashCmd::read24(cmd8, addr24)` (`0x0300_0000 \| addr24`) |
| 10 | `onewire_master` | **P3: Cmd/ACK/CRC** | `OnewireIdle` $\to$ `OnewireRomSearch` $\to$ `Result<(OnewireRom64, OnewireIdle), CrcErr>` | `OnewireRom64 { family_code, serial, crc8 }` (Dallas CRC-8 `poly=0x31`) |
| 11 | `lin_2_2` | **P4: Framed Stream** | `LinIdle` $\to$ `LinHeaderSent` $\to$ `LinIdle` | `LinProtectedId` ($P_0, P_1$ parity) + `LinFrame::enhanced_checksum` |
| 12 | `sent_frame` | **P4: Framed Stream** | `SentIdle` $\to$ `SentStreaming` $\to$ `SentIdle` | `SentFastFrame { status4, ch1_12b, ch2_12b, crc4 }` (SAE J2716 `poly=0x1D`) |
| 13 | `dmx512` | **P4: Framed Stream** | `DmxIdle` $\to$ `DmxBreakSent` $\to$ `DmxIdle` | `DmxUniverseFrame` (`start_code = 0x00` + channel slots) |
| 14 | `uart_tx` | **P4: Framed Stream** | `UartIdle` $\to$ `UartStreaming` $\to$ `UartIdle` | `UartFrameCodec::pack_bytes(&[u8])` |
| 15 | `ps2` *(WS7)* | **P3/P4: Cmd/ACK + Stream** | `Ps2Idle` $\to$ `CommandDispatched` $\to$ `AckVerified(0xFA)` / `Resend(0xFE)` $\to$ `Ps2Idle` | `Ps2ScanCodeFrame` (`Make`, `Break`, `ExtendedMake`, `Ack`, `Resend` + 11-bit odd parity) |

---

## 4. Three-Layer Mapping for Workstream 7 Protocols (`ARM SWD`, `IEEE 1149.1 JTAG`, `PS/2`)

| Protocol | **Layer 1: ASIC Hardware (`SBB-03`..`06`)** | **Layer 2: RP2350 PIO (`SBB-09`)** | **Layer 3: MCU Core (`OCaml -> Rust`)** |
| :--- | :--- | :--- | :--- |
| **13. ARM SWD** *(ADIv5.2)* | Bidirectional `SWDIO` (`uio[0]`) + `SWCLK` (`uio[1]`), LSB-first `SBB-04` shifter, 1-cycle turnaround (`Trn`), 3-bit `ACK` sample, 32-bit `WDATA`/`RDATA` + 1-bit parity | 32-bit DMA TX/RX word streaming (`OP_WR_TX_DMA` / `OP_RD_RX_FIFO`) + status/ACK demarcation | `SwdDebugSession<B, S>` (`Disconnected` $\to$ `LineReset` $\to$ `JtagToSwdSwitched` $\to$ `DpActive`) + `SwdRequestPacket` codec |
| **14. IEEE 1149.1 JTAG** | 4-wire `TCK` (`uio[0]`), `TMS` (`uio[1]`), `TDI` (`uio[2]`), `TDO` (`uio[3]`), LSB-first simultaneous shift-out (`TDI`) / sample-in (`TDO`) via `SBB-04` | Burst TX/RX DMA transfer of `TMS`/`TDI` bit-vectors and captured `TDO` readout words | `JtagTapSession<B, S>` (`TestLogicReset` $\to$ `RunTestIdle` $\to$ `ShiftIR` / `ShiftDR`) + `JtagIdcode32` codec |
| **15. PS/2** *(Host/Device)* | Open-drain `PS2_CLK` (`uio[0]`) + `PS2_DATA` (`uio[1]`), 11-bit frame (`START=0`, 8 data bits LSB-first, odd parity, `STOP=1`, host/device `ACK`) | Framed byte/word FIFO push & pull with hardware parity/stop status bit checking | `Ps2HostSession<B, S>` (`Idle` $\to$ `CommandDispatched` $\to$ `AckVerified`) + `Ps2ScanCodeFrame` codec |

---

## 5. End-to-End 3-Layer OCaml EDSL Example (`ps2`)

```ocaml
let open Proto in

let ps2_clk  = pin "ps2_clk"  0 in (* uio[0]: open-drain bidirectional clock *)
let ps2_data = pin "ps2_data" 1 in (* uio[1]: open-drain bidirectional data  *)

protocol "ps2"
  ~core_clock:(mhz 24.0)
  ~host_mcu:(rp2350 ~sys_clock:(mhz 150.0) ())
  ~timing:
    [
      baud_rate (khz 12.5); (* 12.5 kHz PS/2 clock -> 80 us bit period (10..16.7 kHz spec) *)
      Custom_bound
        {
          name = "host_inhibit_clk_low";
          min_dur = dur_us (us 100); (* >= 100 us host clock inhibit before RTS *)
          max_dur = None;
        };
    ]
  ~wire:
    (asic
       ~config:
         [
           timer0_reload (cycles 960); (* 24 MHz / (2 * 960) = 12.5 kHz *)
           tx_shifter_ctrl 0x01;       (* LSB-first TX shifter enable *)
           tx_frame_len 11;            (* Start(0) + D[0..7] + OddParity + Stop(1) *)
           rx_shifter_ctrl 0x01;
           rx_frame_len 11;
           channel_map ~ch:0 ~pin:0 ~out_src:0 ~oe_src:3; (* uio[0] = PS2_CLK  *)
           channel_map ~ch:1 ~pin:1 ~out_src:0 ~oe_src:3; (* uio[1] = PS2_DATA *)
         ]
       [
         state "Idle"
           [
             on Tx_fifo_nonempty (goto "Host_Inhibit_RTS");
             on (not_cond (Pin_high ps2_clk)) (goto "Device_Rx_Frame");
           ];
         state "Host_Inhibit_RTS"
           [
             pin_drive_low 0;    (* PS2_CLK  = 0 (inhibit >= 100 us) *)
             pin_drive_low 1;    (* PS2_DATA = 0 (Request-to-Send / START bit) *)
             pin_release_high 0; (* Release PS2_CLK; shift 8 LSB data + odd parity + STOP(1) *)
             send_tx_word;
             wait_until ~timeout:(dur_ms (ms 2)) (not_cond (Pin_high ps2_data))
               ~loc:"ps2:wait_device_ack";
             event "ps2_tx_acked";
             goto "Idle";
           ];
         state "Device_Rx_Frame"
           [
             wait_until ~timeout:(dur_ms (ms 2)) (Pin_high ps2_data)
               ~loc:"ps2:rx_stop_bit";
             event "ps2_rx_frame";
             goto "Idle";
           ];
       ])
  ~transport:
    (pio_host_bus ~beat:(cycles 9) ~dreq_latency:(cycles 2) ())
  ~host:
    (embassy
       [
         on_send ~deadline:(dur_us (us 880)) ();
         on_event "ps2_tx_acked" (Clear_irq "ps2_tx_acked") ~deadline:(dur_us (us 100));
         on_event "ps2_rx_frame" Read_rx_fifo ~deadline:(dur_us (us 100));
         session_cmd_ack_crc ~cmd_codec:"Ps2ScanCodeFrame" ~expect_rx_words:1 ();
       ])
  ()
```

---

## 6. 4-Stage Cross-Layer Test & Validation Harness

To guarantee that Layer 1 (`SBB-03`..`06` RTL & microcode), Layer 2 (`SBB-09` PIO host-bus), and Layer 3 (`generated_host.rs` ZST typestate machines & zero-copy codecs) never drift apart, every protocol is validated through four locked stages sharing identical golden vectors:

1. **Stage 1 — Static Cross-Layer Proofs (`compiler/proto-dsl/lib/check.ml`):**
   - Verifies L1 clock/timer dividers against physical bit-rate tolerances, L2 `9-cycle` PIO beat + `2-cycle` `dreq_n` synchronizer latency against FIFO underrun/overflow bounds, L3 MCU IRQ/DMA deadlines against protocol turnaround windows, and L3 typestate/CRC/PID invariants.
2. **Stage 2 — Layer 1 Silicon & Wire-Level Harness (`golden.ml`, `sbb03_hardcaml.ml`, `sim/regress/tb_*.sv`):**
   - Checks bit-for-bit bytecode equivalence between OCaml lowering and `.pasm` assembly, lockstep Hardcaml `Cyclesim` vs. SystemVerilog `sbb03_seq.sv`, and full-chip `tt_um_chatelao_proto_emu` SystemVerilog regression benches with independent wire BFMs on `uio[7:0]`.
3. **Stage 3 — Layer 2 Cycle-Accurate PIO Transport Harness (`firmware/host-bus/src/parallel.rs`, `layer1.rs`):**
   - Executes the generated RP2350 PIO assembly instruction-by-instruction (`wait 0 pin 7` on `dreq_n`, `out pins 4`, `in pins 4`, side-set strobes) against a behavioral ASIC bus model, including mutation tests for unpaced writes (`F3`) and W1C hazards (`F1`).
4. **Stage 4 — Layer 3 MCU Typestate, Zero-Copy Codec & Bare-Metal Gate (`firmware/host-bus/src/generated_host.rs`):**
   - Runs positive/negative codec tests (corrupted parity, CRC, PID complement nibbles, marker bits), drives the ZST typestate machines over `MockHostBus` / `Layer1Driver`, and enforces `cargo check --no-default-features --target thumbv6m-none-eabi` with `0` warnings.
5. **Stage 5 — Kani Bounded Model Checking (`#[cfg(kani)]` Formal Proofs `K1`–`K5`):**
   - `Lower.lower_to_rust_host` automatically emits `#[cfg(kani)]` proof harnesses into [`generated_host.rs`](../../firmware/host-bus/src/generated_host.rs) verified by `cargo kani`:
     - **`K1` (Bijective Codec Round-Trip & Panic-Freedom):** Proves over all symbolic inputs (`kani::any()`) that `encode` $\to$ `decode` is lossless and panic-free across `UsbTokenPacket`, `CanFrame20B`, `SmbusWriteBytePec`, `I2cEepromWrite`, `SpiFlashCmd`, `SentFastFrame`, `LinFrame`, `SwdRequestPacket`, `JtagIdcode32`, and `Ps2ScanCodeFrame`.
     - **`K2` (Single-Bit Corruption Detection / Hamming Distance):** Proves symbolically that any single-bit flip `1 << bit_idx` in a valid `UsbTokenPacket` PID, `LinFrame` Protected ID, `SwdRequestPacket`, or `Ps2ScanCodeFrame` is 100% rejected.
     - **`K3` (L1 Hardware LFSR $\leftrightarrow$ L3 Software CRC Equivalence):** Proves bit-exact residual equivalence between the Rust CRC calculators (`crc5_usb`, `crc8_smbus_pec`, `crc4_sent`) and a bit-serial `SBB-05` LFSR reference model for all symbolic bytes.
     - **`K4` (ISO 11898-1 CAN 2.0B Fault Confinement Invariants):** Proves over symbolic `CanErrorEvent` transitions that `TEC`/`REC` never underflow/overflow, `AckError` in `ErrorPassive` never enters `BusOff`, and `BusOff` requires $\ge 128$ idle sequences to recover.
     - **`K5` (IEEE 802.3 CSMA/CD Backoff & Layer-1 Status Packing):** Proves $0 \le \text{slots} < 2^{\min(k, 10)}$ for $k \in 1..=15$, `Err` for $k \ge 16$, and `RxStatus::unpack(RxStatus::pack(s)) == s` for all symbolic status words.

### Shared Cross-Layer Golden Vectors (`SWD`, `JTAG`, `PS/2`)

| Protocol | Layer 3 Rust Codec & Typestate Input | Layer 2 Host-Bus DMA Words (`TX` $\to$ `RX`) | Layer 1 Physical Wire Verification (`tb_*.sv` on `uio[7:0]`) |
| :--- | :--- | :--- | :--- |
| **ARM SWD** | `SwdDebugSession`: Line reset $\to$ `0xE79E` switch $\to$ `SwdRequestPacket::dp_read_idcode()` (`0xA5`) | `TX`: `0xA5`<br/>`RX`: `ACK = 0b001 (OK)`, `IDCODE = 0x0BC12477` (parity `0`) | `tb_swd.sv` target BFM verifies `0xA5` header, 1-cycle `Trn` (`uio_oe[0]=0`), drives `ACK=001` + `0x0BC12477` + parity across `46` `SWCLK` cycles |
| **IEEE 1149.1 JTAG** | `JtagTapSession`: `TestLogicReset` $\to$ `JtagShiftDr` $\to$ `JtagIdcode32::decode_word()` | `TX`: `0x05F`, `0x80000000`, `0x01`<br/>`RX`: `0x1000563D` & `0x00000001` | `tb_jtag.sv` 16-state TAP BFM tracks `43` `TCK` clocks, shifts `IDCODE` out on `TDO` (`uio[3]`), and verifies `Update-DR` $\to$ `Run-Test/Idle` |
| **PS/2** | `Ps2HostSession`: `Ps2ScanCodeFrame::encode_word(0xF4)` (`0x05E8`) $\to$ `Ack(0xFA)` (`0x07F4`) | `TX`: `0x05E8`<br/>`RX`: `0x07F4` (`0xFA` ACK) + `0x0438` (`0x1C` Make `'A'`) | `tb_ps2.sv` device BFM verifies `PS2_CLK` inhibit low, `RTS` `PS2_DATA` low, clocks 11-bit frames, asserts `ACK=0`, and checks odd parity |

---

## 7. Formal Verification Chain: How TLA+, OCaml Static Checks, and Kani Complement Each Other

TLA+ ([`formal/tla/`](../../formal/tla/README.md)), the OCaml static checker ([`compiler/proto-dsl/lib/check.ml`](../../compiler/proto-dsl/lib/check.ml)), and Kani ([`firmware/host-bus/src/generated_host.rs`](../../firmware/host-bus/src/generated_host.rs)) verify **three orthogonal dimensions** with zero overlap, chaining together at the **33-bit Layer-1 `TaggedWord` / `RxStatus` seam**:

```mermaid
flowchart LR
    subgraph TLA["1. TLA+ (TLC Model Checker)<br/>formal/tla/SBB07*.tla"]
        T1["Abstracts data to small IDs (Ids = 0..N)<br/>Explores ALL clock-edge interleavings:<br/>• 3-stage sync pipelines (sync0..2)<br/>• Variable strobe widths (Th, Tl)<br/>• DREQ pipeline delay (HostSync)<br/>• Concurrent IRQ latch vs. W1C"]
    end

    subgraph SEAM["The Hand-Off Seam<br/>33-Bit Tagged Word & F1/F2/F3 Contracts"]
        S1["TLA+ proves the 8 nibbles + status tag<br/>arrive intact as one untorn u32 word"]
    end

    subgraph KANI["2. Kani (CBMC 6.11.0 SAT Verifier)<br/>generated_host.rs #[cfg(kani)]"]
        K1["Fixes execution to compiled Rust MIR<br/>Explores ALL 2^32 / 2^64 bit-vector values:<br/>• RxStatus::from_raw / to_raw (2^32 words)<br/>• Codec encode/decode & Hamming distance<br/>• SBB-01 Galois LFSR ↔ Rust CRC/parity<br/>• CAN TEC/REC & 802.3 backoff arithmetic"]
    end

    TLA --> SEAM --> KANI
```

| Dimension | **TLA+ (`formal/tla/*.tla`)** | **OCaml Static Checker (`check.ml`)** | **Kani (`#[cfg(kani)]` in `generated_host.rs`)** |
| :--- | :--- | :--- | :--- |
| **Primary Question** | *"Can any asynchronous clock/strobe interleaving drop an IRQ, tear a word, or overflow a FIFO?"* | *"Does this protocol spec obey the TLA+ timing contracts, hardware resources, and typestate rules?"* | *"Can any 32-bit/64-bit input value cause the compiled Rust code to panic, overflow, mis-encode, or miss a bit error?"* |
| **Artifact Verified** | Cycle-accurate TLA+ transcription of `SBB-06`/`SBB-07` RTL + PIO handshake (`SBB07Irq.tla`, `SBB07TxStream.tla`, `SBB07RxStream.tla`) | High-level OCaml `protocol_spec` AST (`15/15` protocols) | Actual compiled `#![no_std]` Rust MIR in [`firmware/host-bus`](../../firmware/host-bus/src/lib.rs) |
| **Time & Concurrency** | **Exhaustive** (`sync0..2`, `Th`, `Tl`, `HostSync`, concurrent TX/RX/IRQ) | Static worst-case latency & beat inequalities ($T_h + T_l \ge 7 + D$) | Sequential / bounded transition steps |
| **Data & Bit-Width Precision** | **Abstracted** (`Ids == 0..N`, `Bits \in {1..3}`) to avoid state-space blowup | Exact integer parameters (PIDs, CRC polynomials, timer dividers) | **Bit-exact ($2^{32}$ / $2^{64}$ symbolic bit-vectors via SAT)** |
| **Real Bug Caught** | Caught **F1** (lost IRQ between read snapshot & W1C), **F2** (`tx_word_open` DREQ race), and **F3/F4** (status demarcation) | Rejects un-restored aborts (§7.1.2), 1-cycle strobe polling (§7.1.3), and BL616 CAN deadline violations (§7.4) | Caught un-clamped `last_word_bits > 32` in [`RxStatus::from_raw`](../../firmware/host-bus/src/layer1.rs) when unpacking arbitrary 32-bit status words |


