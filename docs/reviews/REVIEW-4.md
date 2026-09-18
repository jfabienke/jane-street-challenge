# Review 4 — Validation of Release 2.3 and Corrections Applied in Release 2.4

> **Scope:** Validation of the Round-3 resolutions (Release 2.3, commit `3dbd6ef`) and the corrections applied directly to the document set for Release 2.4.
> **Verdict:** Release 2.3 closed every structural finding from Reviews 1–3. The items below are consistency slips and missing semantic definitions; none changes the 64-bit word layout, the CSR addresses, or the tile plan. Release 2.4 is declared the **frozen baseline**: further changes should be driven by Yosys/OpenLane results and the FPGA + Pico host-bus prototype, not by further document review.

## 1. Verified as resolved in 2.3

| Round-3 item | Status |
|---|---|
| Independent TX serializer / RX deserializer with separate clock sources | Resolved (SBB-01 §1.1–1.3) |
| Hardware-armed Timer 1 with half-bit initial delay for RX | Resolved (SBB-01 §1.2, SBB-05) |
| External shift clock pin and edge select | Resolved (`CSR_SHIFT_CLK_PIN`, `CSR_SHIFT_CLK_EDGE`) |
| Flat 7-bit CSR space, every multi-byte register byte-addressed | Resolved (SBB-07 §4, SBB-08 `CSR_ADDR[6:0]`) |
| `IMM_DEST` encoding unified with SBB-08 as authority | Resolved (ARS §5.8, ADD §5.1) |
| Latency-matched, sample-point-qualified CAN arbitration comparator | Resolved (SBB-04 §1.4, `CSR_TIMER_SAMPLE_PT`) |
| Branches forbidden in delay slots | Resolved (SBB-08 §3, SBB-09) |
| Host read path, DREQ direction via `CSR_DMA_CTRL.DMA_DIR` | Resolved (SBB-07 §2.3–2.4) |
| Rated RP2040 PLL settings | Resolved (SBB-05 §1.5) |
| Cell totals reconciled | Resolved (SBB sum = ADD/ARS total) |

`tests/oracles/verify_oracles.py` passes 7/7 suites; the oracle constants (USB 0x8005, six-ones stuffing, IEEE 802.3 Manchester polarity) agree with the documents.

## 2. Findings corrected in Release 2.4

| ID | Finding | Correction applied | Files |
|---|---|---|---|
| REV4-01 | ARS REQ-FR-IO-04 still enumerated a different `OUT_SRC`/`OE_SRC` option set than SBB-04/SBB-07 (its list had no line-coder or timer-strobe source, which would disconnect SBB-02 and SPI-master SCK). | ARS now names the sources and cites SBB-04 §1.3 / SBB-07 §4 as the single authority for encodings. | ARS |
| REV4-02 | UART example: `0x06 BRANCH_TARGET=+2` landed on `0x08` (the no-RX path) instead of the RX handler at `0x0A`. | Offset corrected to `+4`; comment shows the arithmetic. | SBB-08 |
| REV4-03 | Relative-offset reference point (branch address vs. delay-slot address) was undefined. | Defined: offsets are measured from the branch word's own address; offset 0 = self, delay slot always at +1. Added as Delay-Slot Rule 0. | SBB-03, SBB-08 |
| REV4-04 | `RX_FRAME_DONE` was polled only after a ~4,340-cycle TX wait; a one-cycle strobe would be missed, and with auto-arm a back-to-back frame would overwrite the unread word. | Added a 32-bit RX holding register; `RX_FRAME_DONE` is sticky and cleared by push; a second completion before the push latches `RX_OVERRUN` without corrupting the held word. Added hardware auto-push (`CSR_RX_SHIFTER_CTRL[4]`) so the RX path can run as a conventional receive peripheral with no microcode per frame. `RX_FIFO_PUSH` remains the manual override. New REQ-FR-DP-06. | SBB-01, SBB-07, SBB-08, ARS |
| REV4-05 | False start bit (line high at mid-bit) had no defined outcome; no framing-error detection. | Abort, halt Timer 1, clear bit counter, re-arm automatically. Optional framing check (`CSR_RX_SHIFTER_CTRL[5]`) latches `RX_FRAMING_ERR` (`CSR_DMA_STATUS[6]`) when the last bit samples low; word still delivered. | SBB-01, SBB-07, ARS |
| REV4-06 | `CSR_CRC_CONFIG` width field regressed to 2 bits ({5, 15/16, 17/21, 32}); 15 vs 16 and 17 vs 21 need distinct LFSR masks. Final-XOR bit had been dropped. | Restored `[4:0]` exact width (1–32), `[5]` reflect-in, `[6]` reflect-out, `[7]` final XOR (needed when generating Ethernet/CAN-FD CRCs). | SBB-07 |
| REV4-07 | Host read path implied a combinational same-cycle response; a same-cycle handshake cannot close across the Tiny Tapeout pad ring (~10 ns clock insertion plus pad delays) at 40–60 MHz. | Read data is registered and valid from the following beat. Host bus defined at a divided beat rate: `HOST_STROBE` held ≥4 core cycles and edge-detected after the synchronizer (12.5 M beats/s × 4 bits = 50 Mbit/s at 50 MHz, more than any Phase 1–3 protocol needs). Divider is a PIO parameter. New REQ-FR-BRG-06 with an FPGA + Pico bench test as its verification artifact. | SBB-07, ARS, ADD |
| REV4-08 | SBB-04 formal property `$onehot0(uio_oe)` forbids driving more than one pin at once, which SPI master (SCK, MOSI, CS) does on every transaction. | Replaced with crossbar-uniqueness properties: no two OE-asserted logical channels may map to the same physical pin. | SBB-04 |
| REV4-09 | `TX_FIFO_POP=1` with `SHIFT_LOAD=1` in the same word had undefined ordering. | Defined load-then-pop: LOAD captures the head as of cycle start, POP advances afterwards. | SBB-01, SBB-08, ARS |
| REV4-10 | `SHIFT_DIR` existed both as microcode bit [53] and `CSR_TX_SHIFTER_CTRL[2]`; `STUFF_EN` both in the word and `CSR_STUFFER_CONFIG[4]`. | Microcode `SHIFT_DIR` governs manual barrel shifts, the CSR bit governs autonomous shifting. Effective stuff enable is the AND of both. | SBB-01, SBB-07, SBB-08 |
| REV4-11 | `TIMER_MODE=10` (fractional) was redundant with `CSR_TIMERx_FRAC`; the example itself used `AUTO_RELOAD` with `FRAC=7`. | Mode `10` reserved (behaves as `01`); fractional stretch applies implicitly in modes `00`/`01` whenever `FRAC ≠ 0`. | SBB-05, SBB-08, ARS |
| REV4-12 | `IMM_DEST=01` writes only the reload low byte; not stated. | Documented, with the note that CAN-FD's 100→10 switch works because both values are < 256. | SBB-08 |
| REV4-13 | Cell totals after adding the RX holding register. | SBB-01 ~960 → ~1,010; total ~4,440 → ~4,490 (~225 cells/tile). Still estimates pending a Yosys run. | SBB-01, ADD, ARS |

## 3. What to do next (not document work)

1. Yosys synthesis of SBB-01 and SBB-03 against the IHP SG13G2 library to replace the two least-trusted cell estimates with numbers.
2. FPGA + Pico bench test of the SBB-07 host bus at the ≥4-cycle beat rate, including the registered read path and `HOST_DREQ` pacing from a PIO program. This is the highest system-level risk in the design.
3. First OpenLane run of an SBB-03 + 256×64 SRAM macro skeleton to surface macro-integration issues early (Tiny Tapeout notes the IHP SRAM flow is still changing).
4. Hand-simulate the SBB-08 UART listing against the ISA once RTL exists; it is the showcase example and must be cycle-exact.
