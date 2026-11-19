# Competitor Comparison Matrix: Jane Street Protocol Emulator ASIC Competition

> **Document Status:** Competitive Landscape & Architectural Benchmark  
> **Target Shuttle:** Tiny Tapeout March 2027 (IHP 130nm SG13CMOS5L, `8x4` max tiles, January 18, 2027 submission)  
> **Reference Rubric:** [`docs/project/JANE_STREET_CHALLENGE.md`](../project/JANE_STREET_CHALLENGE.md) (§3, §4, §5.3)  
> **Note on Evidence:** Metrics for our design are **measured/verified** from LibreLane hardening, regression suites, and compiled `.hex` binaries. Competitor metrics are based on **publicly observed repository summaries**; unverified P&R cell counts and stretch-protocol consumption estimates are explicitly marked as *Inferred*.

---

## 1. Architectural Categorization

| Category | Architecture Paradigm | Public Entries |
|---|---|---|
| **Baseline (Ours)** | **64-bit Horizontal VLIW + SBB Engine-lets** (`256×64` SRAM + `SBB-01..07`) | `tt_um_jfabienke_proto_emu` |
| **Cat. A — Action-Lane** | **Foundry SRAM + Dual 16-Slot Action Lanes** (`8×16` RF/ALU + shifters/local CRCs) | `WilliamZhang20/protocol-emulator` |
| **Cat. B — Indexed LUT-FSM** | **PRISM (STEW + 2-input LUTs)** + TinyQV RISC-V SoC + hard FIFO/CRC registers | `kdp1965/ihp-um-janestreet-prism` |
| **Cat. C — Multi-Core Tiny CPU** | **Quad 4-bit Accumulator CPUs** sharing bidirectional pins | `sjrai007/gp_pae` *(Hardcaml)*, `pivotvlsi/jane_street_asic_protocol_emulator` |
| **Cat. D — Single-Core Bit-Banger** | **Minimal Cycle-Counting Pin CPU / Capture-Replay** | `OliverKlug/sophos-protocol-emulator`, `sg13cmos5l-protocol-emulator` *(2AM Logic)*, `devanandanj/protocol-emulator-asic` |

---

## 2. Competition Judging Scorecard (1–10 Scale)

| Project (Category) | Flexibility *(Primary)* | Protocols & Capabilities | Design & Verification | Tooling & Write-up | Composite |
|---|---|---|---|---|---|
| **Our Design** *(VLIW + SBBs)* | **9.5** | **9.8** *(15 protocols incl. USB LS, 10BASE-T, CAN, SWD, JTAG)* | **9.8** *(TLA+, Kani, BMC, CRV 100%, 11th TT GDS/LVS/DRC, 50 MHz FPGA)* | **9.8** *(OCaml `proto-dsl`, Rust `proto-asm`, Embassy PIO, Wing PCB)* | **9.7** |
| **`WilliamZhang20/protocol-emulator`** *(Cat. A)* | **8.5** | **6.5** *(UART, SPI, I2C, JTAG)* | **8.5** *(Formal FIFO/pin/SRAM, cocotb fuzz, mutation tests, GDS preflights)* | **7.5** *(Clean `Makefile`/`uv`, SRAM bytecode)* | **7.8** |
| **`kdp1965/ihp-um-janestreet-prism`** *(Cat. B)* | **8.5** | **6.5** *(Runtime bitstream FSM + FIFO/CRC + TinyQV)* | **7.0** *(IHP CMOS5L / TT SRAM veteran; formal/CRV depth unverified)* | **7.5** *(Bitstream compiler + SDK `janestreet` config)* | **7.4** |
| **`sjrai007/gp_pae`** *(Cat. C — Hardcaml)* | **7.5** | **6.0** *(GP_PAE baseline protocols)* | **6.5** *(Hardcaml sim + TT/IHP flow)* | **7.5** *(Uses Jane Street's **Hardcaml** HDL)* | **6.9** |
| **`pivotvlsi/jane_street_asic_protocol_emulator`** *(Cat. C)* | **7.5** | **6.0** *(UART, SPI, I2C, USB LS bit-banging)* | **5.5** *(Yosys + Cocotb; no formal/GDS precheck observed)* | **6.5** *(Custom 4-bit ISA, `assembler.pl`, `arch.md`/`isa_spec.md`)* | **6.4** |
| **`OliverKlug/sophos-protocol-emulator`** *(Cat. D)* | **6.5** | **5.5** *(UART, SPI, I2C capture & replay)* | **6.0** *(Configured for IHP CMOS5L `6x4`)* | **6.0** *(Firmware for baseline protocols)* | **6.0** |
| **`sg13cmos5l-protocol-emulator`** *(Cat. D)* | **6.5** | **5.0** *(UART, SPI, I2C)* | **6.0** *(Cocotb, Icarus, Yosys/OpenROAD canary)* | **6.0** *(Clean open-source baseline)* | **5.9** |
| **`devanandanj/protocol-emulator-asic`** *(Cat. D)* | **6.5** | **5.0** *(UART, SPI, I2C)* | **5.5** *(Verilog + Cocotb + OpenLane)* | **5.5** *(Firmware-driven bit-banging baseline)* | **5.6** |

---

## 3. Silicon Budget, Tech Stack & Hard Physical Walls

| Dimension | Our Design | Cat. A (`WilliamZhang20`) | Cat. B (`PRISM` + `TinyQV`) | Cat. C (`gp_pae` / `pivotvlsi`) | Cat. D (`sophos` / `2AM` / `devanandanj`) |
|---|---|---|---|---|---|
| **Grid / Die Area** | **`6x4` tiles** (`1289.28 × 710.64 µm`, 75% of `8x4`) | *Inferred:* `6x4` or `8x4` *(SRAM macro class)* | *Unverified* *(IHP CMOS5L port of `ttsky26a-qv-prism`)* | *Unverified* *(compact multi-tile)* | `6x4` (`sophos`) / compact (`2AM`, `devanandanj`) |
| **Foundry SRAM** | **1× `256×64`** (`784.48 × 118.78 µm`) | **Yes** (`program_memory.sram`) | Sequential cells (`odb_anchor_seq.py`) / TinyQV memory | None observed | None observed |
| **Stdcells / FFs** | **18,029 stdcells, 1,580 DFFs** (`37.29%` util) | *Unverified* | *Unverified* | *Unverified* *(minimal gate count)* | *Unverified* |
| **OCaml / Hardcaml** | **OCaml 3-layer EDSL (`proto-dsl`) + Hardcaml `Cyclesim`** | No *(Verilog/SV + Python)* | No *(Verilog + C/Python)* | **Yes** (`sjrai007/gp_pae` Hardcaml) | No *(Verilog + Python/Cocotb)* |
| **50 MHz Timing Wall** | **Closed** (`+1.204 ns` slow corner, `68.71 MHz` typ) | *Risk:* wide RF/ALU + dual-lane muxes | *Moderate:* small LUT-FSM, nibble-serial TinyQV | *Low logic risk,* **hits instruction-rate wall** | *Low logic risk,* **hits instruction-rate wall** |
| **Primary Wall** | None at `50 MHz` *(254/256 words for CAN)* | Deep mux timing & lack of hw line coding/CDR | SIT state-table depth & TinyQV nibble latency | `2.5` clocks/half-bit @ `10BASE-T` impossible in SW | No stateful turnarounds (`sophos`) or hw CRC/line coder |

---

## 4. Stretch Protocol Feasibility & Consumption Comparison

| Protocol (Target Rate) | Our Design *(Measured)* | Cat. A (`WilliamZhang20`, *Inferred*) | Cat. B (`PRISM` + `TinyQV`, *Inferred*) | Cat. C (`gp_pae` / `pivotvlsi`, *Inferred*) |
|---|---|---|---|---|
| **USB 1.1 Low-Speed**<br>(`1.5 Mbps`, NRZI, 6-ones stuffing, CRC-5/16) | **48 / 256 words (18.8%)**<br>Autonomous `SBB-02` NRZI/stuffer/SYNC + `SBB-05` CDR + `SBB-01` | **Feasible** *(moderate SRAM)*<br>Uses hw shifters & CRC-5/16, but NRZI & stuffing cost extra lane slots | **Split / Tight**<br>LUT-FSM handles SYNC/EOP; `TinyQV` likely pre-stuffs/CRCs in SW | **SW Bit-Banged**<br>Consumes ~100% of 4 cores (~33 cycles/bit @ 50 MHz); tight margin |
| **10BASE-T Ethernet**<br>(`10 Mbps` Manchester, `50 ns` edge, CSMA/CD, CRC-32) | **111 / 256 words (43.4%)**<br>Autonomous `SBB-02` Manchester + NLP blanking + `SBB-01` CRC-32 | **High Timing Risk**<br>`20 MHz` edge rate (`50 ns`) strains action-lane side-set + CRC-32 if `<40–50 MHz` | **Datapath Wall**<br>Needs hardwired MAC/CRC/DMA; `TinyQV` too slow for `50 ns` half-bits | **Infeasible Autonomously**<br>`2.5` cycles per half-bit @ 50 MHz cannot run SW Manchester + CRC-32 |
| **CAN 2.0A / 2.0B**<br>(`1 Mbps`, 5-bit stuffing, CRC-15, bit arbitration) | **254 / 256 words (99.2%)**<br>Full unified RX+TX, 11/29-bit ID, `arb_lost`, error/overload, Bus-Off | **SRAM / Complexity Stretch**<br>Possible at 50 clocks/bit, but SW 5-bit stuffing + error frames consume heavy SRAM | **State-Table Overflow Risk**<br>Too many frame/error phases for small STEW table without hard CAN blocks | **Subset Only**<br>Basic frames possible, but stuffing + CRC-15 + mid-bit arbitration push limits |
