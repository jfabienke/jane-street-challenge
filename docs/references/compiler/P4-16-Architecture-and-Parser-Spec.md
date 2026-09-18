# P4-16 Architecture & Parser State Machine Reference

> **Document Status:** Reference Specification & Architectural Guide  
> **Primary Standards:** P4-16 Language Specification (p4.org), Portable Switch Architecture (PSA), P4Runtime v1.3  
> **Relevance to Protocol ASIC:** Informs the parser state machine grammar, bitfield extraction primitives, match-action packet filtering, and data-plane / control-plane API separation in `SBB-09`.

---

## 1. Executive Summary & Core Paradigms

P4 (Programming Protocol-Independent Packet Processors) is the open standard domain-specific language designed for programming reconfigurable networking data planes (e.g., switches, DPUs like AMD Pensando and NVIDIA BlueField, and SmartNICs).

P4 introduces three core architectural concepts directly applicable to our protocol emulator ASIC compiler:
1. **Explicit Parser Finite State Machine (FSM):** Structured parsing of serialized byte/bit streams into structured headers using `extract`, `lookahead`, and `select` expressions.
2. **Match-Action Pipeline:** Decoupled table-driven match operations (exact, ternary, range) triggering primitive datapath actions.
3. **P4Runtime Control-Plane Interface:** Separation of hardware packet-forwarding rules from host controller software.

---

## 2. P4-16 Parser State Machine Model

In P4-16, the packet parser is modeled as a deterministic finite state machine (FSM) operating over an incoming bitstream:

```p4
parser ProtocolParser(packet_in packet, out Headers hdr) {
    state start {
        transition parse_ethernet;
    }

    state parse_ethernet {
        packet.extract(hdr.ethernet);
        transition select(hdr.ethernet.etherType) {
            0x0800: parse_ipv4;
            0x0806: parse_arp;
            0x8100: parse_vlan;
            default: accept;
        }
    }

    state parse_ipv4 {
        packet.extract(hdr.ipv4);
        transition select(hdr.ipv4.protocol) {
            6: parse_tcp;
            17: parse_udp;
            default: accept;
        }
    }

    state accept {
        // Successful parsing termination
    }

    state reject {
        // Parsing error or framing violation
    }
}
```

### 2.1 Parser Transitions and `select` Semantics
- **`transition <target_state>;`**: Unconditional jump to the next parser state.
- **`transition select(<expressions>) { <cases> }`**: Evaluates lookahead or extracted header fields against patterns (constants, bitmasks, or `default`).
- **Terminal States:** Every parser terminates in either `accept` (valid packet handed to pipeline) or `reject` (framing error, dropping packet or asserting exception).
- **Execution Rule:** A transition statement MUST be the final statement of a parser state block.

---

## 3. Match-Action Abstraction for Hardware Filtering

P4 splits packet processing into **Match** (identifying key fields in the parsed header vector) and **Action** (invoking datapath primitives):

```p4
table SymbolFilterTable {
    key = {
        hdr.market_data.symbol_hash : exact;
    }
    actions = {
        forward_to_host;
        drop_packet;
    }
    size = 1024;
    default_action = drop_packet();
}
```

### Application to ASIC High-Performance Stretch Goals:
- **Zero-Latency HFT Filtering (Stretch §2.5):** In our protocol compiler (`SBB-09`), the P4 match-action table syntax compiles directly into `SBB-01` symbol hash inspection and `SBB-03` branch-to-drop logic. If the symbol hash fails the match table, the ASIC drops the packet before FIFO insertion, consuming **0% host DMA and CPU cycles**.

---

## 4. Control-Plane Separation: P4Runtime & DPU Co-Design

In P4 systems, the compiler emits two artifacts:
1. **Target Pipeline Configuration:** The raw binary microcode/match-action tables configured into the ASIC silicon pipeline.
2. **P4Runtime Schema (Protobuf / gRPC):** Strongly typed message schemas and APIs allowing the host CPU controller to manage tables, poll telemetry counters, and stream raw packet buffers.

### Direct Mapping to Protocol ASIC Co-Design:
Our Rust compiler acts as a P4-style dual-target generator:
- **ASIC Target:** 64-bit VLIW microcode binaries loaded into SRAM or streamed over `ui_in`.
- **Embassy Host Target:** Type-safe Rust structs (`#[repr(C)]`), zero-copy packet serializers, and async event handlers running on the RP2040 companion MCU over DMA.
