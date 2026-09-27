------------------------------- MODULE SBB07Irq -------------------------------
(***************************************************************************)
(* SBB-07 interrupt status path: edge detectors, CSR_IRQ_STATUS latch,     *)
(* host W1C clear and the registered IRQ_LINE pad (uo_out[7]).             *)
(*                                                                         *)
(* One TLA+ step = one rising edge of clk.  Every register below is        *)
(* transcribed from rtl/sbb07_host/sbb07_csr_bank.sv and sbb07_host.sv;    *)
(* line references are to commit e9fc44f (unchanged in c403138).        *)
(*                                                                         *)
(*   cond[b]   the level/pulse feeding edge detector b (tx_fifo_empty,     *)
(*             ~rx_fifo_empty, tx|rx_frame_done, core_error,               *)
(*             ucode_irq_assert): csr_bank.sv:135-139                      *)
(*   prev[b]   prev_* registers, csr_bank.sv:151-156, re-arm :159-166     *)
(*   status    csr_irq_status, latch :242-246, W1C :328-331               *)
(*   line      irq_line_reg <= |(status & mask), sbb07_host.sv            *)
(*                                                                         *)
(* The host is abstracted to the two instants that matter: the clock edge  *)
(* at which the framer snapshots CSR_IRQ_STATUS for a read                 *)
(* (csr_read_snapshot, sbb07_framer.sv strobe_fall branch) and the edge at *)
(* which host_csr_we writes it (W1C).  Between them any number of cycles   *)
(* may pass, which covers every beat timing the framer accepts.            *)
(*                                                                         *)
(* Rtl selects the RTL generation of the status/clear logic:               *)
(*   "G0"  57894c8  W1C overwrites the whole vector (drops same-cycle      *)
(*                  edges), no re-arm                                      *)
(*   "G1"  f70b04f  W1C preserves same-cycle edges, no re-arm              *)
(*   "G2"  17ae10c..c403138  G1 + re-arm of level sources on W1C          *)
(*   "G3"  current RTL, fix F1: G2 + preserve every event since the last   *)
(*         status read (irq_since_read, host_csr_rd_take)                  *)
(***************************************************************************)
EXTENDS FiniteSets

CONSTANTS
    Bits,        \* modelled status bits
    LevelBits,   \* bits whose source is a level with W1C re-arm (tx_empty, rx_ready)
    Rtl          \* "G0" | "G1" | "G2" | "G3"

ASSUME LevelBits \subseteq Bits
ASSUME Rtl \in {"G0", "G1", "G2", "G3"}

PulseBits == Bits \ LevelBits

VARIABLES
    cond,        \* [Bits -> BOOLEAN] detector inputs during the coming cycle
    prev,        \* [Bits -> BOOLEAN] prev_* registers
    status,      \* SUBSET Bits       csr_irq_status
    line,        \* BOOLEAN           irq_line_reg (mask = all ones)
    hstate,      \* "idle" | "pending"  host driver: nothing read / holding a snapshot to clear
    snap,        \* SUBSET Bits       the snapshot the host will write back (W1C)
    sinceRead,   \* SUBSET Bits       G3 only: events latched since the last snapshot
    \* ghost state (not hardware) used to state the properties
    uncovered,   \* events that happened after the last snapshot showing their bit
    evt,         \* edges detected at the most recent clock edge
    tick         \* clock phase ghost, toggles every edge, so that an idle
                 \* cycle is still a real (non-stuttering) step

vars == <<cond, prev, status, line, hstate, snap, sinceRead, uncovered, evt, tick>>

Rearm == Rtl \in {"G2", "G3"}

TypeOK ==
    /\ cond \in [Bits -> BOOLEAN]
    /\ prev \in [Bits -> BOOLEAN]
    /\ status \subseteq Bits
    /\ line \in BOOLEAN
    /\ hstate \in {"idle", "pending"}
    /\ snap \subseteq Bits
    /\ sinceRead \subseteq Bits
    /\ uncovered \subseteq Bits
    /\ evt \subseteq Bits
    /\ tick \in BOOLEAN

\* Reset state (csr_bank.sv:143-149): every prev_* is "condition absent"
\* (prev_tx_empty=0, prev_rx_empty=1), so a condition present at reset
\* release produces an edge on the first cycle.
Init ==
    /\ cond \in [Bits -> BOOLEAN]
    /\ prev = [b \in Bits |-> FALSE]
    /\ status = {}
    /\ line = FALSE
    /\ hstate = "idle"
    /\ snap = {}
    /\ sinceRead = {}
    /\ uncovered = {}
    /\ evt = {}
    /\ tick = FALSE

Edges == {b \in Bits : cond[b] /\ ~prev[b]}

\* act: "none"  no host CSR access at this edge
\*      "read"  framer snapshots CSR_IRQ_STATUS (value before this edge)
\*      "clear" host_csr_we to CSR_IRQ_STATUS with wdata = snap
Step(nc, act) ==
    LET E == Edges
        w == IF act = "clear" THEN snap ELSE {}
    IN
    /\ cond' = nc
    /\ prev' = [b \in Bits |->
                  IF Rearm /\ act = "clear" /\ b \in w /\ b \in LevelBits /\ cond[b]
                  THEN FALSE          \* re-arm: force a fresh edge next cycle
                  ELSE cond[b]]
    /\ status' = CASE act # "clear"   -> status \cup E
                   [] Rtl = "G0"      -> status \ w
                   [] Rtl \in {"G1", "G2"} -> (status \ w) \cup E
                   [] Rtl = "G3"      -> (status \ w) \cup sinceRead \cup E
    /\ sinceRead' = IF act = "read" THEN E ELSE sinceRead \cup E
    /\ line' = (status # {})
    /\ snap' = IF act = "read" THEN status ELSE snap
    /\ hstate' = CASE act = "read"  -> IF status = {} THEN "idle" ELSE "pending"
                   [] act = "clear" -> "idle"
                   [] OTHER         -> hstate
    /\ uncovered' = (uncovered \ (IF act = "read" THEN status ELSE {})) \cup E
    /\ evt' = E
    /\ tick' = ~tick

HostActs == IF hstate = "idle" THEN {"none", "read"} ELSE {"none", "read", "clear"}

Next == \E nc \in [Bits -> BOOLEAN], act \in HostActs : Step(nc, act)

\* The interrupt service routine eventually runs when IRQ_LINE is high,
\* and eventually writes back what it read.
HostService ==
    \E nc \in [Bits -> BOOLEAN] :
        \/ hstate = "idle" /\ line /\ Step(nc, "read")
        \/ hstate = "pending" /\ Step(nc, "clear")

\* The clock never stops (WF on Next), and the ISR is weakly fair.
Spec == Init /\ [][Next]_vars /\ WF_vars(Next) /\ WF_vars(HostService)

-----------------------------------------------------------------------------
(* Properties                                                               *)

\* ARS REQ-VER-TLA-01, literal reading: an event detected in the same cycle
\* as a host W1C write is never dropped (this is what f70b04f fixed).
SameCycleNoLoss == evt \subseteq status

\* No silent loss: an event the host has not yet seen (no snapshot showing
\* its bit since it happened) is still latched.  Stated for pulse sources;
\* level sources are covered by LevelArmed.
NoSilentLoss == \A b \in PulseBits : b \in uncovered => b \in status

\* Lost-wakeup freedom for level sources: while the condition holds, either
\* the bit is set or an edge is about to fire (this is what 17ae10c's
\* re-arm, "Defect 2", fixed).
LevelArmed == \A b \in LevelBits : ~(cond[b] /\ prev[b] /\ b \notin status)

\* Liveness: once events stop arriving, the host eventually has seen every
\* pulse event (an event storm can keep a bit permanently "unseen" simply
\* by re-firing at every snapshot, so the antecedent is needed).
EventuallySeen == <>[](evt = {}) => <>[](uncovered \cap PulseBits = {})

=============================================================================
