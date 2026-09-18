# Tiny Tapeout Demo Board, Companion MCU & Harness Specification

> **Hardware Reference:** Tiny Tapeout Demo Board v2.1.2 (TT08) / v3.2 (TT09+ RP2350)  
> **Source Repository:** [TinyTapeout/tt-demo-pcb](https://github.com/TinyTapeout/tt-demo-pcb)  
> **Official Schematic:** [`tt-demo-pcb-schematic.pdf`](tt-demo-pcb-schematic.pdf) & [`tt-demo-v2-1-2-schematic.pdf`](tt-demo-v2-1-2-schematic.pdf)  
> **On-Board MCU:** Raspberry Pi RP2040 (dual-core Cortex-M0+ @ 133 MHz) or RP2350 (dual-core Cortex-M33 @ 150 MHz)  

---

## 1. The Multi-Project Chip Harness Interface

In the Tiny Tapeout multi-project wafer architecture, dozens of independent project tiles share a standardized pad ring wrapper. When a project is selected via the internal multiplexer (`project_mux`), its 24 external signal lines map directly to the chip socket pins:

```
+-------------------------------------------------------------------------+
|                    TINY TAPEOUT MULTI-PROJECT ASIC                      |
|                                                                         |
|   +-------------------+  +-------------------+  +-------------------+   |
|   |  Project Tile #0  |  |  Our 24-Tile Core |  |  Project Tile #N  |   |
|   +-------------------+  +-------------------+  +-------------------+   |
|                                    | (24 signals)                       |
|                                    v                                    |
|   +-----------------------------------------------------------------+   |
|   |                      On-Chip PROJECT MUX                        |   |
|   +-----------------------------------------------------------------+   |
|                                    |                                    |
|          +-------------------------+-------------------------+          |
|          |                         |                         |          |
|          v                         v                         v          |
|    `ui_in[7:0]`              `uo_out[7:0]`              `uio[7:0]`      |
|  (Dedicated Inputs)      (Dedicated Outputs)       (Bidirectional I/O)  |
+-------------------------------------------------------------------------+
```

---

## 2. Companion MCU (RP2040 / RP2350) Interconnect

The on-board microcontroller acts as both the **board supervisor** and the **high-speed companion DPU**:

### 2.1 Clock Generation & Control Signals
- **`proj_clk`:** Driven by the MCU's PWM or PIO clock generator. Configurable from **1 Hz up to 66.5 MHz** (nominally set to **50.0 MHz** for our architecture).
- **`proj_rst_n`:** Active-low reset line driven by MCU GPIO (or manual reset button `SW4`).
- **Project Selection Interface:** The MCU drives `ctrl_sel_rst`, `ctrl_sel_inc`, and `ctrl_ena` to clock the internal factory shift register that activates our 24-tile design.

### 2.2 Wire Net Between ASIC and Companion MCU

| ASIC Port | Pin Width | Demoboard Physical Route | RP2040 / RP2350 Connection & Role |
|---|---|---|---|
| **`ui_in[7:0]`** | 8 inputs | Hardwired to MCU GPIOs + Piano DIP switches | **DMA Stream Write:** The MCU bursts microcode words, register configurations, and TX payload bytes into the ASIC without CPU polling. |
| **`uo_out[7:0]`** | 8 outputs | Hardwired to MCU GPIOs + 7-segment display / PMOD | **DMA Stream Read & IRQ:** `uo_out[6:0]` streams RX payload bytes to MCU DMA; **`uo_out[7]` is dedicated as `IRQ_LINE`**, triggering edge-triggered interrupts on the MCU. |
| **`uio[7:0]`** | 8 bidirectional | Routed directly to standard PMOD connectors & breakout headers | **External Protocol Physical Interface:** Connected directly to external transceivers, cables, and physical bus lines (CAN, USB $D+/D-$, Ethernet TX/RX, I2C, SPI). |

---

## 3. Physical I/O Pad Electrical Characteristics

- **Pad Macro:** IHP 130nm / SkyWater standard digital bidirectional I/O pads (`sky130_ef_io_gpiov2_pad` or IHP CMOS5L equivalent).
- **Operating Voltage:** **3.3V LVCMOS** nominal ($V_{\text{DDIO}} = 3.3\text{V}$, Core $V_{\text{DD}} = 1.2\text{V}$).
- **Maximum Recommended Frequency:** **66.5 MHz** (our 50 MHz design operates comfortably within the safe signal-integrity window).
- **5V Tolerance:** **NOT 5V tolerant**. External 5V buses (such as legacy 5V I2C or 5V CAN) require level-shifters or standard external transceivers (e.g. SN65HVD230 for 3.3V CAN).
- **Drive Strength:** Programmable 4 mA to 8 mA sink/source per pad.

---

## 4. Why the Demo Board Harness Makes Our DPU Co-Design Native

Because the RP2040/RP2350 GPIOs are **hardwired directly in parallel** with the ASIC socket's `ui_in` and `uo_out` pins:
1. **Zero External Wiring Required:** When the chip is plugged into the standard demo board, the MCU has immediate, direct memory-mapped access to the ASIC's input and output buses.
2. **Dedicated DMA Channels:**
   - RP2040 **DMA Channel 0** is configured for circular burst reading from `uo_out[6:0]`.
   - RP2040 **DMA Channel 1** is configured for burst writing to `ui_in[7:0]`.
3. **Low-Latency Async Wakers:**
   - When our ASIC's `SBB-07` asserts `uo_out[7]` on packet frame completion, the RP2040 NVIC fires an interrupt in **< 12 CPU cycles**, waking the Embassy async task to process the buffer.
