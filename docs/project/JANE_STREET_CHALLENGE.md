# Jane Street Protocol Emulator ASIC Competition

> **Official Competition Brief & Reference Document**  
> **Source:** [Jane Street Tech Blog](https://blog.janestreet.com/protocol-emulator-asic-competition/)  
> **Authors:** Benjamin Devlin & Anish Singhani (Jane Street Hardware Engineering)  
> **Submission Deadline:** January 18th, 2027  
> **Target Shuttle:** March 2027 Tiny Tapeout CMOS5L Shuttle  

---

## 1. Executive Summary

Jane Street is sponsoring an open-source hardware competition challenging engineers to design an **open-source, general-purpose protocol emulator ASIC**.

Hardware protocols like UART, SPI, and I2C are frequently "bit-banged" in software by toggling pins with precise microsecond timing rather than relying on fixed-function silicon peripherals. A protocol emulator ASIC is a dedicated tiny core built specifically for this purpose: a compact execution engine with an instruction set designed for reading pins, driving outputs, counting clock cycles, and achieving strict timing determinism to implement arbitrary wire protocols in firmware rather than hardwired gates.

Jane Street will pay to fabricate winning designs on real silicon via the Tiny Tapeout shuttle program. Winners will receive physical ASIC chips mounted on carrier development boards to validate their designs in real hardware.

---

## 2. The Core Challenge

Design an **open-source, general-purpose protocol emulator ASIC**.

### 2.1 The Hard Part: Programmability & Flexibility
The goal is **not** to simply place separate fixed-function UART, SPI, and I2C blocks on a die. The ASIC must be reprogrammable enough to support entirely new, unforeseen serial protocols *after fabrication*, constrained only by its internal timing resolution and physical I/O pads.

### 2.2 Inspirations
- **Raspberry Pi RP2040 / RP2350 PIO:** State machines designed for programmable cycle-accurate I/O.
- **TI Sitara PRU (Programmable Real-Time Unit):** Dedicated 32-bit RISC cores running deterministic I/O tasks.
- Designers are encouraged to rethink these paradigms to achieve higher logic density and flexibility under extreme area constraints.

### 2.3 Protocol Targets
- **Baseline Protocols:** UART, SPI, and I2C.
- **Major Stretch Goals:** Low-speed USB and 10Mbit Ethernet (10BASE-T).
- **Other Candidate Protocols:** JTAG, SWD, PS/2, CAN bus, 1-Wire, Manchester-encoded links.
- **Novel Capabilities:** Any novel physical or link-layer emulation enabled by the architecture.

---

## 3. Competition Rules & Silicon Constraints

| Parameter | Specification | Details & Guidance |
|---|---|---|
| **Process Node** | **IHP 130nm CMOS5L** | Open-source PDK via [Tiny Tapeout](https://www.tinytapeout.com/). |
| **Silicon Area** | **6x4 Tiles (24 Tiles Total)** | Approx. 200 µm × 150 µm per tile; ~0.7 mm² nominal active area. Potential scaling up to 8x4 tiles (~30% more area) may be announced. |
| **Logic Capacity** | **~1,000 Cells / Tile** | Total budget of ~24,000 equivalent logic standard cells. |
| **Instruction Memory** | SRAM / Register Macros | Flip-flops consume substantial logic area; SRAM macros (e.g. Tiny Tapeout SRAM test macros) are recommended for instruction storage. |
| **License** | **Open Source** | All RTL, tooling, scripts, and firmware must be publicly accessible. |
| **Team Size** | Teams Strongly Recommended | Multi-disciplinary collaboration (RTL, compiler, verification) is encouraged. |
| **Important Dates** | **Submission: January 18, 2027** | Shuttle Fabrication: March 2027 CMOS5L shuttle. |
| **Contact** | `asic-competition@janestreet.com` | Official inquiry channel. |

---

## 4. Key Design & Evaluation Focus Areas

Jane Street places strong emphasis on engineering rigor, especially in the following domains:

### 4.1 Verification Methodology (Critical Criterion)
As AI-assisted hardware design expands, **rigorous verification** becomes paramount. Jane Street is looking for:
- **Formal Verification:** Mathematical state-space proofs (e.g., SymbiYosys, SVA, TLA+ models).
- **Constrained Random Testing & Coverage:** Modern testbenches (e.g., cocotb, Hardcaml simulation).
- **Cycle-Accurate Emulation:** Golden software models and FPGA prototyping prior to tapeout.

### 4.2 Modern Hardware Description & Tooling
Jane Street builds production trading hardware using [Hardcaml](https://hardcaml.org/) (their open-source OCaml hardware library). They are excited to see:
- Novel hardware description languages (Hardcaml, Chisel, Amaranth, or disciplined Verilog/SystemVerilog).
- Domain-Specific Languages (DSLs) and compilers that map high-level protocol definitions down to microcode or state-machine schedules.
- Clean software-hardware co-design and developer tooling.

### 4.3 Place & Route (P&R) and Timing Feasibility
- Designs must survive the full open-source ASIC flow (Yosys $\rightarrow$ OpenLane $\rightarrow$ Magic/KLayout) to produce clean GDSII.
- Designers must account for clock-tree synthesis (CTS), wire congestion, pad frame limits, and timing closure across PVT corners.

---

## 5. Official Resources & Links

- **Competition Announcement:** [Jane Street Tech Blog](https://blog.janestreet.com/protocol-emulator-asic-competition/)
- **Tiny Tapeout Template:** [Tiny Tapeout IHP CMOS5L Verilog Template](https://github.com/TinyTapeout/ttihp-verilog-template/tree/cmos5l)
- **Hardcaml Open Source:** [hardcaml.org](https://hardcaml.org/)
- **Registration Form:** [Jane Street Competition Sign-up](https://docs.google.com/forms/d/e/1FAIpQLSeF7fq756MegxZRQxotBwUJYZx-cL9MrGjxV0z4uD_J0sADxQ/viewform)
