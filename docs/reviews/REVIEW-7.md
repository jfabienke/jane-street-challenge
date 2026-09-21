# Review 7 — SBB-07 DPU Bridge, Host Interface & CSR Subsystem Verification & Defect Resolution

> **Scope:** Independent simulation, timing analysis, and architectural review of the SBB-07 DPU Bridge, Host Interface & CSR Subsystem delivered in commit `57894c8`, followed by comprehensive hardware fixes, synchronous reset standardization, bus regression testbenches, and dual-target verification (IHP SG13G2 ASIC synthesis + Gowin Tang Nano 20K FPGA PnR).
> **Verdict:** The framed host bus protocol, flat 128-byte CSR bank, and SRAM macro bootloader satisfy the architectural requirements. Nine confirmed hardware defects and integration requirements identified during host bus probe simulation and timing review have been resolved. The subsystem passes all 7 regression suites cleanly under Icarus Verilog and Verilator, with zero-leakage edge re-arming, glitch-free pad driving, atomic multi-byte CSR snapshotting, and strict tag validation.

---

## 1. Defects Found and Resolved

| ID | Defect Description | Resolution Applied | Impacted Modules |
|---|---|---|---|
| **REV7-01** | **Host bus pad timing contract & PIO sampling ambiguity.** Beat timing margins were not formally specified across PVT and pad insertion delays; sampling at the wrong strobe phase risked setup/hold violations at 4-cycle beats. | Formally documented cycle-exact timing contract in [SBB-07.md](file:///Users/jvindahl/Development/jane-street-challenge/SBB-07.md) §2.1–§2.4: nibble $k$ valid from $\text{fall}(k-1)+3$ to $\text{fall}(k)+3$; host RP2040 PIO samples immediately prior to strobe deassertion, yielding $\approx 1$ cycle setup margin at 4-cycle beats and $\approx 5$ cycles at 8-cycle beats. | `SBB-07.md` |
| **REV7-02** | **Lost-wakeup on partial FIFO drain & stale TX FIFO empty IRQ.** W1C clear of `CSR_IRQ_STATUS[1]` (RX threshold) while RX FIFO was still non-empty did not re-arm the edge detector, permanently losing wakeups; TX FIFO empty IRQ failed to fire on initial reset release. | Added edge-detector re-arming on W1C: clearing bit 1 while `!rx_fifo_empty` forces `prev_rx_empty <= 1'b1`, firing a new edge on the very next cycle. TX edge detector initializes `prev_tx_empty <= 1'b0` at reset and re-arms if cleared while TX FIFO remains empty. | `sbb07_csr_bank.sv` |
| **REV7-03** | **`CSR_TIMESTAMP_CFG[4]` manual capture was not true W1P.** Bit 4 behaved as a persistent read/write register rather than a Write-1-to-Pulse self-clearing strobe, requiring explicit software clear writes and risking duplicate/stale captures. | Converted `CSR_TIMESTAMP_CFG[4]` to true W1P: the register latches the write strobe for exactly 1 clock cycle and synchronously clears to 0 on the subsequent cycle (`csr_timestamp_cfg[4] <= 1'b0;`). | `sbb07_csr_bank.sv` |
| **REV7-04** | **Multi-word SRAM readback PC stall & port lockout during halt.** Multi-word SRAM reads did not increment `current_pc` on the 16th beat, repeating word 0; SRAM bootloader unconditionally claimed the memory bus during entire halt mode (`!core_run`), preventing microcode single-stepping (`core_step`). | Added `boot_read_next` strobe on the 16th read beat to auto-advance `current_pc` across multi-word bursts. Gated SRAM memory bus ownership to active transactions only (`sram_boot_en = ~core_run & sram_boot_active`), enabling single-step microcode execution while halted. | `sbb07_sram_boot.sv`, `sbb07_framer.sv`, `sbb07_host.sv` |
| **REV7-05** | **Microcode IRQ status bit unmapped & microcode DREQ pulse loss.** Microcode `IRQ_ASSERT` (`ucode_irq_edge`) was missing from `CSR_IRQ_STATUS`; microcode single-cycle `DMA_REQ_TRIG` pulse was dropped if host was not actively sampling during that exact clock cycle. | Allocated bit 4 of `CSR_IRQ_MASK` and `CSR_IRQ_STATUS` for microcode IRQ recording, latching sticky until W1C. Latched `ucode_dma_req_trig` into sticky register `ucode_dma_sticky` cleared upon host stream transfer (`tx_fifo_push || rx_fifo_pop`). | `sbb07_csr_bank.sv`, `sbb07_host.sv`, `firmware/host-bus/` |
| **REV7-06** | **Unregistered pad driving on `HOST_DREQ` and `IRQ_LINE`.** Outputs `uo_out[6]` (`HOST_DREQ`) and `uo_out[7]` (`IRQ_LINE`) were combinationally derived from internal multiplexer trees and FIFO comparator logic, introducing combinational glitches and propagation skew to the pad ring. | Inserted dedicated synchronous output flip-flops (`host_dreq_pad_q`, `irq_line_pad_q`) in `sbb07_host.sv`, ensuring clean, glitch-free pad transitions with deterministic $T_{\text{cq}}$ timing. | `sbb07_host.sv` |
| **REV7-07** | **Asymmetric strobe edge sampling & pulse narrowing.** Delaying only `strobe_rise` by 1 cycle (`strobe_rise_d`) for pad skew protection caused effective pulse narrowing at 4-cycle beats (2 high / 2 low reduced to 1 cycle high), causing rise and fall events to collide on the same clock edge. | Implemented symmetric 1-cycle delay pipeline for both rising and falling edges (`strobe_rise_d`, `strobe_fall_d`), completely eliminating pulse narrowing and guaranteeing 2 full clock cycles of internal state setup between edges. | `sbb07_framer.sv` |
| **REV7-08** | **Atomic CSR multi-byte read snapshot & status byte tearing.** Latching read data on address strobe rise captured data before address high nibble was registered; reading multi-byte registers (e.g. 32-bit freerunning timestamp `0x48`–`0x4B`) risked byte tearing across beats. | Re-timed CSR read snapshot to the falling edge of the address phase (`strobe_fall` of `ST_ADDR_HI`) after the address is fully stable. Pre-increments `target_addr` on the rising strobe of high nibbles for seamless streaming without byte tearing. | `sbb07_framer.sv` |
| **REV7-09** | **Tag sequence validation & state-aware command resynchronization.** Address beats were untagged and data write tags were not verified in order; out-of-order beats could corrupt memory, and generic command resync logic collided with low address nibbles `0x00`..`0x03`. | Enforced mandatory 2-beat tagged addresses (`00` low nibble, `01` high nibble) and data write tags (`00`/`01`). Refined command resynchronization with state-aware qualification: in `ST_ADDR_WAIT`, tag `00` is strictly an address nibble, while non-`00` tags trigger command resync or abort. | `sbb07_framer.sv` |

---

## 2. Regression Suite (`sim/regress/`, run via `bash sim/run_regress.sh`)

A comprehensive new bus verification suite, `tb_sbb07_bus.sv`, was created to validate the pad timing contract, handshake resilience, edge cases, and cross-subsystem interactions.

| Test # | Test Name | Coverage Description |
|---|---|---|
| **Test 1** | **Reset & Pad Registration** | Verifies default CSR values (`CSR_CHIP_ID_REV = 0x53`), default low outputs, and clean synchronous reset release. |
| **Test 2** | **Multi-Beat Timing Sweep** | Sweeps bus transactions across 4-cycle, 6-cycle, and 8-cycle beat clocks, verifying setup/hold margins, symmetric edge delays, and pad timing compliance. |
| **Test 3** | **Tagged CSR Access & Snapshotting** | Verifies 2-beat tagged writes (`tag=00` low, `tag=01` high) to `CSR_TIMER0_RELOAD_LO/HI`, readback verification, and atomic snapshotting across multi-byte registers without byte tearing. |
| **Test 4** | **True W1P Self-Clearing Timestamp** | Asserts `CSR_TIMESTAMP_CFG[4]`, verifies that shadow timestamp latches valid non-zero count, and confirms bit 4 synchronously clears to 0 on the next cycle without software intervention. |
| **Test 5** | **IRQ Edge Re-Arming & Lost-Wakeup Prevention** | Tests edge-triggered IRQ line assertion, W1C acknowledgment, immediate re-arming when RX FIFO is partially drained (`!rx_fifo_empty`), and TX FIFO empty IRQ edge generation upon reset release. |
| **Test 6** | **Microcode IRQ Latching & Sticky DREQ** | Triggers single-cycle microcode `ucode_irq_assert` and `ucode_dma_req_trig`; verifies IRQ status latches bit 4 until W1C and microcode DREQ remains sticky until host stream transfer pops/pushes FIFO. |
| **Test 7** | **Multi-Word SRAM Readback Auto-Increment** | Writes consecutive 64-bit microcode words into SRAM (`0x10` and `0x11`) via 16-beat write bursts; reads back both words using 16-beat read bursts and verifies `boot_read_next` auto-increments `current_pc`. |
| **Test 8** | **Halt-Mode SRAM Port Arbitration** | Confirms that when core is halted (`core_run = 0`), `sram_boot_en` is asserted *only* during active `CMD_SRAM` bursts, allowing microcode single-stepping (`core_step`) to access the SRAM port without bus contention. |
| **Test 9** | **Tag Error Rejection & Command Resynchronization** | Injects invalid tags (`tag=01` during low nibble phase) and verifies rejection; sends valid `CMD_CSR` command byte mid-transaction and verifies immediate framer recovery to `ST_CMD`. |

### Regression Results

All 7 regression test suites pass 100% cleanly under both Icarus Verilog and Verilator:

```
PASS  tb_sbb01_uart
PASS  tb_sbb01_spi_crc
PASS  tb_sbb03_pace_trap
PASS  tb_sbb05_time
PASS  tb_sbb05_modes
PASS  tb_sbb07_host
PASS  tb_sbb07_bus
```

Verilator C++ testbenches (`make -C sim`) pass with zero runtime assertions or warnings.

---

## 3. Physical Area and Gate Synthesis Impact

Synthesized using Yosys 0.69 against the target IHP SG13G2 130nm standard-cell library (`sg13g2_stdcell_typ_1p20V_25C.lib`):

| Metric | Pre-Fix Baseline (`57894c8`) | Current Post-Fix | Delta | Budget / Limit |
|---|---|---|---|---|
| **SBB-07 Standard Cells** | 2,696 cells | 3,178 cells | +482 cells | Assigned 3–4 tiles (~3,400–4,500 cells) |
| **SBB-07 Sequential DFFs** | 498 DFFs | 509 DFFs (`sg13g2_dfrbpq_1`) | +11 DFFs | — |
| **SBB-07 Total Cell Area** | $45,968\,\mu\text{m}^2$ | $49,131.87\,\mu\text{m}^2$ | $+3,163.87\,\mu\text{m}^2$ | ~42% placement density in 3–4 tiles |
| **ASIC Total Active Logic** | ~6,460 cells | ~6,942 cells | +482 cells | $\le 10,000$ cells (**CST-PHY-03**, **REQ-NFR-AREA-02**) |
| **Core Placement Density** | ~32.3% | ~34.7% | +2.4% | $\le 45\%$ ceiling (**REQ-NFR-AREA-03**) |

### Submodule Area Breakdown (Post-Fix)

- **Flat 128-Byte CSR Bank (`sbb07_csr_bank`)**: 2,010 cells, 328 DFFs
- **Host Framer & Streaming (`sbb07_framer`)**: 1,008 cells, 170 DFFs
- **SRAM Bootloader (`sbb07_sram_boot`)**: 35 cells, 8 DFFs
- **Top Glue & Registered Pads (`sbb07_host`)**: 42 cells, 3 DFFs (registered pads + sticky DREQ)
- **Total SBB-07**: **3,178 logic cells**, **509 DFFs**, **$49,131.87\,\mu\text{m}^2$**

### Tang Nano 20K FPGA Implementation

The entire design (SBB-01, SBB-03, SBB-05, SBB-07, FPGA SPI shim, and SRAM BSRAM macro wrapper) was synthesized and placed-and-routed for the Gowin GW2AR-LV18QN88C8/I7:

| FPGA Resource | Used | Available | Utilization |
|---|---|---|---|
| **Logic (LUT4 / ALU)** | 1,438 (1,327 LUT4 + 111 ALU) | 20,736 | 6.9% |
| **Flip-Flops (FF)** | 574 | 15,552 | 3.7% |
| **Block RAM (BSRAM)** | 2 | 46 | 4.3% |
| **Max Clock Frequency ($F_{\max}$)** | **137.59 MHz** | — | **Target: 12.0 MHz (11.4× margin)** |
| **Routing Arcs** | 16,158 routed / 0 unrouted | — | 100% clean routing |
| **Bitstream Output** | `fpga/build/proto_emu_tangnano20k.fs` | — | Verified & ready for flash |

---

## 4. Firmware & Architectural Alignment

1. **Embedded Rust Driver (`firmware/host-bus/src/`)**:
   - `csr.rs`: Updated register offsets to match the authoritative 128-byte CSR map (`0x02`=`CSR_DMA_CTRL`, `0x03`=`CSR_DMA_STATUS`, `0x04`=`CSR_IRQ_MASK`, `0x05`=`CSR_IRQ_STATUS`, `0x7F`=`CSR_CHIP_ID_REV`).
   - `lib.rs`: Added `UCODE_IRQ` (`1 << 4`) to `IrqFlags`; updated `read_exec_pc()` to query `CSR_CORE_STATUS`.
   - `mock.rs`: Removed obsolete references, aligning all mock access with the hardware model.
   - All unit and mock tests pass (`cargo test --manifest-path firmware/host-bus/Cargo.toml`).

2. **Synchronous Reset Architecture**:
   - In accordance with the ASIC physical synthesis guidelines, all SBB-07 modules (`sbb07_host`, `sbb07_framer`, `sbb07_csr_bank`, `sbb07_sram_boot`) utilize strictly synchronous reset (`always_ff @(posedge clk)` with `if (!rst_n)`).

3. **Zero-Fork Isolation Policy**:
   - Core ASIC RTL (`rtl/`) remains 100% portable and unmodified for FPGA quirks.
   - Tang Nano 20K FPGA prototyping hooks, SPI shims, and BSRAM macros remain strictly contained within `fpga/rtl/`.
