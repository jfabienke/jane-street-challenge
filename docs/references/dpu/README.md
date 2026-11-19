# Reference Documentation: Data Processing Unit (DPU) Architectures

This directory contains authoritative reference architectural slide decks and technical extracts from leading enterprise DPUs and SmartNICs:
1. **NVIDIA BlueField-3 DPU** (Hot Chips 33 presentation by Idan Burstein, DPU Principal Architect)
2. **AMD Pensando Distributed Services Architecture (DSC)** (Hot Chips 32 presentation by Francis Matus, VP Engineering)

---

## 1. Upstream Architectural Slide Decks (External Links)

| Presentation | Source | Description |
|---|---|---|
| [NVIDIA BlueField-3 DPU (Hot Chips 33)](https://hotchips.org/archives/hc33/) | Hot Chips 33 / NVIDIA | Comprehensive architecture presentation detailing BlueField-3: hardware acceleration engines, 16x Arm Cortex-A78 cores, Data Path Accelerator (DPA), VLIW packet processors, and DOCA software framework. |
| [AMD Pensando Distributed Services Architecture (Hot Chips 32)](https://hotchips.org/archives/hc32/) | Hot Chips 32 / Pensando (AMD) | Architecture presentation on Pensando Capri/Elba DSC: P4-programmable packet processing pipelines, Packet Header Vector (PHV), P4-controlled DMA engines, and shared memory ring-buffers. |

---

## 2. Extracted Machine-Readable Texts

| Extracted Text File | Size | Description |
|---|---|---|
| [`NVIDIA-BlueField-3.txt`](NVIDIA-BlueField-3.txt) | 11 KB | Full text extract from BlueField-3 Hot Chips deck. Outlines why naive software offload fails and why hardwired data-plane acceleration combined with isolated control-plane CPU cores is mandatory. |
| [`AMD-Pensando.txt`](AMD-Pensando.txt) | 6.2 KB | Full text extract from Pensando Hot Chips deck. Details P4 match-action pipelines, hardware queues, and DMA ring-buffer handshakes. |

---

## 3. How DPU Principles Directly Inform our ASIC + Pico Architecture

Our hybrid architecture (**24-tile IHP 130nm ASIC + RP2040 Pico running Embassy**) is essentially an **open-source micro-scale DPU**:

| DPU Architectural Tenet | Enterprise DPU Implementation (BlueField / Pensando) | Our Protocol Emulator Implementation |
|---|---|---|
| **Data-Plane Acceleration** | Dedicated hardware pipelines for CRC, crypto, packet parsing, and line-rate switching (P4 match-action / DPA). | **ASIC silicon engine-lets (SBB-01 through SBB-05):** hardware barrel shifter, CRC-5/16/32 LFSR, NRZI/Manchester encoder, CAN/USB bit-stuffing. |
| **Control-Plane Offload** | Multicore Arm processor (running Linux/DOCA) managing session states, policy, connection setup, and routing tables. | **Companion RP2040/RP2350 microcontroller:** running asynchronous Rust (`embassy-rp`) managing packet framing, transport sessions, and high-level protocol state machines. |
| **Hardware Queue / Descriptor Rings** | P4/hardware-controlled DMA engines streaming directly between packet buffers and host DRAM without CPU polling. | **SBB-07 DPU Bridge + SBB-06 4-entry 32-bit FIFO:** Hardware DMA request/acknowledge lines trigger RP2040 DMA channels to burst payloads without CPU intervention. |
| **Zero-Copy Event Triggers** | Hardware interrupts and doorbell registers notify firmware of frame completion or exceptions. | **`IRQ_LINE` (`uo_out[7]`):** Asserts on frame delimiter or error trap, waking Embassy async tasks via edge-triggered interrupts. |
| **Unified Language Schema** | P4 program defines packet headers and pipeline actions; driver bindings auto-generated for host software. | **SBB-08/09 OCaml Protocol Specification:** Single source of truth compiled into ASIC horizontal microcode, RP2040 PIO programs, and strongly typed Embassy firmware structures. |
