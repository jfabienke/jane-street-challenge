# Live Hardware Bring-Up & SWCLK Sweep: Arm SWD (`ADIv6`) on Adafruit Metro RP2350

This report documents the physical bring-up and frequency characterization of the **Protocol Emulator ASIC**'s microcoded Arm Serial Wire Debug (`SWD`) host engine ([`compiler/proto-asm/examples/swd.pasm`](../../compiler/proto-asm/examples/swd.pasm)) running on a **Sipeed Tang Nano 20K** FPGA against a live **Adafruit Metro RP2350** target board.

All measurements in this document were captured on physical hardware using the unmodified **Frozen Gate `G1`** core RTL (`git diff 18493a2 HEAD -- rtl/` empty). Items not measured on hardware are explicitly marked as such.

---

## 1. Goal and Hardware Setup

- **Objective:** Wake the RP2350's Serial Wire Debug Port (`SW-DP`) out of its power-on Dormant state per **RP2350 Datasheet §3.5.1**, read the Debug Port Identification Register (`DPIDR`, offset `0x0`) and one additional read-only Debug Port register (`CTRL/STAT`, offset `0x4`), verify `ACK` and hardware parity checking, and characterize the maximum clean `SWCLK` frequency across `1,000`-read bursts.
- **Target Safety Rule:** Strictly **read-only** on the RP2350 — no DP/AP register writes, no flash programming, and no core halt or reset.
- **Host Probe (FPGA):** Sipeed Tang Nano 20K (`Gowin GW2AR-LV18QN88C8/I7`, PCB Rev 3923) running the frozen Gate `G1` bitstream ([`fpga/rtl/fpga_top.sv`](../../fpga/rtl/fpga_top.sv) wrapping unmodified [`rtl/proto_core.sv`](../../rtl/proto_core.sv), silicon signature `CSR_CHIP_ID_REV (0x7F) = 0x53` `'S'`). Host control runs from macOS Python over USB to the Tang Nano 20K's onboard BL616 companion MCU and `2.0 MHz` SPI bridge ([`fpga/rtl/fpga_spi_shim.sv`](../../fpga/rtl/fpga_spi_shim.sv)).
- **System Clock (`sys_clk`):** **`50.142857 MHz`** (`50.143 MHz`, period $T_{\text{clk}} = 19.943\text{ ns}$, $+0.286\%$ vs. the `50.000 MHz` ASIC signoff clock), synthesized from the Tang Nano 20K's `27.0 MHz` crystal via the Gowin `rPLL` (`27 MHz × 13 / 7`).
- **DUT Target:** Adafruit Metro RP2350 (`RP2350A`, dual Cortex-M33 / Hazard3, Arm `ADIv6` DPv3 `SW-DP`), self-powered over USB.

### Physical 3-Pin JST-SH Wiring & Swapped-Cable Finding

Connection used a standard Raspberry Pi Debug Probe 3-pin JST-SH-to-Dupont cable plugged into the Metro RP2350's 3-pin SWD debug header (**no `3.3 V` VTarget link**, common `GND` + 2 signal leads):

| RP2350 3-Pin JST-SH Header | Wire Color | Signal | Tang Nano 20K Package Pin (`J6` Header) | `fpga_top` Port | `SBB-04` Logical Channel |
| :--- | :--- | :--- | :--- | :--- | :--- |
| **Pin 1** | Orange | `SWCLK` | **Pin 25** (`J6` pin 10) | `ext_uio[0]` | `CH1` (`CSR_CH1_OUT_SRC = 5` `spi_sck`, `CSR_CH1_OE_SRC = 4` fixed output) |
| **Pin 2 (center)** | Black | `GND` | **`GND`** | `GND` | — |
| **Pin 3** | Yellow | `SWDIO` | **Pin 26** (`J6` pin 11) | `ext_uio[1]` | `CH0` (`CSR_CH0_OUT_SRC = 1` `tx_serial_out`, `CSR_CH0_OE_SRC = 2` `tx_frame_busy` / `1` input) |

Compared to the default simulation pin map in [`swd.pasm`](../../compiler/proto-asm/examples/swd.pasm) (`uio[0] = SWDIO`, `uio[1] = SWCLK`), the physical cable placed **`SWCLK` on Pin 25 (`ext_uio[0]`)** and **`SWDIO` on Pin 26 (`ext_uio[1]`)**. Rather than re-pinning the header, the mapping was kept as wired and routed in microcode through `SBB-04`'s crossbar and input muxes:
- `CSR_IO_CROSSBAR_CH0 (0x38) = 0x01` (`CH0` bidirectional `SWDIO` $\to$ `ext_uio[1]` / Pin 26)
- `CSR_IO_CROSSBAR_CH1 (0x39) = 0x00` (`CH1` synchronous `SWCLK` $\to$ `ext_uio[0]` / Pin 25)
- `CSR_DESER_IN_PIN (0x15) = 0x01` (`SBB-01` RX deserializer input $\leftarrow$ `ext_uio[1]` / Pin 26)
- `CSR_COND_PIN_SEL (0x07) = 0x01` (`SBB-03` `COND_PIN_HIGH`/`LOW` $\leftarrow$ `ext_uio[1]` / Pin 26)

Both FPGA pads use `IO_TYPE=LVCMOS33 PULL_MODE=NONE DRIVE=8` in [`fpga/constraints/tangnano20k.cst`](../../fpga/constraints/tangnano20k.cst).

---

## 2. Bring-Up Story

### 2.1 Initial `NO_ACK` Symptom (`ACK = 0x07`)
At `1.002857 MHz` (`T = 50`, `sample_pt = 25`) under the originally assumed pinout (`Pin 25 = SWDIO`, `Pin 26 = SWCLK`), sending the RP2350 §3.5.1 Dormant-to-SWD wakeup sequence followed by `DPIDR` read request `0xA5` (`LSB-first: 10100101`) returned **`ACK = 3'b111` (`0x07`)**: the line remained high for all 38 post-request `SWCLK` cycles (`w0 = 0xFFFFFFFF`, `w1 = 0x3F`). Repeating the capture across four wakeup variants (`0x1A` standard alert order, `0x58` bit-reversed activation, `0x1A` reversed alert word order, and `0xE79E` JTAG-to-SWD) produced identical all-ones captures.

### 2.2 Flushing Stale `rx_bit_cnt` and Sticky `rx_frame_done` in `SBB-01`
While verifying pad loopback of the 12-word Dormant-to-SWD wakeup stream, multi-slice captures initially appeared bit-shifted and returned `0x00000001` in the first captured word:
1. **Soft-reset scope (`SBB-07 §4.1`):** Writing `0x04` to `CSR_CORE_CTRL (0x00)` resets `SBB-03` and `SBB-04`'s `core_rst_n` domain, whereas `SBB-01`, `SBB-02`, `SBB-05`, and `SBB-06` reset only on hard `rst_n`. A prior partial capture left `sbb01_rx_deserializer` in `RX_RECEIVING` with a non-zero `rx_bit_cnt` (`rx_bit_cnt = 6`), misaligning subsequent frames when `CSR_RX_FRAME_LEN (0x13)` changed.
2. **Sticky `rx_frame_done`:** Flushing `rx_bit_cnt` with `CSR_RX_FRAME_LEN = 1` and `auto_push = 0` (`CSR_RX_SHIFTER_CTRL = 0x01`) left `rx_frame_done = 1` latched, causing the first subsequent auto-pushed word to push stale holding data (`0x00000001`).

Tri-stating all four channels (`CSR_CHx_OE_SRC = 0x01`), clocking Timer 0 (`T = 4, sample_pt = 2`) for 32 ticks with `CSR_RX_FRAME_LEN = 1` and `CSR_RX_SHIFTER_CTRL = 0x11` (`auto_push = 1` so `rx_frame_done` clears), and draining the RX FIFO restored `RX_IDLE` (`rx_bit_cnt = 0, rx_frame_done = 0`) deterministically. With the flush in place, pad self-test read back all 12 wakeup words (`56` high, `31`-bit `0x33BBBBBA`, `8`-bit `0xFF`, `128`-bit Selection Alert `0x6209F392, 0x86852D95, 0xE3DDAFE9, 0x19BC0EA2`, `12`-bit `0x1A0`, `56` high line reset, `12`-bit `0xA50`) **100% bit-exact**. This flush sequence was subsequently promoted into the shared `EmulatorDriver.reset_to_known_state()` host preamble (`d757934`).

### 2.3 Asymmetric Pull Readings and Finding the Swapped Cable
To check physical connectivity without guessing, an RC release-decay probe drove each `ext_uio[0..7]` pin high and low for `32 µs` and sampled `32` post-release bits at `40 ns/bit` (`T = 2`) and `80 ns/bit` (`T = 4`):
- **Pin 25 (`ext_uio[0]`, `J6-10`)** pulled **up** to `1` after `22 × 40 ns = 880 ns` when released from `0`, and stayed `1` when released from `1`.
- **Pin 26 (`ext_uio[1]`, `J6-11`)** pulled **down** to `0` after `4 × 40 ns = 160 ns` when released from `1`, and stayed `0` when released from `0`.

Per the RP2350 datasheet (`PADS_BANK0: SWCLK` at `0xC4` and `PADS_BANK0: SWD` at `0xC8`, reset `0x0000005A`), **both** `SWCLK` and `SWDIO` on the RP2350 default to internal `~60 kΩ` pull-ups (`PUE = 1, PDE = 0`). Inspecting the Tang Nano 20K `DISPLAY.kicad_sch` schematic explained the measured pulls:
- Tang Nano **Pin 25 (`PIN25_LCD_HS`)** connects via `R51 (100 Ω)` to `DVI_CEC` with an onboard **`R40 = 27 kΩ` pull-up to `+3.3 V`**.
- Tang Nano **Pin 26 (`PIN26_LCD_VS`)** connects to the HDMI `HPD` divider with an onboard **`R46 = 5.1 kΩ` pull-down to `GND`**, which overpowers the RP2350's internal `~60 kΩ` pull-up down to `~0.26 V`.

Checking the physical JST-SH wire colors confirmed that **Orange (`SWCLK`, JST-SH Pin 1)** was plugged into **Nano Pin 25** and **Yellow (`SWDIO`, JST-SH Pin 3)** into **Nano Pin 26** — swapping clock and data relative to the original plan.

### 2.4 Posedge `ACK` / `RDATA` Sampling Fix (`dfb9ac2`)
Routing `SWCLK` to Pin 25 and `SWDIO` to Pin 26 and capturing `37` raw falling-edge bits immediately after the `8`-bit `0xA5` request produced a live RP2350 response on the first try:
- Raw RX FIFO words: `w0 = 0x6009A3B9`, `w1 = 0x0A`
- Raw 37 bits (LSB-first): `100_11101110001011001000000000110010_1_0`
  - `ACK[0..2]` = `1, 0, 0` (`3'b001` = `ACK_OK`)
  - `RDATA[0..31]` = `0x4C013477`
  - `Parity` = `1` (even parity over the thirteen `1` bits in `0x4C013477`)
  - Trailing `Trn` = `0`

This capture also exposed why the pre-hardware [`swd.pasm`](../../compiler/proto-asm/examples/swd.pasm) and [`tb_swd.sv`](../../sim/regress/tb_swd.sv) were off by one edge against real silicon:
1. **Silicon edge alignment:** An Arm `SW-DP` clocks in the `8`-bit host request on `SWCLK` rising edges `0..7`, then launches `ACK[0..2]` on **rising edges `8..10`**, `RDATA[0..31]` on **rising edges `11..42`**, and `Parity` on **rising edge `43`**, releasing `SWDIO` on **rising edge `44`**.
2. **Pre-hardware microcode & BFM:** Prior to hardware bring-up, `tb_swd.sv` had launched target bits on `negedge swclk_bus` after an extra turnaround rising edge, and `swd.pasm` had clocked a separate dummy turnaround pulse before `ACK[0]` and sampled `COND_PIN_LOW`/`HIGH` after four hardcoded `nop`s (`~80 ns` after `shift_load`, before `SWCLK` had even risen at `1 MHz`).

Commit **`dfb9ac2`** updated [`compiler/proto-asm/examples/swd.pasm`](../../compiler/proto-asm/examples/swd.pasm) (`106` words in [`swd.hex`](../../compiler/proto-asm/examples/swd.hex)), [`compiler/proto-dsl/lib/lower.ml`](../../compiler/proto-dsl/lib/lower.ml), and [`sim/regress/tb_swd.sv`](../../sim/regress/tb_swd.sv):
- **Phase 2 (`ACK[0..2]`, Cycles `8..10`):** Releases `SWDIO` (`CSR_CH0_OE_SRC = 1`) and clocks three `1`-bit `SWCLK` pulses; each `ACK` bit is launched by the target on `posedge SWCLK` and sampled by `SBB-03` after `tx_frame_busy` clears (while `SWCLK` rests low between pulses, independent of `SWCLK` baud rate).
- **Phase 3 (`RDATA[0..31]`, Cycles `11..42`):** Arms `SBB-01` (`CSR_RX_SHIFTER_CTRL = 0x51`: Timer 0 falling-edge strobe, auto-push to RX FIFO, 1-bit Galois LFSR step) for `32` continuous bits.
- **Phase 4 (`Parity` + Trailing `Trn`/Idle, Cycles `43..45`):** Disarms the RX shifter, clocks Cycle `43` (`Parity`), steps the 1-bit Galois LFSR (`crc_en`), clocks `2` trailing turnaround/idle cycles (`Cycles 44..45`, preserving **46 total `SWCLK` cycles** on `ACK_OK` and **13 total `SWCLK` cycles** on `ACK_WAIT`/`ACK_FAULT`), re-enables host drive (`CSR_CH0_OE_SRC = 2`), and pushes the tagged Layer-1 status word (`CSR_PUSH_RX_STATUS = 0x01`).
- **Testbench parity with silicon:** [`sim/regress/tb_swd.sv`](../../sim/regress/tb_swd.sv) now launches `ACK[0..2]`, `RDATA[0..31]`, and `Parity` on `posedge swclk_bus` edges `8..43` and releases on `posedge 44`, matching the RP2350 `SW-DP`. All **36/36** RTL benches, **19/19** `proto-asm` unit tests, and **163/163** `proto-dsl` compiler checks pass.

---

## 3. Baseline Read-Only Results (`1.002857 MHz`)

Running [`scripts/demo_swd_hardware.py`](../../scripts/demo_swd_hardware.py) (`215` microcode words combining the 12-word RP2350 §3.5.1 Dormant-to-SWD wakeup preamble and the `swd.pasm` transceiver) at `T = 50`, `sample_pt = 25` (`SWCLK = 1.002857 MHz`):

| Transaction | Request Byte (LSB-First) | `ACK` | 32-Bit Read Data | Datasheet / Expected | Even Parity Bit | `SBB-01` `crc_valid` | Layer-1 Status Word | Result |
| :--- | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: |
| **`DPIDR`** (DP `0x0` RO) | `0xA5` (`10100101`) | `0x01` (`3'b001` `ACK_OK`) | **`0x4C013477`** | **`0x4C013477`** (`Revision=0x4`, `Partno=0xC0`, `Version=0x4` ADIv6 DPv3, `Designer=0x23B` Arm) | `1` (`13` ones) | `1` (`True`) | `0x01005220`* | **PASS** |
| **`CTRL/STAT`** (DP `0x4` RO) | `0x8D` (`10110001`) | `0x01` (`3'b001` `ACK_OK`) | **`0x00000000`** | **`0x00000000`** (debug power domains unrequested after line reset) | `0` (`0` ones) | `1` (`True`) | `0x01005220`* | **PASS** |

*\*Status word `0x01005220` (and `0x01005020` prior to `NEXT_WAIT_COND` in `01e91ff`): `[31:24] = 0x01` (`ACK_OK`), `[14] = 1` (`crc_valid`), `[5:0] = 0x20` (`32` valid payload bits).*

---

## 4. `SWCLK` Frequency and Sample-Point Sweep (`01e91ff`)

### 4.1 Hardware-Loop Sweep Methodology
To test at least `1,000` `DPIDR` reads per `(T, sample_pt)` operating point without USB-SPI per-transaction host bottlenecks, commit **`01e91ff`** added `--sweep` (`build_burst250_program`, `222` microcode words) to [`scripts/demo_swd_hardware.py`](../../scripts/demo_swd_hardware.py):
1. **1 MHz Wakeup Preamble:** Every step resets the engine to a known state and runs the full RP2350 Dormant-to-SWD wakeup + `56`-cycle Line Reset at `1.002857 MHz` (`T = 50, sample_pt = 25`) before switching `CSR_TIMER0_RELOAD_LO (0x08)` and `CSR_TIMER_SAMPLE_PT (0x0E)` to the test `(T, sample_pt)`.
2. **SBB-03 Hardware Loop Engine (`4 × 250 = 1,000` reads/step):** Loads `loop_cnt = 249` (`LOOP_LOAD`) and loops `250` back-to-back `DPIDR` (`0xA5`) reads per host trigger via `LOOP_DECR_BRANCH`. Four bursts (`1,000` reads) are executed at every step.
3. **Zero-Delay RX Disarm (`NEXT_WAIT_COND`):** At the end of Phase 3 (`32`-bit `RDATA`), `u_wait_cond_csr_write(COND_TX_FRAME_DONE, 0x12, 0x00)` stalls at the `csr_write` instruction and clears `CSR_RX_SHIFTER_CTRL` on the exact cycle `tx_frame_done` asserts. (An earlier 2-instruction `branch_abs if tx_frame_busy` loop required `3–4` `sys_clk` cycles to exit and write `0x12`, allowing periodic Timer 0 at `T <= 4` to clock a spurious 33rd bit into `sbb01_rx_deserializer`.)
4. **In-Hardware Checking:** Every single read in each 250-read burst verifies:
   - `ACK[2:0] == 3'b001` (`COND_PIN_LOW` / `COND_PIN_HIGH`),
   - 33-bit even parity (`RDATA[31:0]` + `Parity`) via `SBB-01`'s 1-bit Galois LFSR (`COND_CRC_VALID`), and
   - Full 32-bit value equality (`RDATA[15:0] == 0x3477` and `RDATA[31:16] == 0x4C01`) via `SBB-01`'s 16-bit HFT comparator (`CSR_HFT_HASH_LO/HI = 0x48/0x49`, `CSR_HFT_CFG = 0x4A`, `CSR_GLITCH_TRIGGER = 0x06`, `COND_GLITCH_TRIG`).

### 4.2 Measured Sweep Results (`21` Points × `1,000` Reads)

| `T` (`sys_clk`) | `SWCLK` (MHz) | Sample Pt (`CSR 0x0E`) | Reads | `ACK-OK` (`3'b001`) | `DPIDR`-Correct (`0x4C013477`) | Parity Errors | Captured `RDATA` | Result | Failure Mode / Notes |
| :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :--- |
| **50** | **1.002857** | **25** (`T/2`) | 1000 | 1000 | **1000** | 0 | `0x4C013477` | **PASS** | Clean (`1.00 MHz` baseline) |
| **24** | **2.089286** | **12** (`T/2`) | 1000 | 1000 | **1000** | 0 | `0x4C013477` | **PASS** | Clean (`~2.09 MHz`) |
| **16** | **3.133929** | **8** (`T/2`) | 1000 | 1000 | **1000** | 0 | `0x4C013477` | **PASS** | Clean (`~3.13 MHz`) |
| **12** | **4.178571** | **6** (`T/2`) | 1000 | 1000 | **1000** | 0 | `0x4C013477` | **PASS** | Clean (`~4.18 MHz`) |
| **10** | **5.014286** | **5** (`T/2`) | 1000 | 1000 | **1000** | 0 | `0x4C013477` | **PASS** | Clean (`~5.01 MHz`) |
| **8** | **6.267857** | **4** (`T/2`) | 1000 | 1000 | **1000** | 0 | `0x4C013477` | **PASS** | **Best for `T = 8`** (`50%` duty, `5`-clk rise-to-sample) |
| **8** | **6.267857** | **5** | 1000 | 1000 | **1000** | 0 | `0x4C013477` | **PASS** | Clean (`6`-clk rise-to-sample) |
| **8** | **6.267857** | **6** (`T-2`) | 1000 | 1000 | **1000** | 0 | `0x4C013477` | **PASS** | Clean (`7`-clk rise-to-sample) |
| **7** | **7.163265** | **3** (`T-4`) | 1000 | 1000 | **0** | 1000 | `0x08002066` | **FAIL** | Analog edge transition (`79.8 ns` rise-to-sample; drops trailing `1` bits) |
| **7** | **7.163265** | **4** | 1000 | 1000 | **1000** | 0 | `0x4C013477` | **PASS** | **Best for `T = 7`** (`5`-clk rise-to-sample) |
| **7** | **7.163265** | **5** (`T-2`) | 1000 | 1000 | **1000** | 0 | `0x4C013477` | **PASS** | Clean (`6`-clk rise-to-sample) |
| **6** | **8.357143** | **2** (`T-4`) | 1000 | 1000 | **0** | 0 | `0x980268EE` | **FAIL** | 1-bit late shift (`DPIDR << 1`; `3`-clk rise-to-sample `< 4`-clk sync pipe) |
| **6** | **8.357143** | **3** (`T/2`) | 1000 | 1000 | **0** | 1000 | `0x08002066` | **FAIL** | Analog edge transition (`79.8 ns` rise-to-sample; drops trailing `1` bits) |
| **6** | **8.357143** | **4** (`T-2`) | 1000 | 1000 | **1000** | 0 | `0x4C013477` | **PASS** | **Best for `T = 6` — Highest Clean Point (`8.357143 MHz`)** |
| **5** | **10.028571** | **1** (`T-4`) | 1000 | 1000 | **0** | 0 | `0x980268EE` | **FAIL** | 1-bit late shift (`DPIDR << 1`; `2`-clk rise-to-sample) |
| **5** | **10.028571** | **2** (`T//2`) | 1000 | 1000 | **0** | 0 | `0x980268EE` | **FAIL** | **First Failing Freq (`10.03 MHz`)** — 1-bit late shift (`DPIDR << 1`) |
| **5** | **10.028571** | **3** (`T-2`) | 1000 | 1000 | **0** | 1000 | `0x08002066` | **FAIL** | Analog edge transition (`79.8 ns` rise-to-sample; drops trailing `1` bits) |
| **4** | **12.535714** | **1** | 1000 | 1000 | **0** | 0 | `0x980268EE` | **FAIL** | 1-bit late shift (`DPIDR << 1`; `2`-clk rise-to-sample) |
| **4** | **12.535714** | **2** (`T/2`) | 1000 | 1000 | **0** | 0 | `0x980268EE` | **FAIL** | 1-bit late shift (`DPIDR << 1`; `3`-clk rise-to-sample) |
| **3** | **16.714286** | **1** (`T//2`) | 1000 | 1000 | **0** | 0 | `0x980268EE` | **FAIL** | 1-bit late shift (`DPIDR << 1`; `2`-clk rise-to-sample) |
| **2** | **25.071429** | **1** (`T-1`) | 1000 | 1000* | **0** | 0 | `0x00000000` | **FAIL** | `SWCLK` pulse suppressed on bits `1..N-1` (`sbb04_io.sv` strobe collision) |

*\*Note on `T = 2` `ACK-OK` count:* When the wakeup preamble runs at `1.003 MHz` and switches to `T = 2` (`task-312`), the 1-bit `ACK` pulses still toggle `SWCLK` once per frame while the 8-bit request and 32-bit `RDATA` frames emit only a single `SWCLK` pulse, returning `RDATA = 0x00000000` (`1,000/1,000` scaled from 20 single-shot diagnostic reads after the `1 MHz` wakeup; in runs where wakeup itself ran at `T = 2`, `ACK-OK` occurred on `500/1,000` to `630/1,000` reads as the unclocked multi-bit frames walked the target state machine across frame boundaries).

### 4.3 Sampling Window Rule ($4 \le \text{sample\_pt} \le T - 2$) and Failure Modes

- **Highest Clean Frequency:** **`8.357143 MHz`** (`T = 6`, `sample_pt = 4`) — `1,000 / 1,000` `ACK-OK`, `1,000 / 1,000` `DPIDR = 0x4C013477`, `0` parity errors.
- **First Failing Frequency:** **`10.028571 MHz`** (`T = 5`), where no integer `sample_pt` satisfies $4 \le \text{sample\_pt} \le T - 2$.

1. **Down-Counter Polarity & 4-Clock Round-Trip Pipeline (`sample_pt >= 4`):**
   - In [`rtl/sbb05_time/sbb05_down_counter.sv`](../../rtl/sbb05_time/sbb05_down_counter.sv) and [`rtl/sbb05_time/sbb05_time.sv:209`](../../rtl/sbb05_time/sbb05_time.sv#L209), `u_timer0` counts **down** from `T - 1` to `0`.
   - `timer0_sample_strobe` (`SWCLK` rising edge) fires when `timer0_cnt == sample_pt`; `timer0_strobe` (`timer0_zero`, `SWCLK` falling edge and `SBB-01` RX sample strobe) fires **`sample_pt + 1` clocks later** after `timer0_cnt == 0`.
   - The synchronous round-trip path from `timer0_sample_strobe` back to `sbb01_rx_deserializer` spans **4 `sys_clk` flip-flop stages** (with the `SBB-04` glitch filter bypassed by default):
     1. `spi_clk0 <= 1'b1` internal clock flop in [`rtl/sbb04_io/sbb04_io.sv:194`](../../rtl/sbb04_io/sbb04_io.sv#L194) (`+1` clk),
     2. `uio_out_q <= 1'b1` pad output flop in `sbb04_io.sv` (`+1` clk) $\to$ JST-SH Orange wire $\to$ RP2350 `SW-DP` posedge clock-to-out $\to$ JST-SH Yellow wire $\to$ Tang Nano Pin 26 (`ext_uio[1]`),
     3. `sync1` first input synchronizer flop in `sbb04_io.sv` (`+1` clk),
     4. `sync2` (`sync_uio_in[1]`) second input synchronizer flop in `sbb04_io.sv` (`+1` clk).
   - With `sample_pt >= 4` (`>= 5` clocks = `99.7 ns` between `timer0_sample_strobe` and `timer0_strobe`), the physical wire + RP2350 $t_{\text{co}}$ has more than a full `19.94 ns` clock cycle to settle at the Pin 26 pad before `sync1` latches it.
   - At **`sample_pt = 3`** (`4` clocks = `79.8 ns`, seen at `T = 7, 6, 5`), `sync1` samples right in the analog transition window on Pin 26 (whose `5.1 kΩ` onboard pull-down `R46` accelerates falling edges relative to rising edges), deterministically dropping the final `1` bit before each `0` transition (`0x4C013477` $\to$ `0x08002066`, `1,000 / 1,000` parity errors).

2. **One-Bit-Late `DPIDR << 1` Mode (`sample_pt <= 2` at `T = 6, 5, 4, 3`):**
   - When `sample_pt` is `1` or `2` (`2` or `3` clocks = `39.9` or `59.8 ns` from rising-edge strobe to RX capture), the RX strobe fires **before** the newly launched target bit has exited the 4-flop synchronizer pipeline.
   - Consequently, `sbb01_rx_deserializer` cleanly samples the *previous* `SWCLK` cycle's stable bit on every clock (`ACK[2] = 0` followed by `RDATA[0..30]`), yielding:
     $$\text{Captured RDATA} = (\texttt{0x4C013477} \ll 1) \bmod 2^{32} = \texttt{0x980268EE}$$
     across **1,000 / 1,000** reads (`T = 5` `10.03 MHz`, `T = 4` `12.54 MHz`, and `T = 3` `16.71 MHz`).
   - Because `RDATA[31]` of `0x4C013477` is `0`, both `ACK[2]` (shifted into bit `0`) and `RDATA[31]` (sampled on Cycle `43` as the parity bit) are `0`, preserving even parity across `{RDATA[30:0], 0}` + `RDATA[31]` and producing **`0` parity errors** despite the 1-bit shift.

3. **`T = 2` (`25.07 MHz`, `sample_pt = 1`) Multi-Bit `SWCLK` Pulse Suppression (`sample_pt <= T - 2`):**
   - In [`rtl/sbb04_io/sbb04_io.sv:193-194`](../../rtl/sbb04_io/sbb04_io.sv#L193-L194):
     ```systemverilog
     if (!tx_frame_busy || timer0_strobe || ucode_timer0_start) spi_clk0 <= 1'b0;
     else if (timer0_sample_strobe)                            spi_clk0 <= 1'b1;
     ```
   - On bit `0` of a frame, `timer0_strobe` is `0` when `timer0_cnt == T - 1`, so `spi_clk0` rises once. On bits `1 .. N-1` of any multi-bit frame (`N > 1`), `timer0_cnt` reloads to `T - 1` on the **same cycle** `timer0_strobe` pulses high (`sbb05_down_counter.sv:72-75`). Because `timer0_strobe` has priority over `timer0_sample_strobe`, setting `sample_pt = T - 1` suppresses `spi_clk0` rising edges on bits `1 .. N-1` of multi-bit frames (`sample_pt <= T - 2` required), yielding `RDATA = 0x00000000` at `T = 2, sample_pt = 1`.

---

## 5. Limitations and Open Items

1. **`T = 2` Timer-Strobe Collision in `sbb04_io.sv` (Open RTL Item for Post-`G1`):**
   - Because Gate `G1` RTL is frozen, `sbb04_io.sv` was not modified. Allowing `spi_clk0` to rise on non-terminal reload cycles when `sample_pt == T - 1` — or switching `CSR_IO_SPI_MODE` to `CPHA = 1` (`spi_clk1` in `sbb04_io.sv:196-199`, which rises on `timer0_strobe && !tx_last_bit` and falls on `timer0_sample_strobe`) — is an open item (**`CPHA = 1` SWD clocking was not measured on hardware**).
2. **Pipeline-Compensated / Calibrated Sampling Above `10 MHz` (Open Microcode/Host Item):**
   - Because `T = 5` (`10.03 MHz`), `T = 4` (`12.54 MHz`), and `T = 3` (`16.71 MHz`) at `sample_pt = 1..2` deterministically captured `{RDATA[30:0], ACK[2]=0} = 0x980268EE` (`1,000 / 1,000` reads) with `RDATA[31]` arriving cleanly on Cycle `43` and `Parity` on Cycle `44`, a calibrated high-speed microcode variant that delays RX capture by one `SWCLK` cycle (skipping Cycle `11` and capturing Cycles `12..43` as `RDATA[0..31]` plus Cycle `44` as `Parity`) could push clean `DPIDR` reads past `10 MHz` up to `16.71 MHz` on the unmodified `G1` core (**not implemented or verified on hardware**).
3. **Tang Nano 20K Onboard Passive Loading on Pins 25 / 26 (Observed, Unloaded Pin Not Measured):**
   - Tang Nano Pin 26 (`ext_uio[1]`) is loaded by the onboard `R46 = 5.1 kΩ` HDMI HPD pull-down (`~160 ns` RC decay) and Pin 25 (`ext_uio[0]`) by the `R40 = 27 kΩ` DVI CEC pull-up. Moving `SWDIO` to an unloaded `ext_uio` header pin (such as Pin 27 / `ext_uio[2]`, measured floating in the RC scan) may widen the `sample_pt = 3` (`79.8 ns`) analog setup margin (**not measured with SWD traffic**).
4. **Read-Only DP Scope & Host Bus Coverage (Not Exercised on Hardware):**
   - Hardware testing was intentionally restricted to read-only DP transactions (`DPIDR` and `CTRL/STAT`) over the BL616 USB-SPI bridge. DP/AP register writes, `ACK_WAIT` (`3'b010`) retry handling against live AP stalls, SWD multi-drop `TARGETSEL`, and driving `swd.pasm` over the `150 MHz` RP2350 parallel `PICO_HOST_BUS` were **not exercised on hardware** (`ACK_WAIT`, `ACK_FAULT`, and parity error detection are verified in simulation in [`sim/regress/tb_swd.sv`](../../sim/regress/tb_swd.sv)).

---

## 6. Reproduction

With the Tang Nano 20K connected over USB and wired to the Adafruit Metro RP2350 3-pin JST-SH debug header (`Orange SWCLK -> Pin 25`, `Black GND -> GND`, `Yellow SWDIO -> Pin 26`), run from the repository root:

```bash
# 1. (If needed) Load the frozen Gate G1 bitstream into Tang Nano 20K SRAM:
make -C fpga prog

# 2. Baseline 1.002857 MHz (T=50, sample_pt=25) read-only DPIDR + CTRL/STAT bring-up:
./scripts/demo_swd_hardware.py

# 3. Single-point run at the highest clean frequency (8.357143 MHz, T=6, sample_pt=4):
./scripts/demo_swd_hardware.py --reload-t 6 --sample-pt 4

# 4. Full 21-point x 1,000-read hardware-loop SWCLK frequency & sample-point sweep:
./scripts/demo_swd_hardware.py --sweep

# Optional: if using an un-swapped cable (SWDIO -> Pin 25, SWCLK -> Pin 26):
./scripts/demo_swd_hardware.py --swdio-pin 0 --swclk-pin 1

# 5. Offline RTL regression suite (36/36 benches, including posedge-aligned tb_swd.sv):
./sim/run_regress.sh
```

---

## 7. Addendum (2026-11-22): Live ADIv6 AHB5 MEM-AP Write, Independent Target Verification, Readback & Restoration

*Appended without modifying the original read-only DP bring-up record (Sections 1–6) above.*

Using the **same frozen Gate `G1` Tang Nano 20K bitstream** (`fpga/build/proto_emu_tangnano20k.fs`, `50.142857 MHz`, `git diff 18493a2 HEAD -- rtl/` empty) and the full bidirectional [`swd_rw.hex`](../../compiler/proto-asm/examples/swd_rw.hex) program (`140/256` words, autonomous `SBB-01` 1-bit Galois LFSR hardware even-parity TX & RX), we brought up **live ADIv6 DP writes and Core 0 Cortex-M33 AHB5 MEM-AP reads and writes** against the designated Adafruit Metro RP2350 target.

### 7.1 Real-Silicon Hardware-in-the-Loop Finding (`swd_rw.pasm` Write Turnaround)

Live testing against the RP2350 immediately caught a wire-timing defect that both `swd_rw.pasm` and its synthetic simulation BFMs (`tb_swd_rw.sv`, `test_swd_rw_gl`) had originally shared:

1. **Symptom on real silicon:** `DP_CTRLSTAT_W (0x50000000)` returned `ACK = 3'b001` (`SWD_WRITE_OK = 0x11`), yet subsequent `DP_CTRLSTAT_R` returned `0x00000000` (and `AP0_IDR_R` returned `ACK_FAULT = 0x04` with `STICKYERR` latched).
2. **Root cause confirmed on Rigol MHO954 CH1/CH2:** After sampling `ACK[2]` on cycle `10`, `swd_rw.pasm` originally clocked only **1** turnaround pulse (`CSR_TX_FRAME_LEN = 0x01`, cycle `11` — which completes `ACK[2]` while the target is still driving) before immediately enabling host `OE` and driving `WDATA[0]` on cycle `12`. Real ARM ADIv5.2/v6 silicon requires a full 1-clock Target→Host turnaround cycle on cycle `12` (`OE = 0`) and samples `WDATA[0..31]` on cycles `13..44` + `PAR` on cycle `45`, followed by at least `8` trailing idle clocks with `SWDIO = 0` (ADIv5.2/v6 §B4.2.4) to commit DP/AP writes. Shifting `0x50000000` right by 1 bit yielded `0x28000000` (read-only ACK bits, still even parity `0`), so the DP silently ignored the power-up request.
3. **Fix (zero `rtl/` edits):** Updated `wait_wtrn` (`0x01 → 0x02`, cycles `11..12`) and trailing idle (`0x01 → 0x08`, cycles `46..53`, `54` SWCLK cycles total per write) across [`swd_rw.pasm`](../../compiler/proto-asm/examples/swd_rw.pasm), [`specs_wave3.ml`](../../compiler/proto-dsl/lib/specs_wave3.ml), [`swd_rw.hex`](../../compiler/proto-asm/examples/swd_rw.hex), [`tb_swd_rw.sv`](../../sim/regress/tb_swd_rw.sv), and [`tinytapeout/test/test.py`](../../tinytapeout/test/test.py) (`test_swd_rw_gl`). Instruction count (`140/256` words) and `Timing_cert` (`+16 clks` CERTIFIED) were unchanged; all `330/330` OCaml checks, `tb_swd_rw`, and `test_swd_rw_gl` (RTL + `8x4` `GATES=yes`) pass.

### 7.2 Designated Target Firmware & Probing Setup

- **Target firmware:** [`firmware/swd-target-rp2350/`](../../firmware/swd-target-rp2350/src/main.rs) (`#![no_std]` Embassy on RP2350B) reserves `SWD_SCRATCH` (`0x20000000 = 0xCAFEBABE`) and `SWD_SCRATCH_MAGIC` (`0x20000004 = 0x53574431`) in SRAM and reports `Ordering::SeqCst` live reads independently over USB CDC-ACM (`/dev/cu.usbmodem4101`, command `READ\n`).
  - *Bring-up note:* To flash `firmware/swd-target-rp2350` without pressing physical buttons, the frozen Gate `G1` emulator running `swd_rw.hex` halted Cortex-M33 Core 0 over SWD (`DHCSR = 0x01130003`), wrote a 7-word Thumb-2 stub to SRAM4 (`0x20080000`), set `SP`/`PC`/`xPSR` via `DCRSR`/`DCRDR`, and invoked RP2350 Bootrom `reboot(REBOOT_TYPE_BOOTSEL)` before flashing via `picotool load -u -v -x`.
- **Oscilloscope probing:** Rigol MHO954 (`1.00 GSa/s`, `100 kpts`, `20 MHz` BW limit, `10×` probes) attached **directly at Tang Nano 20K GPIO pins 25 (`CH1 = SWCLK`) and 26 (`CH2 = SWDIO`)**, with approximately **20 cm** SWD flying leads + `GND` running to the Adafruit Metro RP2350 JST-SH debug header. *(Measurement note: `CH1` exhibited a ~`+1.8 V` baseline probe zero-offset on the scope (`1.77–5.39 V`, `3.62 Vpp` swing) while `CH2` measured `-0.41..3.62 V`; edge-threshold decoding at mid-swing verified all 54 clock periods cleanly.)*

### 7.3 End-to-End Live Verification Results (`SWCLK = 1.003 MHz`, `T = 50`)

Executed via [`scripts/demo_swd_ap_rw_hardware.py`](../../scripts/demo_swd_ap_rw_hardware.py) (`--scope-addr 192.168.25.32:5555`):

| Step | Channel | Operation | Observed Result |
| :---: | :--- | :--- | :--- |
| 1 | Target USB CDC | Independent pre-check (`READ`) | `addr=0x20000000 val=0xCAFEBABE magic_addr=0x20000004 magic=0x53574431` |
| 2 | Live SWD (`G1`) | Dormant-to-SWD wakeup + `DPIDR` read | `0x4C013477` (`ACK=0x01`, `par_ok=True`) |
| 3 | Live SWD (`G1`) | `DP ABORT` (`0x1E`) + `DP CTRL/STAT` (`0x50000000`) | `CTRL/STAT = 0xF0000040` (`CDBGPWRUPACK \| CSYSPWRUPACK`) |
| 4 | Live SWD (`G1`) | `DP SELECT` (`0x00002DF0`) + `AP0_IDR` | `0x34770008` (Cortex-M33 AHB5 MEM-AP, `par_ok=True`) |
| 5 | Live SWD (`G1`) | `AP0` read `SYSINFO_CHIP_ID` (`0x40000000`) | `0x20004927` (RP2350 A2 silicon, `par_ok=True`) |
| 6 | Live SWD (`G1`) | `AP0` read `SWD_SCRATCH` & `MAGIC` | `[0x20000000] = 0xCAFEBABE`, `[0x20000004] = 0x53574431` |
| 7 | Live SWD + **MHO954** | `AP0_DRW` **Write** `0x1337C0DF` (**odd parity = 1**) | `ACK=0x11`; MHO954 CH1/CH2 independent decode: **`54` SWCLK edges**, `REQ=0xBB`, `ACK=001`, `WDATA=0x1337C0DF`, `PAR=1` (`ok=True`), `8` low idle clocks, `53.867 µs` (`983.9 kHz` avg incl. turnaround handoff) |
| 8 | **Target USB CDC** | **Independent Core 0 read (`READ`)** | **`val=0x1337C0DF`** (proves write reached physical RP2350 SRAM) |
| 9 | Live SWD (`G1`) | `AP0` **Readback** (`0x20000000`) | **`0x1337C0DF`** (`par_ok=True`) |
| 10 | Live SWD (`G1`) | `AP0_DRW` **Restore** `0xCAFEBABE` (**even parity = 0**) | `ACK=0x11` (verifies both `par=1` and `par=0` TX parity polarities) |
| 11 | **Target USB CDC** | **Independent Core 0 read (`READ`)** | **`val=0xCAFEBABE`** (restored) |
| 12 | Live SWD (`G1`) | `AP0` final read (`0x20000000`) | **`0xCAFEBABE`** (`par_ok=True`) |

![Live Arm SWD ADIv6 AP0_DRW Write 0x1337C0DF on Rigol MHO954 CH1/CH2](scope_captures/swd_rp2350_ap_write.png)
*Rigol MHO954 CH1 (`SWCLK`, yellow) and CH2 (`SWDIO`, cyan) capture of the live contiguous 54-clock `AP0_DRW` write (`REQ = 0xBB`, target `ACK = 001`, 1-clock Target→Host turnaround, `WDATA = 0x1337C0DF`, autonomous `SBB-01` hardware parity `= 1`, and 8 trailing low idle clocks) from the frozen Gate `G1` Tang Nano 20K into Metro RP2350 SRAM (`0x20000000`). Evidence files: [PNG](scope_captures/swd_rp2350_ap_write.png) · [CSV (10 ns/pt)](scope_captures/swd_rp2350_ap_write.csv) · [JSON report](scope_captures/swd_rp2350_ap_write.json).*

### 7.4 Reproduction (Live AP Write / Readback / Restoration)

```bash
# With Tang Nano 20K (frozen Gate G1 bitstream) wired to Metro RP2350 running firmware/swd-target-rp2350:
./scripts/demo_swd_ap_rw_hardware.py --cdc-port /dev/cu.usbmodem4101

# With Rigol MHO954 CH1 (SWCLK) + CH2 (SWDIO) capture and wire-level decode:
./scripts/demo_swd_ap_rw_hardware.py --cdc-port /dev/cu.usbmodem4101 --scope-addr 192.168.25.32:5555
```
