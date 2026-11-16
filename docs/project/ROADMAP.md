# Engineering Roadmap: Phase 1 Completion & Submission Signoff

> **Target Submission Date:** January 18, 2027 (~16 weeks remaining)  
> **Target Process:** IHP 130nm SG13CMOS5L via Tiny Tapeout (6×4 tile grid with 256×64 SRAM macro)  
> **Hardware Status:** Third Harden Clean (+5.11 ns typ, +4.00 ns slow, 0 DRC/LVS/Antenna, 9/9 prechecks); Tang Nano 20K FPGA hardware verified on wire (328/328 bytes at 115200 baud).

---

## 1. High-Level Workstream Architecture

To parallelize development across the remaining runway, hardware integration and software toolchain development proceed concurrently along two decoupled tracks:

```mermaid
flowchart TD
    subgraph Hardware ["Hardware Track (Collaborator)"]
        SBB06["1. SBB-06 TX/RX FIFOs (Depth 4)<br/>• Depth-4 TX & RX FIFOs replacing holding reg<br/>• Wire RX deserializer to CMD_RX_FIFO<br/>• Set TX_FIFO_DEPTH = 4<br/>• Hardware DREQ gate: ucode_dma_sticky & (dma_dir | tx_space)<br/>• TLA+ RX delivery model (closes REQ-VER-TLA-01)<br/>• Physical UART RX demo via Rusty Probe Lite"]
        SBB04["2. SBB-04 I/O Crossbar<br/>• Per-pin output enable & open-drain drive<br/>• Pin muxing wired to existing CSR registers<br/>• Physical SPI Flash (4-wire) demo<br/>• Physical I2C EEPROM (open-drain) demo"]
        SBB06 --> SBB04
    end

    subgraph Software ["Software & Toolchain Track (Antigravity)"]
        ASM["3. Rust Microcode Assembler (compiler/proto-asm)<br/>• SBB-08 64-bit VLIW horizontal bundler<br/>• Strict delay-slot validator (bans branch-in-delay-slot)<br/>• Multi-target emission (hex, raw binary, Rust/Python arrays)<br/>• Validated against UART hardware demo & tests/golden_vectors"]
        PROTOS["4. Native Protocol Programs<br/>• Clean UART TX & RX in assembly<br/>• SPI master/slave programs in assembly<br/>• I2C master program in assembly"]
        DSL["5. SBB-09 Declarative Protocol DSL<br/>• High-level protocol state machine compiler<br/>• Automatic lowering: DSL -> Timed CFG -> VLIW Microcode"]
        ASM --> PROTOS --> DSL
    end

    subgraph Verification ["Verification & Depth Track"]
        VERIF["6. Comprehensive Verification Depth<br/>• SymbiYosys SVA property proofs per block (REQ-VER-SVA-02)<br/>• Constrained-random cocotb testbenches against golden vectors"]
    end

    subgraph Stretch ["Phase 2 Stretch (Post-Phase 1)"]
        SBB02["7. SBB-02 Line Coding & Bit-Stuffing<br/>• CAN Bus, USB Low-Speed (1.5 Mbit/s), 10BASE-T"]
    end

    subgraph Submission ["Signoff & Submission Track"]
        SUBMIT["8. Pre-Submission Checklist<br/>• Top module rename: tt_um_<handle>_proto_emu<br/>• Complete Tiny Tapeout datasheet<br/>• Register on Jane Street submission form<br/>• Optional: clear slow-corner slew warnings"]
    end

    Hardware --> Ingest["Phase 1 Full Integration & Fourth Harden"]
    Software --> Ingest
    Ingest --> VERIF
    VERIF --> SBB02
    SBB02 --> SUBMIT
```

---

## 2. Workstream Breakdown & Deliverables

### Workstream 1: SBB-06 Split FIFOs & RX Flow Control
* **Owner:** Collaborator
* **Scope:**
  1. Implement depth-4 circular FIFOs for TX and RX in `rtl/sbb06_fifo/`.
  2. Wire RX deserializer (`rx_holding_reg`) into the RX FIFO upon `RX_FRAME_DONE` (or manual `RX_FIFO_PUSH`).
  3. Wire host `CMD_RX_FIFO` streaming path from the RX FIFO head to `uo_out[5:0]`.
  4. Configure `sbb07_host` parameter `TX_FIFO_DEPTH = 4`.
  5. Implement hardware DREQ gating in `sbb07_host.sv`:
     ```systemverilog
     wire host_dreq = (dma_en & (dma_dir ? rx_ready : tx_ready))
                    | (ucode_dma_sticky & (dma_dir | tx_space));
     ```
     This makes F2 overflow-freedom unconditional in hardware and retires the microcode constraint.
  6. Expand TLA+ specification in `formal/tla/` with `SBB07RxStream.tla`, proving exactly-once delivery and closing `REQ-VER-TLA-01`.
  7. Validate full-duplex UART on Tang Nano 20K hardware using the Rusty Probe Lite.

### Workstream 2: SBB-04 I/O Crossbar & Pin Plumbing
* **Owner:** Collaborator
* **Scope:**
  1. Implement `sbb04_crossbar.sv` connecting core signals to `uio_out`, `uio_oe`, and `uio_in`.
  2. Implement per-pin output enable multiplexing driven by `CSR_CHx_OE_SRC` (`0x31`, `0x33`, `0x35`, `0x37`).
  3. Implement open-drain emulation for I2C (drive low when bit is 0, float/high-Z when bit is 1).
  4. Implement input muxing driven by `CSR_IO_CROSSBAR_CHx` (`0x38`–`0x3B`).
  5. Validate physical SPI Flash read (4-wire) and I2C EEPROM transactions on hardware.

### Workstream 3: Rust Microcode Assembler (`compiler/proto-asm`)
* **Owner:** Antigravity
* **Scope:**
  1. Create Rust CLI crate `compiler/proto-asm`.
  2. Parse human-readable assembly syntax for 64-bit horizontal VLIW microcode words according to [SBB-08.md](../architecture/SBB-08.md).
  3. Enforce architectural constraints:
     - Strict delay-slot validator: compile-time error if any branch, jump, trap, or loop-branch is scheduled inside a delay slot.
     - Immediate operand allocator (`IMM[7:0]` and `IMM_DEST[1:0]`).
  4. Multi-format emission:
     - Intel HEX / raw binary (for SRAM macro bootloader).
     - Rust array literals (for Embassy driver).
     - Python byte lists (for hardware demo scripts).
  5. Re-encode the 7-instruction UART demo from `scripts/demo_uart_hardware.py` and verify byte-for-byte equivalence.
  6. Assemble test suites against `tests/golden_vectors/` (UART, SPI, I2C).

### Workstream 4: SBB-09 Declarative Protocol DSL
* **Owner:** Antigravity
* **Scope:**
  1. Implement frontend compiler lowering declarative protocol state machines (`.proto`) to the VLIW microcode representation.
  2. Synthesize Fractional-N timing reload values ($N + F/256$) automatically from baud rate and system clock specifications.
  3. Emit accompanying static CSR initialization tables (`0x00`–`0x7F`).

### Workstream 5: Formal & Dynamic Verification Depth
* **Scope:**
  1. SymbiYosys formal proofs per block (REQ-VER-SVA-02):
     - SBB-01: Shift register equivalence and Galois CRC polynomial correctness.
     - SBB-03: Sequencer branch-delay invariant and loop stack depth.
     - SBB-05: Frac-N jitter bounds and down-counter abort safety.
     - SBB-06: FIFO push/pop invariants and overrun protection.
  2. Constrained-random cocotb testbenches exercising full protocols against `tests/golden_vectors/`.

### Workstream 6: Pre-Submission Signoff
* **Scope:**
  1. Rename top module to `tt_um_<handle>_proto_emu` in `info.yaml`, `src/tt_um_proto_emu.sv`, and `test/tb.v`.
  2. Complete Tiny Tapeout user documentation and datasheet.
  3. Register on the official Jane Street competition submission form.
  4. Perform Fourth Harden with LibreLane / OpenROAD, verifying 0 DRC, 0 LVS, 0 antenna violations, and timing closure at 50 MHz.
