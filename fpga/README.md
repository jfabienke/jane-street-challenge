# Tang Nano 20K FPGA Target & BL616 Firmware Bridge

This directory contains the Gowin GW2AR-LV18QN88C8/I7 FPGA prototype implementation for the Sipeed Tang Nano 20K development board, integrating the core ASIC RTL with an on-chip BL616 companion MCU SPI bridge.

---

## 1. Architecture & Zero-Fork Strategy

The FPGA implementation maintains a strict **zero-fork policy** with respect to the core ASIC RTL:
- Core engine-lets (`rtl/sbb01_shift`, `rtl/sbb02_line`, `rtl/sbb03_seq`, `rtl/sbb04_io`, `rtl/sbb05_time`, `rtl/sbb06_fifo`, `rtl/sbb07_host`) are imported unmodified via `rtl/proto_core.sv`.
- Target-specific adapters are fully isolated in `fpga/rtl/`:
  - [`fpga_sram_macro.sv`](rtl/fpga_sram_macro.sv): Infers 2 Gowin BSRAM blocks (SPX9) with single-cycle synchronous read semantics matching the IHP SRAM macro.
  - [`fpga_spi_shim.sv`](rtl/fpga_spi_shim.sv): Translates BL616 SPI slave frames into cycle-exact 16-wire SBB-07 host bus beats (`ui_in[7:0]` / `uo_out[7:0]`) with $\ge 4$-cycle beat pacing.
  - [`fpga_top.sv`](rtl/fpga_top.sv): Top-level wrapper instantiating a Gowin `rPLL` (`27 MHz * 13 / 7 = 50.143 MHz` `sys_clk` matching the 50 MHz ASIC reference clock) and mapping pins to Tang Nano 20K package pins, diagnostic LEDs, and external headers.

---

## 2. Operational Constraints & Physical Considerations

### 2.1 System Clock (`rPLL` 50.143 MHz) & SPI Clock Synchronization (6.0 MHz Max SCLK)
- `fpga_top` synthesizes `sys_clk = 50.142857 MHz` ($T_{\text{clk}} \approx 19.94\text{ ns}$, $+0.286\%$ of the 50 MHz ASIC nominal clock) from the 27 MHz onboard crystal using a Gowin `rPLL` (`IDIV_SEL = 6` [$\div 7$, $f_{\text{PFD}} = 3.857\text{ MHz} \in [3, 500]\text{ MHz}$], `FBDIV_SEL = 12` [$\times 13$], `ODIV_SEL = 16` [$f_{\text{VCO}} = 802.29\text{ MHz} \in [500, 1250]\text{ MHz}$], compliant with Gowin DS226 Table 3-20 for `GW2AR-LV18QN88C8/I7`).
- `fpga_spi_shim` synchronizes `spi_sclk`, `spi_cs_n`, and `spi_mosi` into the 50.143 MHz `sys_clk` domain (>25 core clocks per 2.0 MHz SCLK cycle).
- MISO transitions occur on the rising edge of SCLK immediately after MOSI sampling, giving the data signal a full SCLK period (remainder of high time plus the entire low phase) to settle before the master's subsequent rising edge.
- This full-period settling margin eliminates falling-edge setup race conditions, raising the operational ceiling to **6.0 MHz** (standard Mode 0 master sampling on posedge).
- **Embassy Firmware Guidance:** Recommended default SCLK is **2.0 MHz** or **4.0 MHz** for maximum noise immunity on breadboard and PCB traces, with a tested maximum of **6.0 MHz**.

### 2.2 Interrupt Line Routing
- SBB-07's dedicated hardware interrupt line (`uo_out[7]`) is registered synchronously in hardware and routed directly to pin 69 (`uart_txd`).
- Pin 69 is internally wired on the Tang Nano 20K PCB to the BL616 MCU's UART RX pin, allowing Embassy async Rust firmware to attach an asynchronous edge-triggered GPIO interrupt (`IrqFlags`).

### 2.3 TX-Empty Level-Sensitive Status (`CSR_IRQ_STATUS = 0x01`)
- SBB-07's TX empty flag (`CSR_IRQ_STATUS[0]`) behaves as a level-sensitive condition: it re-arms whenever the TX FIFO is empty (identical to standard UART transmit buffer empty flags).
- At power-up and whenever no TX data is queued, `CSR_IRQ_STATUS[0]` is asserted high.
- Firmware drivers should keep `CSR_IRQ_MASK[0]` masked, unmasking it only when data has been queued for transmission. `HostBus::init()` clears latched edge flags and halts the core prior to microcode loading.

### 2.4 Frame Atomicity, Busy Pacing, and OVERRUN Bit (Status Bit 6)
- The SPI status byte carries: `{busy, overrun, 4'b0000, dreq, irq}`:
  - **Bit 7 (`BUSY`):** Asserted while the shim is executing a host-bus transaction (CSR access, SRAM burst write, TX FIFO word write or RX FIFO word read).
  - **Bit 6 (`OVERRUN`):** Sticky error bit asserted if a new command frame arrives while the shim is BUSY.
  - **Bit 1 (`DREQ`):** Direct hardware DREQ signal from the core. With `CSR_DMA_CTRL` = TX (`0x01`) it means the TX FIFO can take a word; with RX (`0x03`), that a received word is waiting. Check it before every TX word (`0x04`) or RX word (`0x05`) command (SBB-07 §2.5).
  - **Bit 0 (`IRQ`):** Direct hardware IRQ signal from the core.
- **Driver Obligation:** The companion firmware driver (`SpiHostBus`) must poll `!busy` (via `wait_ready()`) before issuing each new command frame.
- **Atomic Discard:** If a command frame arrives while BUSY, the shim discards the entire frame until CS is deasserted and latches the sticky `OVERRUN` bit (bit 6). This prevents state corruption and spurious CSR writes from unpaced transfers.

### 2.5 Unambiguous 2-Byte Read Response Protocol (`[status][data]`)
- Every CSR read transaction consists of two frames:
  1. **Request Frame:** Host sends `[0x02, addr]` (`CMD_CSR_READ`, address).
  2. **Response Frame (2 Bytes):** Host transfers `[0x00, 0x00]` and receives `[status, data]`.
     - **Byte 0 (`status`):** Returns `{busy, overrun, 4'b0, dreq, irq}`. The host driver polls until `status[7] == 0` (BUSY de-asserted).
     - **Byte 1 (`data`):** Returns the unambiguous 8-bit CSR value, guaranteed valid whenever `status[7] == 0`.
- This eliminates collisions between the BUSY status bit and valid register data with MSB=1 (e.g. `0x80`..`0x83`).
- **RX FIFO word read (`0x05`):** the same two-frame scheme. The host checks `DREQ` (RX direction), sends `[0x05]`, and the shim runs a `CMD_RX_FIFO` header and 8 read beats, which pop the word from the RX FIFO. The host then transfers `[0x00 x 5]` and receives `[status, w7:0, w15:8, w23:16, w31:24]`, polling until `status[7] == 0`. Any new command discards an unread response.

| Command | Frame | Response |
|---|---|---|
| `0x00` | `[0x00]` status query | `[status]` |
| `0x01` | `[0x01, addr, data]` CSR write | none |
| `0x02` | `[0x02, addr]` CSR read | next frame `[status, data]` |
| `0x03` | `[0x03, pc, w7:0 .. w63:56]` SRAM write | none |
| `0x04` | `[0x04, w7:0 .. w31:24]` TX FIFO word (DREQ, TX) | none |
| `0x05` | `[0x05]` RX FIFO word (DREQ, RX) | next frame `[status, w7:0 .. w31:24]` |

### 2.6 Reset & I/O Pinning
- User button S2 (pin 88, active-high when pressed) passes through a 2-stage synchronizer (`s2_sync`) and is combined with an internal 8-bit power-on-reset shift register (`por_shift`) in `fpga_top.sv` to drive clean synchronous-release `rst_n`.
- **Host-Side Known-State Preamble (`CSR_CORE_CTRL = 0x04` vs. `rst_n`):** Writing `0x04` to `CSR_CORE_CTRL` resets `SBB-03` (sequencer/PC/loops/traps) and `SBB-04`'s `core_rst_n` domain (pin latches, timer/SPI clocks, CAN arbitration), whereas `SBB-01`, `SBB-02`, `SBB-05`, and `SBB-06` reset only on hard `rst_n` (documented in [SBB-07 §4.1](../docs/architecture/SBB-07.md#41-reset-scope-csr_core_ctrl2-soft-reset-0x04-vs-system-rst_n)). Every hardware demo script calls the shared `EmulatorDriver.reset_to_known_state()` preamble in [`scripts/demo_uart_hardware.py`](../scripts/demo_uart_hardware.py) before reconfiguring—tri-stating all four channels (`OE_SRC = 1`), draining the TX FIFO, clocking any mid-frame TX/RX shifter state back to `RX_IDLE`, halting both timers via `TIMER_MODE_HALT`, draining the RX FIFO, and clearing W1C flags.
- External channel pins `ext_uio[7:0]` are routed straight to headers as tri-state pads (`fpga_top` drives each from `uio_out`/`uio_oe`). SBB-04 decides per pad what drives it: after reset only `ext_uio[0]` (Pin 25, TX serializer) is an output and the other seven are inputs, as before; the crossbar, open-drain and pin-latch settings are described in [SBB-04.md](../docs/architecture/SBB-04.md). The header pins have no pull-ups (`PULL_MODE=NONE`), so an open-drain bus (I2C) needs external pull-up resistors.

### 2.7 Staging FIFOs & DMA Verification
- **Confirmed on Live Hardware (Frozen Gate `G1` Bitstream, `50.143 MHz`):** SBB-06's 4-word TX and 4-word 33-bit RX FIFOs (`rtl/sbb06_fifo`, Release 2.5) are confirmed on physical Tang Nano 20K silicon on the frozen Gate `G1` bitstream:
  - **DREQ-paced TX:** `scripts/demo_uart_hardware.py` streams `328/328` bytes at `115200 8N1` (`N = 435, F = 69`) with `CSR_CORE_STATUS = 0x00`.
  - **DREQ-paced RX & Overflow (Pin 25 Pad Read-Back):** Confirmed on live silicon using **Pin 25 (`ext_uio[0]`) physical `IOBUF` pad read-back (`CSR_DESER_IN_PIN = 0`), not an external Pin 25 → Pin 26 jumper loopback**: `52/52` bytes received intact and in order via SPI shim command `0x05` (`CSR_DMA_STATUS = 0x00`), followed by a 6-frame unread burst that kept the oldest 4 bytes (`b'ABCD'`, `rx_occ = 4`, `rx_overrun = 1`) and cleared cleanly via F1 read-then-W1C (`CSR_IRQ_STATUS = 0x08`).
- **External Jumper / UART Adapter Option:** `scripts/demo_uart_rx_hardware.py` defaults to an external jumper from Pin 25 (`ext_uio[0]`) to Pin 26 (`ext_uio[1]`), or a USB-UART TX on Pin 26 via `--tx-port` (Pin 26 has `PULL_MODE=NONE`, so keep it driven). The external-jumper sequence also runs on `fpga_top` in simulation as [`sim/regress/tb_fpga_uart_loopback.sv`](../sim/regress/tb_fpga_uart_loopback.sv).

### 2.8 RP2040 / RP2350 Parallel Host-Bus Target (`PICO_HOST_BUS`)

The [Pico 2 firmware and pin map](../firmware/pico-bridge/) use a separate
`_pico` bitstream and a dual-clock RTL replay. The UART loopback and Wing V3
ARP responder still require a physical parallel-bus test.

- Defining `` `PICO_HOST_BUS `` bypasses the BL616 SPI shim and routes SBB-07's 16-wire parallel host bus (`pico_ui_in[7:0]`, `pico_uo_out[5:0]`, plus `HOST_DREQ`/`IRQ_LINE` on pins 19–20) directly to collision-free J3/J4 header pins via [`constraints/tangnano20k_pico.cst`](constraints/tangnano20k_pico.cst).
- Dual-clock timing is verified both for RP2040 PIO (`125 MHz`) in [`sim/regress/tb_pico_host_bus_latency.sv`](../sim/regress/tb_pico_host_bus_latency.sv) (`1.276 µs/word`, `783.7 kwords/s`, `2.392 µs` IRQ-to-CAN sync) and for **Adafruit Metro RP2350 PIO (`150 MHz`, divider `766/256`)** in [`sim/regress/tb_rp2350_pio_can.sv`](../sim/regress/tb_rp2350_pio_can.sv), which streams the 5th CAN word (`tail_word`) in **`2.28 µs`** after `RUN` and verifies full-rate **`501.4 kbit/s` and `1.003 Mbit/s`** 5-word CAN 2.0B CRC-15 frames (`0x10004020`, `FRAME_OK`) alongside the shared known-state preamble.

---

## 3. Toolchain & Build Instructions

### Prerequisites
- [Yosys](https://github.com/YosysHQ/yosys) with Gowin synthesis support (`synth_gowin`).
- [nextpnr-himbaechel](https://github.com/YosysHQ/nextpnr) targeting Gowin GW2A-18C.
- `gowin_pack` (available via Python venv or `apicula`).
- `openFPGALoader` for programming the Tang Nano 20K.

### Build Targets
```bash
# Synthesize, place-and-route, and generate bitstream:
make -C fpga all

# Program bitstream directly into Tang Nano 20K SRAM (instant load, no flash wear):
make -C fpga prog

# Clean build artifacts:
make -C fpga clean
```

### Hardware Verification Demos (`scripts/`)
Every script in `scripts/demo_*_hardware.py` invokes `EmulatorDriver.reset_to_known_state()` before reconfiguring. Live Tang Nano 20K results on the frozen Gate `G1` (`50.143 MHz`) bitstream:

1. **UART TX & SBB-06 RX FIFO (`demo_uart_hardware.py`, `demo_uart_rx_hardware.py`):**
   - `demo_uart_hardware.py`: Chip ID `0x53` over 2.0 MHz SPI and `328/328` bytes DREQ-paced TX at `115200 8N1` (`CSR_CORE_STATUS = 0x00`).
   - SBB-06 RX FIFO (`52/52` bytes + 6-frame overflow keeping `b'ABCD'` and W1C clear) confirmed on live silicon via **Pin 25 (`ext_uio[0]`) pad read-back (`CSR_DESER_IN_PIN = 0`), not an external jumper loopback** (`demo_uart_rx_hardware.py` defaults to an external Pin 25 → Pin 26 jumper).

2. **Physical SPI Flash Read (4-Wire) & Loopback (`demo_spi_flash_hardware.py`):**
   - Autonomous SBB-04 SPI Mode 0 master (`spi_flash.pasm`, 13 words) for JEDEC ID (`0x9F`) and Read Data (`0x03`), or `--loopback` (Pin 25 → Pin 30 jumper; `8/8` bytes `55 AA 12 34 78 9A BC DE` verified on live silicon via Pin 25 pad read-back with `500 kHz` SCK on Pin 29).

3. **Autonomous Open-Drain I2C EEPROM Write & Readback (`demo_i2c_eeprom_hardware.py`):**
   - SBB-04 open-drain crossbar on SCL (Pin 27 / `uio[2]`) and SDA (Pin 28 / `uio[3]`) with hardware ACK sampling (`CSR_COND_PIN_SEL = 3`, `trap if pin_high`), $\le 6$-byte payload guard, and `--read-back` RX FIFO verification (requires external EEPROM + pull-ups).

4. **SBB-02 Line Coding, Bit-Stuffing & IrDA SIR (`demo_line_coding_hardware.py`, `demo_irda_hardware.py`):**
   - Confirmed on live silicon via Pin 25 pad read-back (scripts default to external Pin 25 → Pin 30 / Pin 26 jumpers): Manchester loopback `0xC3A5`, CAN bit-stuff violation (`0xFF01`) detection + W1C clear, and IrDA SIR `115200` baud (`/2` prescaler) `4/4` byte (`0x41 0x00 0xA5 0xFF`) pulse TX/decode.

5. **CAN 2.0B Multi-Word Chaining & Bus-Off Recovery (`demo_can_hardware.py`, `compiler/proto-asm/examples/can.hex`):**
   - Unified 254-word `can.hex` loaded into Gowin BSRAM confirmed on live silicon: held `rx_occ = 4, rx_overrun = 0` under host backpressure, emitted `128/128` genuine `0x04` 11-recessive-bit reports (`Pin 30` idling recessive), and exited cleanly on clearing `bus_off`.
   - 5-word chained CRC-15 frame (`demo_can_hardware.py`, Words 0–3 preloaded in the 4-word TX FIFO before `RUN`, Word 5 `tail_word` streamed after `RUN`, Pin 25 pad read-back): at **`3.92 kbit/s` (`--prescaler 7`)** returns **`0x10004020` (`FRAME_OK`)**; at **`501.4 kbit/s` (`--prescaler 0`)** all **4/4 destuffed words match bit-exact** (`0x088F76C6`, `0x18402008`, `0x00000000`, `0xFFCC2B00`) while status reports **tag `0x02` (`CRC_ERR`)** because the **`58.5 ms`** Python/USB/BL616 host latency lets post-CRC idle bits shift into RX CRC before `tail_word` arrives. Full-rate (`501.4 kbit/s` & `1.003 Mbit/s`) 5-word CAN streaming is verified over the RP2350 (Metro) PIO parallel host bus in [`sim/regress/tb_rp2350_pio_can.sv`](../sim/regress/tb_rp2350_pio_can.sv).

6. **Arm SWD RP2350 Bring-Up (`demo_swd_hardware.py`):**
   - Executes the RP2350 Section 3.5.1 dormant-to-SWD wakeup sequence and reads `DPIDR` (`0x4C013477`) and `CTRL/STAT` (`0x00000000`) over a 3-pin JST-SH header (`SWCLK` on Pin 25, `SWDIO` on Pin 26); `--sweep` runs `1,000` hardware-loop `DPIDR` reads per step from `1.00 MHz` to `25.07 MHz`, passing `1,000/1,000` cleanly up to **`8.357 MHz`** (`T = 6, sample_pt = 4`). Full report: [`docs/hardware/SWD-RP2350-BRINGUP.md`](../docs/hardware/SWD-RP2350-BRINGUP.md).

7. **TX-Only Industrial Scripts (`demo_lin_hardware.py`, `demo_dmx512_hardware.py`, `demo_onewire_hardware.py`, `demo_sent_hardware.py`, `demo_smbus_hardware.py`):**
   - **Earlier run (legacy 27 MHz scripts):** TX completed untrapped (`CSR_CORE_STATUS = 0x00`, `CSR_DMA_STATUS = 0x00`), output not verified (these five legacy scripts retained 27 MHz divider constants and did not read back the wire).
   - **Superseded by live Rigol MHO954 oscilloscope verification (item 8 below):** all five protocols were subsequently verified bit-exact on the physical pins at `50.143 MHz` using exact `50.143 MHz` dividers and preloaded TX FIFO words / committed `.hex` programs.

8. **Rigol MHO954 verification** covers [44/44 FPGA captures](../docs/hardware/SCOPE-VERIFICATION.md) checked with [`sim/scope/compare.py`](../sim/scope/compare.py).
   - Captured on physical Pin 25 (`ext_uio[0]`, CH1) and Pin 26 (`ext_uio[1]`, CH2) with `10X` short-ground-spring probes (`rigold` gRPC gateway + `sim/scope/compare.py`) on the unmodified frozen Gate `G1` `50.143 MHz` bitstream. The first 35 captures are grouped below.
     - **16 baseline captures (recaptured with short ground leads & committed `.hex` images):** SAE J2716 SENT (`sent_frame.hex`, `3.0000 µs` tick), 1-Wire (`onewire_master.hex`, `480.07 µs` Reset + `0x33`), ANSI E1.11 DMX512-A (`92.00 µs` Break, `12.01 µs` MAB, `250.000 kbaud`), LIN 2.2A (`19,208.6 Hz`, `PID = 0xA3`, `0xB1` checksum), SMBus 2.0 + PEC (`100.085 kHz`, CRC-8 residue `0x00`), UART `115200` 8N1, IrDA SIR `115200`, CAN 2.0B (`501.4 kbit/s`), SPI Mode 0 (`1.003 MHz`), I²C `400 kHz` EEPROM (`i2c_eeprom.hex`), USB 1.1 LS (`1.500 Mbit/s`, `35/35` intervals) & USB FS (`12.536 Mbit/s`, `34/34` intervals), 10BASE-T Ethernet (`10.029 Mbit/s`, committed `eth_10baset.hex` with `line_mod_en` enabled — `78/78` intervals exact, `max_err = 0.22 ns`, superseding the earlier SRAM-patched capture), PS/2 (`12,535.1 Hz`), Arm SWD `0xA5` host TX, and single-cycle `sbb05_glitch_gen` pulse (`+Width = 20.20 ns` at `4.0 GSa/s`, superseding the earlier `18.40 ns` long-lead capture).
     - **19 additional Wave 1–3 & JTAG captures:** JTAG (`jtag.hex`, `43` TCK + `TMS`) plus all `18/20` wire-driving post-freeze census protocols (`mdio`, `hdlc`, `ws2812b`, `dshot600`, `mdio_c45`, `mil1553`, `i2s_audio`, `nec_ir`, `rc5_ir`, `iso7816`, `modbus_rtu`, `midi`, `swd_rw`, `hdmi_cec`, `wiegand26`, `apa102`, `dht22`, `spdif_bmc`; target-only responders `spi_target` and `i2c_target` are verified on RTL and on the routed `4x4` netlist).
     - **Nine additional captures** cover all eight [drawn profiles](../docs/project/HELD_OUT_ROUND.md) and the HFT symbol trigger.
   - Each [capture](../docs/hardware/scope_captures/) includes a PNG, a raw voltage CSV and a `.compare.json` result. The [viewer](../docs/viewer/index.html) displays these 44 traces and [14 later measurements](../docs/hardware/SCOPE-VERIFICATION.md#december-18-addendum--14-further-fpga-measurements), labeled by how much each one proves.

9. **Live USB with real equipment:** ProtoSeq has worked as a USB device with a Mac and as the host for a real hub and keyboard, using a cut USB cable. The [bench record](../docs/hardware/CUT-CABLE-TESTING.md) has the wiring, clock profiles and results. These builds use an exact 24 MHz or 60 MHz clock, and FPGA logic outside the frozen core drives the second data line. For example, `make -C fpga CLK_PROFILE=60mhz USB_FS_DEV_DIFF_PHY=1 prog` builds the full-speed device.

### Resource Utilization & Multi-Seed Timing (Tang Nano 20K)
With the full Frozen Gate G1 architecture (SBB-01 through SBB-07, including the 4-word dual-write-port SBB-06 FIFOs with explicit `DFFE` byte-enables, SBB-02 sync-word detector & stream framing, SBB-05 independent event latch, and `fpga_oracle_bist`), Yosys `synth_gowin -family gw2a -nowidelut` reports 6,963 `LUT4` (33%), 1,078 `ALU` (6%), 2,107 `DFF` (13%), 2 `BSRAM` (`SPX9` microcode blocks, 4%), 1 `rPLL` (50%), and 0 wide LUT macros (`MUX2_LUT5..8`).

PnR timing evaluation across multiple place-and-route seeds (`nextpnr-himbaechel --freq 90`):
- **Seed 1 (default):** $F_{\max} = \mathbf{114.44\text{ MHz}}$ (+2.38 ns setup slack at 90 MHz, +11.20 ns slack at 50.143 MHz, 2.28× margin)
- **Seed 2:** $F_{\max} = \mathbf{93.96\text{ MHz}}$ (+0.47 ns setup slack at 90 MHz, +9.30 ns slack at 50.143 MHz, 1.87× margin)
- **Seed 3:** $F_{\max} = \mathbf{103.31\text{ MHz}}$ (+1.43 ns setup slack at 90 MHz, +10.26 ns slack at 50.143 MHz, 2.06× margin)
- **Average $F_{\max}$:** **103.90 MHz** across all 3 seeds (exceeding the `REQ-PROT-FPGA-01` $\ge 90\text{ MHz}$ target on every seed).
- **Critical Path:** `u_core.u_sbb01.ext_clk_d` through `u_core.u_sbb02.u_rx_decode.rx_strobe_0` and `u_core.u_sbb03.issue_valid` into `u_core.u_sbb01.u_galois_crc.crc_ref_DFFRE_Q_25.CE` (`5.34 ns` logic, `4.34 ns` routing = `9.68 ns` total on Seed 3; `8.74 ns` on Seed 1).
- **Timing Closure:** All seeds comfortably close static timing against both the 90 MHz signoff constraint and the 50.143 MHz `rPLL` system clock.
- **Routing:** 25,826 arcs routed, 0 unrouted.

