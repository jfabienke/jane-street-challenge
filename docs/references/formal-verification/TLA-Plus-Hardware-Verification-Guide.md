# Formal Verification Guide: TLA+ and SymbiYosys for Protocol ASICs

> **Methodology:** 3-Tier "Correctness-by-Construction" Hardware Invariant Pipeline  
> **Tools:** TLA+ (TLC Model Checker), Rust Compiler Typestate, SymbiYosys (SVA formal engine)  

---

## 1. Mathematical Ground Truth: TLA+ Specification

TLA+ (Temporal Logic of Actions) models discrete state transition systems mathematically, enabling exhaustive state-space search to prove safety and liveness invariants.

### Example: Bit-Stuffing & Queue Safety Specification (`BitStuffingQueue.tla`)

```tla
----------------------- MODULE BitStuffingQueue -----------------------
EXTENDS Naturals, Sequences

CONSTANTS MaxQueueDepth, StuffLimit

VARIABLES queue, runCounter, lastBit, busState, inStuffError

TypeInvariant ==
    /\ queue \in Seq(0..1)
    /\ Len(queue) <= MaxQueueDepth
    /\ runCounter \in 0..StuffLimit
    /\ inStuffError \in BOOLEAN

Init ==
    /\ queue = << >>
    /\ runCounter = 0
    /\ lastBit = 1
    /\ busState = 1
    /\ inStuffError = FALSE

\* Action: Transmit normal bit
TxBit(b) ==
    /\ ~inStuffError
    /\ Len(queue) < MaxQueueDepth
    /\ IF b = lastBit
          THEN IF runCounter = StuffLimit
                  \* Violation or must insert stuff bit
                  THEN /\ runCounter' = 0
                       /\ lastBit' = 1 - b
                       /\ queue' = Append(queue, 1 - b)
                  ELSE /\ runCounter' = runCounter + 1
                       /\ lastBit' = b
                       /\ queue' = Append(queue, b)
          ELSE /\ runCounter' = 1
               /\ lastBit' = b
               /\ queue' = Append(queue, b)
    /\ UNCHANGED <<busState, inStuffError>>

\* Safety Invariant: Run counter never strictly exceeds StuffLimit
SafetyNoUnstuffedRuns == runCounter <= StuffLimit

\* Liveness Invariant: Deadlock freeness
LivenessNoDeadlock == []<>(ENABLED TxBit(0) \/ ENABLED TxBit(1))
=====================================================================
```

---

## 2. RTL Mapping: SystemVerilog Assertions (SVA) via SymbiYosys

The mathematical invariants proven in TLA+ translate directly into synthesizable formal assertions checked by SymbiYosys (`sby`):

```systemverilog
`ifdef FORMAL
  // SBB-02 Invariant: After 5 identical bits, the next cycle MUST be a stuff bit
  always @(posedge clk) begin
    if (rst_n && stuff_en) begin
      if (run_counter == 3'd5) begin
        assert (stuff_bit_inserted == 1'b1);
      end
    end
  end

  // SBB-04 Invariant: Bus drive contention protection (no simultaneous drive and external read fight)
  always @(posedge clk) begin
    if (open_drain_mode && (pin_oe == 1'b1)) begin
      assert (pin_out == 1'b0); // Can only actively pull low in open-drain mode
    end
  end

  // SBB-06 Invariant: FIFO occupancy bounded between 0 and 4
  always @(posedge clk) begin
    assert (fifo_occupancy <= 4'd4);
  end
`endif
```
