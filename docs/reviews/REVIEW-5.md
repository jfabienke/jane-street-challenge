# Review 5 — RTL Validation of `1f8b4eb` and Corrections Applied

> **Scope:** Independent simulation of the SBB-01 / SBB-03 RTL delivered in commit `1f8b4eb` (Icarus Verilog benches with a modelled synchronous 256×64 SRAM), followed by the corrections applied in this commit.
> **Verdict:** The demo-critical fixes from Review 4 (TX idle level, 8N1 framing, package/contract realignment, error clear, Timer 1 halt) were confirmed. Four new defects were found by simulation and are fixed here; all are covered by self-checking regression benches under `sim/regress/` that fail on the previous RTL and pass on this one.

## 1. Defects found and fixed

| ID | Defect (confirmed by simulation) | Fix | Files |
|---|---|---|---|
| REV5-01 | **`PACE_WAIT` dropped the waiting word and double-dispatched the next one.** `active_ucode` and the `pc_gen` stall were gated on the registered `pace_waiting`, which was still set in the release cycle; the held word was masked exactly when it should execute, then dropped, and the raw SRAM output (already the next word) executed twice with a stale `exec_pc`. | Mask and stall on the combinational `stall_req` only; execute from the hold register in the release cycle and drop it at that edge. `pace_waiting` removed. | `sbb03_seq.sv` |
| REV5-02 | **Hardware traps were level-triggered and ignored while stalled.** With `stuff_err` held N cycles the PC was re-vectored every cycle (handler word executed N times), and a trap arriving during a `PACE_WAIT` stall was lost until the timer expired. | Rising-edge detection on the request, masked while `trapped` until acknowledged (`trap_ack` ← `CSR_IRQ_STATUS[3]` W1C); a hardware trap is taken even when stalled, abandons the held word and flushes the already-fetched next word (one-cycle bubble). Software traps keep delay-slot semantics. | `sbb03_pc_gen.sv`, `sbb03_seq.sv` |
| REV5-03 | **RX CRC auto-step consumed the wrong bit at high bit rates.** `rx_sample_pulse` is registered, so the CRC looked at the live pin one cycle after the sample; at 2 clocks/bit (SPI slave) the hardware CRC-8 of `0xA5` was `0xF6` against `0x72`. | The deserializer registers the sampled bit alongside the pulse (`rx_sampled_bit`); the CRC uses it. | `sbb01_rx_deserializer.sv`, `sbb01_shift.sv` |
| REV5-04 | **RX alignment only for 8/16/24-bit payloads, shift register never cleared.** 8N2 gave `0xB5B58000`, 7N1 `0x556B6B00` (unaligned, with bits of earlier frames). | Shift register cleared at frame start; general right-alignment by `32 − N` for LSB-first, direct for MSB-first, any N in 1..32. | `sbb01_rx_deserializer.sv` |
| REV5-05 | The `instr_word != 0 ? instr_word : decomposed_word` fallback was a testbench convenience in silicon (an all-zero word is a legitimate NOP). | Removed together with the decomposed-field ports; `sbb03_tb.cpp` now packs a real 64-bit word. | `sbb03_seq.sv`, `sim/sbb03_tb.cpp` |
| REV5-06 | CSR bits added by the RTL in `1f8b4eb` were missing from the map. | `CSR_TX_SHIFTER_CTRL[4]` load source, `[5]` TX CRC step, `CSR_RX_SHIFTER_CTRL[6]` RX CRC step, the "0 encodes 32" frame-length convention, `CSR_RX_FRAME_LEN` counting rules, and the single error acknowledge (`CSR_IRQ_STATUS[3]` W1C clears overrun, framing error and `trapped`). | `SBB-07.md`, `SBB-03.md`, `SBB-08.md`, `SBB-01.md` |

## 2. Regression benches (`sim/regress/`, run with `make -C sim regress`)

| Bench | Covers |
|---|---|
| `tb_sbb01_uart.sv` | TX 8N1 wire sequence and idle-high after the frame; RX 8N1, 8N2 and 7N1 right-aligned with no stale bits; framing error latch and clear; overrun with held word preserved; USB SETUP-token CRC-5 residue via `crc_valid`. |
| `tb_sbb01_spi_crc.sv` | Externally clocked RX at 2 core clocks per bit (MSB first, rising-edge sample) with RX CRC auto-step against a software CRC-8 of the sampled bits, three bytes; Timer0-clocked TX with TX CRC auto-step against a software CRC of the transmitted bits. |
| `tb_sbb03_pace_trap.sv` | Modelled synchronous SRAM; every marked word executes exactly once around a `PACE_WAIT` release with correct `exec_pc`; hardware trap on a 3-cycle `stuff_err` level redirects once, flushes one word, handler words execute once, second edge masked, `trap_ack` re-enables; trap taken during a `PACE_WAIT` stall, abandoned word never executes. |

`sim/run_regress.sh` uses Icarus Verilog when present and Verilator (`--binary --timing`) otherwise (`REGRESS_SIM=iverilog|verilator` forces one). Verified under both simulators; on the `1f8b4eb` RTL the three benches fail on exactly REV5-01..04.

## 3. Still open (not changed here)

- `single_step` only echoes into `step_done`; with `core_run = 0` resetting `pc` to 0, pause/resume and single-step are not possible. Decide whether halt means restart (then remove `single_step`) or add a real pause.
- A single CRC LFSR cannot follow TX and RX at the same time; if both auto-steps are enabled TX wins. Firmware enables one side per transfer; document in the DSL or add a second LFSR later.
- Synthesis numbers must be refreshed (`bash synth/run_synth.sh`): the general right-align adds a 32-bit shifter (~150 cells) to SBB-01; SBB-03 loses the 64-bit compare and the extra stall register.
