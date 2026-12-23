# Blind-ISA Programmability Trial (Frozen Gate `G1` Silicon `18493a2`)

> **Goal:** Empirically test whether an author with **zero visibility into `rtl/`, existing protocol examples, the OCaml DSL compiler, or simulation testbenches** can implement six unseen real-world wire protocols on the frozen Gate `G1` (`18493a2`) ProtoSeq ASIC using only the public ISA and architecture documentation.

> **Result:** all six programs work on the frozen design, but none ran exactly as written. All six needed translating into our assembler's syntax, and four also needed changes to their setup or timing. [Section 3](#3-transparent-normalization--post-trial-adjustments) lists every change.

---

## 1. Strict Isolation Protocol

An isolated subagent (`Blind-ISA Protocol Author`, read-only sandbox) was restricted to exactly **three specification documents**:

1. [`spec/isa_csr.toml`](../../spec/isa_csr.toml) — single-source 64-bit VLIW field slices, opcodes, condition codes, and CSR register map.
2. [`compiler/proto-asm/README.md`](../../compiler/proto-asm/README.md) — assembler overview and delay-slot constraints.
3. [`docs/architecture/ADD.md`](../architecture/ADD.md) — system architecture and engine-let (`SBB-01`–`SBB-07`) block descriptions.

**Explicitly withheld:** `rtl/`, `compiler/proto-asm/examples/`, `compiler/proto-dsl/`, `docs/specs/SBB-08.md`, `sim/`, and `tinytapeout/`.

The blind author was asked to implement **six unseen protocols** spanning six distinct physical layers and application domains:

| # | Protocol | Domain | Physical Layer & Framing |
| :-: | :--- | :--- | :--- |
| 1 | `rc6_ir` | Consumer IR | Philips RC-6 Mode 0: 36 kHz carrier modulation, Manchester bi-phase, double-width toggle bit |
| 2 | `em4100` | 125 kHz RFID | EM4100 transponder: 64-bit Manchester frame with 9-bit header + 2D row/column even parity |
| 3 | `avr_pdi` | MCU Debug | Microchip/Atmel AVR PDI: 2-wire synchronous 12-bit UART-like frame (1 start + 8 LSB + even parity + 2 stop) |
| 4 | `nes_snes` | Retro Gamepad | Nintendo NES/SNES controller: LATCH pulse + 8-bit clocked serial button readout |
| 5 | `biss_c` | Industrial Encoder | BiSS-C absolute encoder: synchronous MA clock burst + SLO 24-bit data + hardware CRC-6 (`0x03`) |
| 6 | `spacewire` | Aerospace / Spacecraft | ECSS-E-ST-50-12C SpaceWire Data-Strobe (DS): self-clocked 2-wire atomic XOR transitions |

---

## 2. What the Blind Author Got Right

Without seeing a single line of RTL or a single existing `.pasm` / `.ml` protocol:

- **Correct CSR addresses and bitfield layouts** across all six protocols (timers, line coder, CRC engine, pin mux, TX/RX shifters, loop counters). Some of the values written to them needed correcting, as section 3 explains.
- **Correct non-obvious hardware idioms discovered directly from the spec:**
  - **Dummy TX clock burst for RX-only synchronous buses (`nes_snes`, `biss_c`):** Used `CSR_TX_SHIFTER_CTRL = 0x15` to drive clean hardware-paced clock trains while sampling incoming data on `SBB-01` RX. The receive side of both programs needed a fix.
  - **Atomic 2-wire SpaceWire DS transitions (`spacewire`):** Encoded Data and Strobe transitions as single-cycle `PIO_OUT` updates guaranteeing zero simultaneous dual-pin toggles.
  - **Hardware CRC-6 offload (`biss_c`):** Configured `SBB-01` CRC engine for 6-bit polynomial `0x03` directly from `spec/isa_csr.toml`.
  - **36 kHz carrier gating (`rc6_ir`):** Configured `SBB-02` carrier modulator (`CSR_LINE_MOD_CFG`) + Manchester encoder without custom RTL.

---

## 3. Transparent Normalization & Post-Trial Adjustments

To maintain strict scientific honesty, every delta between the blind author's raw output and the final committed OCaml specs in [`compiler/proto-dsl/lib/specs_blind_trial.ml`](../../compiler/proto-dsl/lib/specs_blind_trial.ml) is recorded here:

1. **Mechanical syntax lowering (all 6 protocols):** Because the concrete `.pasm` grammar lives in `docs/specs/SBB-08.md` (outside the 3-doc bundle), the blind author emitted clean pseudo-assembly (`csr_write`, `wait_cond`, etc.) referencing exact `spec/isa_csr.toml` symbols. Lowering those programs into `specs_blind_trial.ml` was mechanical.
2. **Synchronous `ExtPin` RX `auto_arm=0` + 2-stage synchronizer drain (`nes_snes`, `biss_c`):** The blind author initially set `auto_arm=1` (`0x0F` / `0x4F`) in `CSR_RX_SHIFTER_CTRL` and issued `Op_rx_push` immediately after `wait_c ... TxFrameBusy`. On frozen Gate `G1` silicon, `auto_arm=1` waits for a falling start edge on `DESER_IN_PIN`, and the 2-stage input synchronizer needs `4` idle cycles after the final clock edge before `Op_rx_push`. Changing `auto_arm=0` (`0x07` / `0x47`) and adding `4` `Vliw []` (`nop`) cycles made both protocols pass identically on RTL and `4×4` post-P&R `GATES=yes` silicon.
3. **Idle line parking & sample point (`rc6_ir`, `em4100`):** Added explicit idle-LOW line parking in `state_init` and `CSR_TIMER_SAMPLE_PT` initialization so waveform capture begins from a deterministic quiescent state.

Zero RTL lines were modified (`git diff 18493a2 HEAD -- rtl/` remains empty).

---

## 4. Six Documentation Ambiguities Surfaced by the Blind Trial

Running a genuine blind trial uncovered six concrete gaps in the standalone 3-doc bundle that an insider who already knows the RTL would easily overlook:

| # | Area | Ambiguity Reported by Blind Author |
| :-: | :--- | :--- |
| 1 | Assembler Grammar | Exact `.pasm` surface syntax is specified in `docs/specs/SBB-08.md`, not in `compiler/proto-asm/README.md`. |
| 2 | Data-Dependent Multi-Wire TX | No internal `TX_SHIFT_BIT` condition source exists; protocols like SpaceWire DS must either unroll/table-dispatch or drive `PIO_OUT` masks directly. |
| 3 | `CSR_RX_SHIFTER_CTRL` `auto_arm` & Sync Latency | The distinction between asynchronous start-edge `auto_arm=1` and synchronous external-clock `auto_arm=0` (plus 2-stage input synchronizer drain cycles before `Op_rx_push`) is not called out in `spec/isa_csr.toml`. |
| 4 | Timer Reload Convention | Whether `Timer0`/`Timer1` period `N` yields `N` or `N+1` clock cycles per tick is ambiguous without inspecting `sbb05_time.sv`. |
| 5 | Modulator Enable Latching | Exact cycle relationship between writing `CSR_LINE_MOD_CFG` and asserting `line_mod_en`. |
| 6 | Negated FIFO Conditions | Whether `!tx_fifo_empty` is encoded via `cond_inv` or a dedicated `cond_src` code requires cross-checking the VLIW `cond_inv` bit description. |

---

## 5. End-to-End Verification Matrix (Frozen Gate `G1` Silicon)

All six blind-trial protocols are compiled from OCaml `proto-dsl`, certified by both the OCaml static WCET checker and the Lean 4 pure-kernel certifier, verified in self-checking SystemVerilog benches, verified through the black-box Tiny Tapeout pins on both RTL and the `4×4` post-P&R `GATES=yes` netlist, and (where `libsigrokdecode` ships a decoder) independently decoded by `sigrok-cli`:

| Protocol | SRAM Words | OCaml `Timing_cert` | Lean 4 Pure Kernel | SV Self-Checking Bench | `4×4` Post-P&R `GATES=yes` | Independent `sigrok-cli` |
| :--- | :---: | :---: | :---: | :--- | :--- | :--- |
| `rc6_ir` | `20/256` | CERTIFIED (`+22222` clks) | `cert_rc6_ir` | [`tb_rc6_ir.sv`](../../sim/regress/tb_rc6_ir.sv) (PASS) | `test_rc6_ir_gl` (PASS) | `ir_rc6` (PASS: Mode 0 Addr `0x04` Cmd `0x0C`) |
| `em4100` | `21/256` | CERTIFIED (`+128` clks) | `cert_em4100` | [`tb_em4100.sv`](../../sim/regress/tb_em4100.sv) (PASS) | `test_em4100_gl` (PASS) | — (2D parity verified in SV + GL) |
| `avr_pdi` | `26/256` | CERTIFIED (`+50` clks) | `cert_avr_pdi` | [`tb_avr_pdi.sv`](../../sim/regress/tb_avr_pdi.sv) (PASS) | `test_avr_pdi_gl` (PASS) | `avr_pdi` (PASS: `LDS`/`STS` 12-bit frames) |
| `nes_snes` | `34/256` | CERTIFIED (`+600` clks) | `cert_nes_snes` | [`tb_nes_snes.sv`](../../sim/regress/tb_nes_snes.sv) (PASS) | `test_nes_snes_gl` (PASS) | `spi,nes_gamepad` (PASS: buttons `0x5A`) |
| `biss_c` | `32/256` | CERTIFIED (`+50` clks) | `cert_biss_c` | [`tb_biss_c.sv`](../../sim/regress/tb_biss_c.sv) (PASS) | `test_biss_c_gl` (PASS) | — (24-bit SLO + HW CRC-6 `0x20` verified in SV + GL) |
| `spacewire` | `26/256` | CERTIFIED (`+24` clks) | `cert_spacewire` | [`tb_spacewire.sv`](../../sim/regress/tb_spacewire.sv) (PASS) | `test_spacewire_gl` (PASS) | — (0 dual-toggles, DS 10b `0xA5` verified in SV + GL) |

## Follow-up verification of the BiSS-C sample boundary

The original model advanced SLO one edge early. Its expected word incorporated that shift. The [revised sensor model](../../sim/regress/tb_biss_c.sv) drives the first bit on falling MA, checks the complete 24-bit receive word, and checks bit 14 of the tagged status. For payload `0x2A55A` the wire word is `0xA9569F`. The six transmitted check bits are inverted, giving residue `0x02` for the configured shifter. See [BiSS application note 3](https://biss-interface.com/wp-content/uploads/2025/07/BiSS_AN3_appnote_E3en.pdf).

The RTL bench rejects a flip at each of the 24 positions. The [pin-level cocotb test](../../tinytapeout/test/test.py) checks valid, bad last bit, bad first bit and valid again in RTL and on the routed netlist. This supersedes the earlier capture and CRC interpretation above. The test covers the sensor data word, with no encoder startup or control channel.
