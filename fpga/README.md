# Tang Nano 20K FPGA Target & BL616 Firmware Bridge

This directory contains the Gowin GW2AR-LV18QN88C8/I7 FPGA prototype implementation for the Sipeed Tang Nano 20K development board, integrating the core ASIC RTL with an on-chip BL616 companion MCU SPI bridge.

---

## 1. Architectural Architecture & Zero-Fork Strategy

The FPGA implementation maintains a strict **zero-fork policy** with respect to the core ASIC RTL:
- Core engine-lets (`rtl/sbb01_shift`, `rtl/sbb03_seq`, `rtl/sbb05_time`, `rtl/sbb06_fifo`, `rtl/sbb07_host`) are imported unmodified.
- Target-specific adapters are fully isolated in `fpga/rtl/`:
  - [`fpga_sram_macro.sv`](rtl/fpga_sram_macro.sv): Infers 2 Gowin BSRAM blocks (SPX9) with single-cycle synchronous read semantics matching the IHP SG13G2 hard macro.
  - [`fpga_spi_shim.sv`](rtl/fpga_spi_shim.sv): Translates BL616 SPI slave frames into cycle-exact 16-wire SBB-07 host bus beats (`ui_in[7:0]` / `uo_out[7:0]`) with $\ge 4$-cycle beat pacing.
  - [`fpga_top.sv`](rtl/fpga_top.sv): Top-level wrapper mapping pins to Tang Nano 20K package pins, diagnostic LEDs, and external headers.

---

## 2. Operational Constraints & Physical Considerations

### 2.1 SPI Clock Synchronization & Frequency Ceiling (6.0 MHz Max SCLK)
- `fpga_spi_shim` synchronizes `spi_sclk`, `spi_cs_n`, and `spi_mosi` using the 27 MHz onboard crystal oscillator ($T_{\text{clk}} \approx 37.04\text{ ns}$).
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
- User button S2 (pin 88, active-low) drives `rst_n` directly into module reset nets without hardware debouncing.
- External channel pins `ext_uio[7:0]` are routed straight to headers as tri-state pads (`fpga_top` drives each from `uio_out`/`uio_oe`). SBB-04 decides per pad what drives it: after reset only `ext_uio[0]` (Pin 25, TX serializer) is an output and the other seven are inputs, as before; the crossbar, open-drain and pin-latch settings are described in [SBB-04.md](../SBB-04.md). The header pins have no pull-ups (`PULL_MODE=NONE`), so an open-drain bus (I2C) needs external pull-up resistors.

### 2.7 Staging FIFOs & DMA Verification
- SBB-06 provides 4-word TX and RX FIFOs (`rtl/sbb06_fifo`, Release 2.5). DREQ-paced TX was verified on hardware with the earlier 1-word holding register (`scripts/demo_uart_hardware.py`, 328/328 bytes); the SBB-06 build has not been run on hardware yet.
- RX and full-duplex UART: `scripts/demo_uart_rx_hardware.py` sends bytes out on Pin 25 (`ext_uio[0]`) and reads them back from Pin 26 (`ext_uio[1]`) through the deserializer, the RX FIFO and command `0x05`, then checks RX FIFO overflow. Wiring: a jumper from Pin 25 to Pin 26 (default), or a USB-UART TX (Rusty Probe Lite) to Pin 26 with `--tx-port`. Pin 26 has no pull-up, so keep it driven. The same sequence runs on `fpga_top` in simulation as `sim/regress/tb_fpga_uart_loopback.sv`.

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

### Resource Utilization (Tang Nano 20K)
With SBB-04 (I/O crossbar) and SBB-06, Yosys `synth_gowin` (before place and route) reports 5,390 LUT4 + 603 ALU, 1,516 DFF, 16 `RAM16SDP4` (the FIFO storage maps to distributed RAM) and 2 `SPX9` (microcode BSRAM); before SBB-04 it was 4,306 LUT4 + 495 ALU and 1,402 DFF. With the open-source nextpnr-himbaechel (3 placement seeds), $F_{\max}$ is 97-102 MHz, against 123-135 MHz for the same flow before SBB-04; the critical path is the SRAM read through the sequencer issue mask into the TX shifter/CRC (routing-dominated), not SBB-04 logic, and the board clock is 27 MHz. With SBB-02 (line coder and stuffer, +about 650 LUT4) three seeds give 99-111 MHz. The figures below are from an earlier build; `make -C fpga pnr` gives current utilisation and $F_{\max}$.

- **LUT4 / ALU:** 1,438 / 20,736 (6.9%)
- **Registers (DFF):** 574 / 15,552 (3.7%)
- **BSRAM Blocks:** 2 / 46 (4.3%)
- **$F_{\max}$:** 137.59 MHz (Target: 12 MHz oscillator)
- **Routing:** 16,158 arcs routed, 0 unrouted
