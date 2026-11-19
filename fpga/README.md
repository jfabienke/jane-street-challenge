# Tang Nano 20K FPGA Target & BL616 Firmware Bridge

This directory contains the Gowin GW2AR-LV18QN88C8/I7 FPGA prototype implementation for the Sipeed Tang Nano 20K development board, integrating the core ASIC RTL with an on-chip BL616 companion MCU SPI bridge.

---

## 1. Architecture & Zero-Fork Strategy

The FPGA implementation maintains a strict **zero-fork policy** with respect to the core ASIC RTL:
- Core engine-lets (`rtl/sbb01_shift`, `rtl/sbb02_line`, `rtl/sbb03_seq`, `rtl/sbb04_io`, `rtl/sbb05_time`, `rtl/sbb06_fifo`, `rtl/sbb07_host`) are imported unmodified via `rtl/proto_core.sv`.
- Target-specific adapters are fully isolated in `fpga/rtl/`:
  - [`fpga_sram_macro.sv`](rtl/fpga_sram_macro.sv): Infers 2 Gowin BSRAM blocks (SPX9) with single-cycle synchronous read semantics matching the IHP SG13G2 hard macro.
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
- External channel pins `ext_uio[7:0]` are routed straight to headers as tri-state pads (`fpga_top` drives each from `uio_out`/`uio_oe`). SBB-04 decides per pad what drives it: after reset only `ext_uio[0]` (Pin 25, TX serializer) is an output and the other seven are inputs, as before; the crossbar, open-drain and pin-latch settings are described in [SBB-04.md](../docs/architecture/SBB-04.md). The header pins have no pull-ups (`PULL_MODE=NONE`), so an open-drain bus (I2C) needs external pull-up resistors.

### 2.7 Staging FIFOs & DMA Verification
- SBB-06 provides 4-word TX and RX FIFOs (`rtl/sbb06_fifo`, Release 2.5). DREQ-paced TX was verified on hardware with `scripts/demo_uart_hardware.py` (328/328 bytes), and the full SBB-01..07 core has been exercised across Tang Nano 20K hardware demo scripts (`scripts/demo_*_hardware.py`: UART, SPI Flash, I2C EEPROM, CAN, IrDA, LIN, 1-Wire, DMX512, SMBus PEC, SENT, and RP2350 SWD).
- RX and full-duplex UART: `scripts/demo_uart_rx_hardware.py` sends bytes out on Pin 25 (`ext_uio[0]`) and reads them back from Pin 26 (`ext_uio[1]`) through the deserializer, the RX FIFO and command `0x05`, then checks RX FIFO overflow. Wiring: a jumper from Pin 25 to Pin 26 (default), or a USB-UART TX (Rusty Probe Lite) to Pin 26 with `--tx-port`. Pin 26 has no pull-up, so keep it driven. The same sequence runs on `fpga_top` in simulation as `sim/regress/tb_fpga_uart_loopback.sv`.

### 2.8 RP2040 / RP2350 Parallel Host-Bus Target (`PICO_HOST_BUS`)
- Defining `` `PICO_HOST_BUS `` bypasses the BL616 SPI shim and routes SBB-07's 16-wire parallel host bus (`pico_ui_in[7:0]`, `pico_uo_out[5:0]`, plus `HOST_DREQ`/`IRQ_LINE` on pins 19–20) directly to collision-free J3/J4 header pins via [`constraints/tangnano20k_pico.cst`](constraints/tangnano20k_pico.cst). Dual-clock RP2040 PIO (`125 MHz`) ↔ `50.143 MHz` `fpga_top` timing is verified in [`sim/regress/tb_pico_host_bus_latency.sv`](../sim/regress/tb_pico_host_bus_latency.sv) (`1.276 µs/word`, `783.7 kwords/s`, `2.392 µs` IRQ-to-CAN sync).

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
Four live hardware demonstration scripts exercise the full FPGA prototype over the BL616 companion SPI link:

1. **Physical SPI Flash Read (4-Wire) & Loopback (`scripts/demo_spi_flash_hardware.py`):**
   - Autonomous SBB-04 SPI master transaction engine (`spi_flash.pasm`, 13 words).
   - Verifies JEDEC standard ID (`0x9F`) and Read Data (`0x03`) at address `0x000000` / `0x001000`.
   - Supports self-test loopback mode (`--loopback`) with Pin 25 (`uio[0]`) jumpered to Pin 30 (`uio[5]`).

2. **Autonomous Open-Drain I2C EEPROM Write & Readback (`scripts/demo_i2c_eeprom_hardware.py`):**
   - SBB-04 open-drain crossbar on SCL (Pin 27 / `uio[2]`) and SDA (Pin 28 / `uio[3]`).
   - Hardware ACK sampling on every byte via `CSR_COND_PIN_SEL = 3` and `trap if pin_high`.
   - Single-transaction payload guard ($\le 6$ bytes, protecting 256-word microcode SRAM).
   - Readback verification (`--read-back`): executes random read sequence, pops bytes from RX FIFO, and validates byte-for-byte fidelity.

3. **SBB-02 Line Coding & Bit-Stuffing (`scripts/demo_line_coding_hardware.py`):**
   - Manchester coded loopback with clock recovery (Pin 25 -> Pin 30).
   - CAN run-length bit-stuff violation detection and sticky error reporting in `CSR_CORE_STATUS`.

4. **SBB-02 IrDA SIR 3/16-Pulse Mode (`scripts/demo_irda_hardware.py`):**
   - Active-low 3/16-bit pulse generation on Pin 25 (`uio[0]`) looped into UART RX on Pin 26 (`uio[1]`).
   - Verifies start-edge auto-arm, 8N1 framing verification, and byte decode into RX FIFO without errors.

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

