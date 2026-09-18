# LLVM VLIW Packetizer & TableGen Architectural Reference

> **Document Status:** Reference Specification & Architectural Guide  
> **Primary Standards:** LLVM Compiler Infrastructure (`Target/Hexagon`, `llvm::VLIWPacketizerList`, `TableGen`)  
> **Relevance to Protocol ASIC:** Informs the VLIW instruction scheduler, DFA resource tracking, bundle compaction, and declarative ISA hardware modeling in `SBB-09`.

---

## 1. Executive Summary: The VLIW Challenge in Compilers

Very Long Instruction Word (VLIW) architectures execute multiple parallel operations packed into a single wide instruction bundle. In conventional processors, dynamic out-of-order dispatch hardware resolves instruction dependencies at runtime. In VLIW architectures (and our 64-bit protocol ASIC), **the compiler is statically responsible for hazard avoidance, structural resource assignment, and bundle compaction**.

LLVM’s **Hexagon DSP target** provides the industry’s most refined open-source VLIW compilation pipeline, driven by the **`VLIWPacketizerList`** utility.

---

## 2. LLVM `VLIWPacketizerList` & DFA Resource Tracking

```
[Sequential Machine Instructions in Basic Block]
                      │
                      ▼
 ┌─────────────────────────────────────────────────────────────┐
 │ For each instruction I in BasicBlock:                       │
 │                                                             │
 │   1. Check DFA Resource Availability:                       │
 │      Can hardware execute I alongside current packet?       │
 │      NO ──> Finalize current packet (endPacket)             │
 │                                                             │
 │   2. Check Data Hazards (RAW, WAR, WAW):                    │
 │      Does I depend on uncommitted results in packet?        │
 │      YES ──> Finalize current packet (endPacket)            │
 │                                                             │
 │   3. Add I to current packet; update DFA state              │
 └─────────────────────────────────────────────────────────────┘
                      │
                      ▼
 [VLIW BUNDLE Instructions: Single 64-bit Microcode Word per Cycle]
```

### 2.1 Deterministic Finite Automaton (DFA) Resource Engine
- A VLIW processor has fixed functional units (in our ASIC: Shifter, Line Coder, Sequencer, I/O Matrix, Timer, FIFO, DPU Bridge).
- A DFA models valid combinations of concurrent operations. Transitioning through the DFA with each candidate instruction confirms in $\mathcal{O}(1)$ time whether the hardware has an open slot/engine-let available.
- If a resource conflict occurs (e.g. attempting two branch evaluations or two shift-loads in the same cycle), the DFA triggers `endPacket()`, forcing the second operation into the subsequent clock cycle.

### 2.2 Data Hazard Checking
- **Read-After-Write (RAW):** An operation in the packet cannot consume a value written by another operation in the same packet unless the hardware supports single-cycle bypass forwarding.
- **Write-After-Write (WAW):** Two operations cannot target the same destination register (e.g. SBB-06 FIFO push) in the same cycle.

---

## 3. Declarative ISA Modeling: LLVM TableGen (`.td`)

LLVM decouples compiler logic from hardware specifics using **TableGen**, a domain-specific declarative language for modeling architectures:

```tablegen
// Example TableGen Instruction Definition
class MicrocodeInst<bits<64> opcode, dag outs, dag ins, string asmstr> {
  field bits<64> Inst = opcode;
  dag OutOperandList = outs;
  dag InOperandList = ins;
  string AsmString = asmstr;
}

def SHIFT_RIGHT_1 : MicrocodeInst<0x0000000000000000, 
  (outs Reg:$dst), (ins Reg:$src, i5imm:$amt), "shift.r $dst, $amt"> {
  let Inst{63} = 0;    // SHIFT_DIR = Right
  let Inst{62} = 0;    // SHIFT_LOAD = 0
  let Inst{61} = 1;    // SHIFT_EN = 1
  let Inst{60-56} = 1; // SHIFT_AMT = 1
}
```

### Application to `SBB-09`:
Instead of writing error-prone manual bitmask shifting in Rust:
```rust
// Fragile manual approach
let word = (shift_dir << 63) | (shift_load << 62) | (shift_en << 61);
```
Our compiler adopts a TableGen-inspired declarative macro system or RON/YAML schema. If microcode bit assignments change in silicon (e.g. SBB-03 expanding from 15 to 16 bits), the entire compiler frontend, backend, disassembler, and emulator update automatically from a single declarative source.
