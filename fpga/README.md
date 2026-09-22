# Tang Nano 20K FPGA Target & BL616 Firmware Bridge

This directory contains the Gowin GW2AR-LV18QN88C8/I7 FPGA prototype implementation for the Sipeed Tang Nano 20K development board, integrating the core ASIC RTL with an on-chip BL616 companion MCU SPI bridge.

---

## 1. Architectural Architecture & Zero-Fork Strategy

The FPGA implementation maintains a strict **zero-fork policy** with respect to the core ASIC RTL:
- Core engine-lets (`rtl/sbb01_shift`, `rtl/sbb03_seq`, `rtl/sbb05_time`, `rtl/sbb07_host`) are imported unmodified.
- Target-specific adapters are fully isolated in `fpga/rtl/`:
  - [`fpga_sram_macro.sv`](rtl/fpga_sram_macro.sv): Infers 2 Gowin BSRAM blocks (SPX9) with single-cycle synchronous read semantics matching the IHP SG13G2 hard macro.
  - [`fpga_spi_shim.sv`](rtl/fpga_spi_shim.sv): Translates BL616 SPI slave frames into cycle-exact 16-wire SBB-07 host bus beats (`ui_in[7:0]` / `uo_out[7:0]`) with $\ge 4$-cycle beat pacing.
  - [`fpga_top.sv`](rtl/fpga_top.sv): Top-level wrapper mapping pins to Tang Nano 20K package pins, diagnostic LEDs, and external headers.

---

## 2. Operational Constraints & Physical Considerations

### 2.1 SPI Clock Synchronizer Ceiling (5.0 MHz Max SCLK)
- `fpga_spi_shim` synchronizes `spi_sclk`, `spi_cs_n`, and `spi_mosi` using the 27 MHz onboard crystal oscillator ($T_{\text{clk}} \approx 37.04\text{ ns}$).
- The 3-stage flip-flop synchronizer requires $\ge 2$ full clock cycles of stable high and low pulse width to guarantee glitch-free edge detection and avoid metastability.
- At 5.0 MHz ($T_{\text{sclk}} = 200\text{ ns}$, 100 ns high / 100 ns low), each half-period corresponds to $\approx 2.7$ core clock cycles, safely above the 2-cycle Nyquist threshold.
- SCLK frequencies $> 5.4\text{ MHz}$ ($\text{clk}/5$) risk edge suppression or delay across the synchronizer pipeline.
- **Embassy Firmware Constraint:** The BL616 SPI master clock must be configured to $\le 5.0\text{ MHz}$ (e.g. 1.0 MHz, 2.0 MHz, or 4.5–5.0 MHz).

### 2.2 Interrupt Line Routing
- SBB-07's dedicated hardware interrupt line (`uo_out[7]`) is registered synchronously in hardware and routed directly to pin 69 (`uart_txd`).
- Pin 69 is internally wired on the Tang Nano 20K PCB to the BL616 MCU's UART RX pin, allowing Embassy async Rust firmware to attach an asynchronous edge-triggered GPIO interrupt (`IrqFlags`).

### 2.3 Power-Up Interrupt Initialization (`CSR_IRQ_STATUS = 0x01`)
- Upon power-on reset (`rst_n` de-assertion), the TX FIFO is empty, causing SBB-07 to latch `CSR_IRQ_STATUS[0]` (`TX_EMPTY`) high.
- If `CSR_IRQ_MASK[0]` is unmasked, `IRQ_LINE` asserts immediately.
- Firmware drivers must invoke `HostBus::init()` (or write `0xFF` to `CSR_IRQ_STATUS`) during board bring-up to acknowledge and clear power-up pending interrupts before enabling MCU interrupt lines.

### 2.4 Unambiguous 2-Byte Read Response Protocol (`[status][data]`)
- In earlier revisions, single-byte readback returned the raw register byte, colliding with the `{busy, 5'b0, dreq, irq}` status format when the data had MSB=1 (e.g., fractional timer values `0x80`..`0x83`).
- In the current protocol, every CSR read transaction consists of two frames:
  1. **Request Frame:** Host sends `[0x02, addr]` (`CMD_CSR_READ`, address).
  2. **Response Frame (2 Bytes):** Host transfers `[0x00, 0x00]` and receives `[status, data]`.
     - **Byte 0 (`status`):** Always returns `{busy, 5'b0, dreq, irq}`. The host driver polls until `status[7] == 0` (BUSY de-asserted).
     - **Byte 1 (`data`):** Returns the unambiguous 8-bit CSR value, guaranteed valid whenever `status[7] == 0`.
- Multi-byte status queries (`[0x00, 0x00, ...]`) return status on all bytes without left-shift artifacts, as `tx_shift` reload occurs strictly on the 8th falling edge where `bit_cnt` wraps to 0.

### 2.5 Reset & I/O Pinning
- User button S2 (pin 88, active-low) drives `rst_n` directly into module reset nets without hardware debouncing.
- External channel pins `ext_uio[7:0]` are routed straight to headers; dynamic crossbar routing and output enables are bypassed pending SBB-04 (I/O Crossbar).

### 2.6 Staging FIFOs & DMA Verification
- TX/RX stream bursts and `HOST_DREQ` hardware pacing (`uo_out[6]`) are verified in simulation with SBB-07 stubs, but stay unverified on physical hardware pending delivery of SBB-06 (Split TX/RX FIFOs).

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
- **LUT4 / ALU:** 1,438 / 20,736 (6.9%)
- **Registers (DFF):** 574 / 15,552 (3.7%)
- **BSRAM Blocks:** 2 / 46 (4.3%)
- **$F_{\max}$:** 137.59 MHz (Target: 12 MHz oscillator)
- **Routing:** 16,158 arcs routed, 0 unrouted
