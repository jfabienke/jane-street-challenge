# Comprehensive Reference Documentation Corpus

This directory contains links to vendor documentation, our own technical notes and comparisons, and a few open-source project documents supporting the **Jane Street Protocol Emulator ASIC** project.

---

## Directory Organization & Domain Index

> **Featured Architectural Analyses:**
> - **[`ARCHITECTURE_COMPARISON_MATRIX.md`](ARCHITECTURE_COMPARISON_MATRIX.md)** — 14-dimension comparison contrasting **RP2040 PIO vs. NXP FlexIO vs. TI Sitara PRU vs. Enterprise DPUs vs. Our Protocol Emulator ASIC**.


1. **Programmable I/O Subsystems (Inspirations):**
   - [RP2040 Datasheet (upstream PDF)](https://datasheets.raspberrypi.com/rp2040/rp2040-datasheet.pdf) (Raspberry Pi RP2040 PIO)
   - [TI AM335x TRM SPRUH73Q (upstream PDF)](https://www.ti.com/lit/ug/spruh73q/spruh73q.pdf) (TI Sitara PRU-ICSS)
   - [NXP AN12174 (upstream PDF)](https://www.nxp.com/docs/en/application-note/AN12174.pdf) (NXP FlexIO)
2. **[DPU & SmartNIC Architectures (`dpu/`)](dpu/README.md):**
   - NVIDIA BlueField-3 (Hot Chips 33) & AMD Pensando DSC (Hot Chips 32)
3. **[Tiny Tapeout & IHP 130nm PDK (`tinytapeout-ihp/`)](tinytapeout-ihp/):**
   - [`TinyTapeout-Demo-Board-Harness-Spec.md`](tinytapeout-ihp/TinyTapeout-Demo-Board-Harness-Spec.md) (Carrier board schematic breakdown, RP2040/RP2350 interconnect, and electrical characteristics)
   - [Tiny Tapeout Demo PCB Schematics (upstream repo)](https://github.com/TinyTapeout/tt-demo-pcb)
   - [`SRAM-Architecture-Deep-Dive.md`](tinytapeout-ihp/SRAM-Architecture-Deep-Dive.md) & [`IHP-130nm-SRAM-Macro-Spec.md`](tinytapeout-ihp/IHP-130nm-SRAM-Macro-Spec.md) *(early `1024×8` study; superseded in `REVIEW-1` by the hardened **`RM_IHPSG13_1P_256x64_c2_bm_bist`** macro)*
   - Template specs and `info.yaml` configuration
4. **[Jane Street Hardcaml & OCaml RTL (`hardcaml/`)](hardcaml/):**
   - Jane Street Hardcaml design manual, simulation architecture, and circuit libraries
5. **[Target Physical Layer Protocol Specs (`protocols/`)](protocols/):**
   - [`USB-LowSpeed-PHY-Spec.md`](protocols/USB-LowSpeed-PHY-Spec.md) (1.5 Mbit/s, NRZI, bit-stuffing, CRC-5/16)
   - [`Ethernet-10BASET-PHY-Spec.md`](protocols/Ethernet-10BASET-PHY-Spec.md) (10 Mbit/s, Manchester encoding, CRC-32)
   - [`CAN-Bus-2.0B-Spec.md`](protocols/CAN-Bus-2.0B-Spec.md) (1 Mbit/s, arbitration, 5-bit stuffing, CRC-15)
6. **[Formal Verification & Invariants (`formal-verification/`)](formal-verification/):**
   - [`TLA-Plus-Hardware-Verification-Guide.md`](formal-verification/TLA-Plus-Hardware-Verification-Guide.md) (TLA+ specifications and SystemVerilog Assertions)
7. **[Embassy Async Rust on Companion MCU (`embassy-pico/`)](embassy-pico/):**
   - [`Embassy-RP-Pico-Architecture.md`](embassy-pico/Embassy-RP-Pico-Architecture.md) (Zero-copy DMA streaming and async interrupt handling)
8. **[Compiler & VLIW Scheduling References (`compiler/`)](compiler/):**
   - [`LLVM-VLIW-Packetizer-and-TableGen-Spec.md`](compiler/LLVM-VLIW-Packetizer-and-TableGen-Spec.md), [`MLIR-and-Rustc-Typestate-Compilation-Spec.md`](compiler/MLIR-and-Rustc-Typestate-Compilation-Spec.md), [`P4-16-Architecture-and-Parser-Spec.md`](compiler/P4-16-Architecture-and-Parser-Spec.md)


---

## 1. Upstream Reference Manuals & Guides (External Links)

Vendor PDFs are linked directly to their publishers rather than redistributed inside this MIT-licensed repository:

| Document | Publisher | Description |
|---|---|---|
| [RP2040 Datasheet](https://datasheets.raspberrypi.com/rp2040/rp2040-datasheet.pdf) | Raspberry Pi Ltd. | Complete RP2040 microcontroller datasheet, containing Chapter 3 dedicated to the PIO subsystem (pages 311–382). |
| [AM335x Technical Reference Manual (SPRUH73Q)](https://www.ti.com/lit/ug/spruh73q/spruh73q.pdf) | Texas Instruments | Sitara AM335x Technical Reference Manual, containing Chapter 4 dedicated to PRU-ICSS (pages 198–310). |
| [PRU Optimizing C/C++ Compiler User's Guide (SPRUHV7C)](https://www.ti.com/lit/ug/spruhv7c/spruhv7c.pdf) | Texas Instruments | PRU Optimizing C/C++ Compiler User's Guide (SPRUHV7C). |
| [PRU Assembly Language Tools User's Guide (SPRUHV6C)](https://www.ti.com/lit/ug/spruhv6c/spruhv6c.pdf) | Texas Instruments | PRU Assembly Language Tools User's Guide (SPRUHV6C), detailing the 32-bit PRU RISC instruction set. |
| [AN12174: Using FlexIO to Emulate Comms & Timing](https://www.nxp.com/docs/en/application-note/AN12174.pdf) | NXP Semiconductors | NXP Application Note AN12174: *Using FlexIO to emulate communications and timing peripherals* (UART, I2C, SPI, I2S, LIN, PWM). |
| [AN5034: Emulating UART by Using FlexIO](https://www.nxp.com/docs/en/application-note/AN5034.pdf) | NXP Semiconductors | NXP Application Note AN5034: *Emulating UART by Using FlexIO* on Kinetis/S32K MCU families. |
| [Tiny Tapeout Demo PCB Schematics](https://github.com/TinyTapeout/tt-demo-pcb) | Tiny Tapeout | Official carrier board schematics (v2.1.2 / v3.2). |

---

## 2. Four-Way Architectural Comparison for our ASIC Design

| Feature / Dimension | RP2040 PIO Subsystem | TI Sitara PRU-ICSS | NXP FlexIO Module | Our ASIC Protocol Engine-Let Design |
|---|---|---|---|---|
| **Architecture Paradigm** | Minimalist 9-instruction VLIW/Side-set State Machine | 32-bit Load/Store Register RISC Core | Hardware Configurable Timer + Shifter Matrix | Wide 64-bit Horizontal Microcoded Engine-Lets (VLIW) + Pico DPU Offload |
| **Instruction / Config** | 16-bit instructions (9 opcodes + delay/side-set) | 32-bit RISC instructions | Register-based timer & shifter routing matrix | 64-bit horizontal microcode word mapped directly to functional units |
| **I/O Integration** | Direct pin mapping via `IN`, `OUT`, `SET`, `MOV` | Fast dedicated register I/O via `R30` (outputs) and `R31` (inputs) | 8–32 configurable pin channels coupled to timer triggers | SBB-04 I/O conditioning matrix + SBB-01 barrel shifter + Tiny Tapeout harness |
| **Baud Rate / Pacing** | Fractional clock dividers (16-bit integer, 8-bit fraction) | Instruction cycle counting (deterministic 5 ns @ 200 MHz) | 16-bit down-counter timers (dual 8-bit baud/bit counters) | SBB-05 reloadable 16-bit down-counters & integer prescalers |
| **Hardware Framing / Encoding** | None (must bit-bang or loop instructions) | None (must execute bit-manipulation ALU instructions) | Shift-register match mode & bit-swapping | **SBB-02 dedicated hardware NRZI/Manchester modulation & CAN/USB bit-stuffing** |
| **Checksum / CRC** | None in PIO (handled by CPU or DMA sniffer) | CRC32 accelerator in newer PRU-ICSSG | None (handled by system CRC accelerator or CPU) | **SBB-01 concurrent multi-polynomial Galois LFSR (arbitrary widths CRC-1..32)** |
| **Host Interconnect** | 4-word RX/TX FIFOs per state machine, AHB-Lite bus, DMA | Shared memory, INTC interrupt controller, OCP/AXI slave ports | 32-bit shifter buffers, DMA trigger generation per shifter | **SBB-06 4-entry 32-bit FIFO + SBB-07 DMA handshake controller with Pico Embassy firmware** |
