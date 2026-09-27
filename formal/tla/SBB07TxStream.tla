---------------------------- MODULE SBB07TxStream ----------------------------
(***************************************************************************)
(* SBB-07 TX streaming with HOST_DREQ flow control, clock-cycle accurate.  *)
(*                                                                         *)
(* One TLA+ step = one rising edge of clk.  The host drives ui_in between  *)
(* edges, asynchronously to clk; it may hold any phase longer than its     *)
(* minimum, which covers every host clock ratio and synchronizer jitter.   *)
(*                                                                         *)
(* Transcribed from commit e9fc44f (SBB-07 unchanged through c403138);  *)
(* Reserve = TRUE adds fix F2, Sticky = "gated" the DMA_REQ_TRIG gating    *)
(* and Depth = 4 the SBB-06 FIFO, which together are the current RTL.      *)
(*   sync0..2, riseD   sbb07_framer.sv ui_sync0/1/2, strobe_rise_d          *)
(*   fstate, beat, wbuf, push                                               *)
(*                     sbb07_framer.sv ST_IDLE / ST_DATA_WRITE, CMD_TX_FIFO *)
(*   q                 the SBB-06 TX FIFO (Depth = 4, sbb06_fifo.sv), or    *)
(*                     proto_core's holding register before SBB-06          *)
(*                     (Depth = 1); same push/pop timing                    *)
(*   dreqReg           sbb07_host.sv tx_ready / host_dreq / host_dreq_reg   *)
(*                                                                         *)
(* Nibble values are abstracted to the id of the word they belong to, so   *)
(* a pushed word is "clean" iff all 8 positions carry the same id.         *)
(***************************************************************************)
EXTENDS Integers, Sequences

CONSTANTS
    N,          \* words the host streams in one CMD_TX_FIFO burst
    Depth,      \* TX FIFO depth: 4 = SBB-06 (current RTL), 1 = holding register before it
    Wm,         \* CSR_DMA_CTRL[3:2] watermark (DMA enabled, dir = TX)
    Th, Tl,     \* host minimum strobe high / low time, in clk cycles
    HostSync,   \* clk cycles between the DREQ pad and the value the host acts on
    HostMode,   \* "no_dreq" (firmware before F3) | "dreq_per_word" (SBB-07 2.5)
    Sticky,     \* microcode DMA_REQ_TRIG: "off" = never used; "raw" = the sticky
                \* request forces DREQ (RTL before SBB-06); "gated" = it forces
                \* DREQ only with tx_space (current RTL)
    Reserve     \* TRUE = current RTL, fix F2 (tx_word_open, tx_space): a word
                \* counts against free space from its first nibble, not from
                \* its push, and DREQ never advertises more space than Depth;
                \* FALSE = RTL up to c403138

ASSUME N \in 1..6 /\ Depth \in 1..4 /\ Wm \in 0..3
ASSUME Th \in 1..8 /\ Tl \in 1..8 /\ HostSync \in 0..4
ASSUME HostMode \in {"no_dreq", "dreq_per_word"} /\ Reserve \in BOOLEAN
ASSUME Sticky \in {"off", "raw", "gated"}

Ids == 0..N                                  \* 0 = never written / header
Pin == [s : {0, 1}, c : {0, 1}, tag : {0, 1}, w : Ids]
Idle == [s |-> 0, c |-> 0, tag |-> 0, w |-> 0]
Word == [0..7 -> Ids]                        \* tx_wbuf, one id per nibble

VARIABLES
    pins,                  \* ui_in during the coming cycle
    sync0, sync1, sync2,   \* ui_sync0/1/2
    riseD,                 \* strobe_rise_d
    fstate, beat, wbuf,    \* framer state, beat_cnt, tx_wbuf
    push,                  \* tx_fifo_push (registered pulse)
    q,                     \* TX FIFO / holding register contents
    dreqReg,               \* host_dreq_reg = uo_out[6]
    sticky,                \* ucode_dma_sticky
    seen,                  \* host-side synchronizer pipeline for DREQ
    hphase, hk, hb, hcnt,  \* host driver: phase, word, beat (-1 = header), cycles in phase
    delivered,             \* ghost: words taken by the serializer, in order
    overflow,              \* ghost: a push landed on a full FIFO
    tick                   \* ghost: toggles every edge

vars == <<pins, sync0, sync1, sync2, riseD, fstate, beat, wbuf, push, q,
          dreqReg, sticky, seen, hphase, hk, hb, hcnt, delivered, overflow, tick>>

HostSeen == IF HostSync = 0 THEN dreqReg ELSE seen[HostSync]

Occ == Len(q)
InFlight == (fstate = "DATA_WRITE" /\ beat # 0) \/ push
OccEff == IF Reserve THEN Occ + (IF InFlight THEN 1 ELSE 0) ELSE Occ

\* sbb07_host.sv tx_ready, CSR_DMA_CTRL = {Wm, dir=0, en=1}
\* (F2 patch: tx_space = ~full && occ_eff < TX_FIFO_DEPTH gates every watermark)
WmReady == CASE Wm = 3 -> OccEff = 0
             [] Wm = 2 -> OccEff <= 1
             [] Wm = 1 -> OccEff <= 2
             [] Wm = 0 -> OccEff < Depth
TxReady == IF Reserve THEN OccEff < Depth /\ WmReady ELSE WmReady
TxSpace == OccEff < Depth                         \* tx_space (with Reserve)

Init ==
    /\ pins = Idle /\ sync0 = Idle /\ sync1 = Idle /\ sync2 = Idle
    /\ riseD = FALSE
    /\ fstate = "IDLE" /\ beat = 0
    /\ wbuf = [i \in 0..7 |-> 0]
    /\ push = FALSE
    /\ q = <<>>
    /\ dreqReg = FALSE
    /\ sticky = FALSE
    /\ seen = [i \in 1..HostSync |-> FALSE]
    /\ hphase = "start" /\ hk = 1 /\ hb = -1 /\ hcnt = 0
    /\ delivered = <<>>
    /\ overflow = FALSE
    /\ tick = FALSE

-----------------------------------------------------------------------------
(* Host driver.  hmove = TRUE: take the next transition as soon as allowed; *)
(* hmove = FALSE: hold the current pins for one more cycle.                 *)

NibblePins(k, b) == [s |-> 1, c |-> 0, tag |-> b % 2, w |-> k]
HeaderPins == [s |-> 1, c |-> 1, tag |-> 0, w |-> 0]   \* RNW=0, CMD_TX_FIFO

\* May the host raise the strobe for nibble 0 of word k now?
MayStartWord == HostMode = "no_dreq" \/ HostSeen

Host(hmove) ==
    CASE hphase = "start" ->
            IF hmove THEN /\ pins' = HeaderPins /\ hphase' = "high" /\ hcnt' = 1
                          /\ UNCHANGED <<hk, hb>>
                     ELSE /\ UNCHANGED <<pins, hphase, hk, hb, hcnt>>
      [] hphase = "high" ->
            IF hcnt >= Th /\ hmove
            THEN /\ pins' = [pins EXCEPT !.s = 0] /\ hphase' = "low" /\ hcnt' = 1
                 /\ UNCHANGED <<hk, hb>>
            ELSE /\ hcnt' = IF hcnt < Th THEN hcnt + 1 ELSE hcnt
                 /\ UNCHANGED <<pins, hphase, hk, hb>>
      [] hphase = "low" ->
            LET lastOfWord == hb = 7
                nk == IF lastOfWord THEN hk + 1 ELSE hk
                nb == IF lastOfWord THEN 0 ELSE hb + 1
                startsWord == nb = 0
            IN
            IF hcnt >= Tl /\ hmove /\ nk <= N /\ (startsWord => MayStartWord)
            THEN /\ pins' = NibblePins(nk, nb) /\ hphase' = "high" /\ hcnt' = 1
                 /\ hk' = nk /\ hb' = nb
            ELSE IF hcnt >= Tl /\ nk > N
                 THEN /\ hphase' = "done" /\ UNCHANGED <<pins, hk, hb, hcnt>>
                 ELSE /\ hcnt' = IF hcnt < Tl THEN hcnt + 1 ELSE hcnt
                      /\ UNCHANGED <<pins, hphase, hk, hb>>
      [] hphase = "done" -> UNCHANGED <<pins, hphase, hk, hb, hcnt>>

-----------------------------------------------------------------------------
(* Framer: sbb07_framer.sv, CMD_TX_FIFO path.  All headers in this model    *)
(* are valid CMD_TX_FIFO headers, so the CSR/SRAM/RX branches are not       *)
(* reachable and are not modelled.                                          *)

Framer ==
    /\ sync0' = pins /\ sync1' = sync0 /\ sync2' = sync1
    /\ riseD' = (sync1.s = 1 /\ sync2.s = 0)
    /\ IF ~riseD
       THEN /\ push' = FALSE /\ UNCHANGED <<fstate, beat, wbuf>>
       ELSE IF sync1.c = 1
            THEN \* ST_IDLE header, or re-synchronising header in ST_DATA_WRITE
                 /\ fstate' = "DATA_WRITE" /\ beat' = 0 /\ push' = FALSE
                 /\ UNCHANGED wbuf
            ELSE IF fstate = "DATA_WRITE" /\ sync1.tag = beat % 2
                 THEN /\ wbuf' = [wbuf EXCEPT ![beat] = sync1.w]
                      /\ push' = (beat = 7)
                      /\ beat' = IF beat = 7 THEN 0 ELSE beat + 1
                      /\ UNCHANGED fstate
                 ELSE \* data beat in ST_IDLE, or tag mismatch: abort
                      /\ fstate' = "IDLE" /\ push' = FALSE /\ UNCHANGED <<beat, wbuf>>

(* TX FIFO (sbb06_fifo.sv) or holding register (proto_core.sv:76-88 before *)
(* SBB-06) and the serializer (SHIFT_LOAD | TX_FIFO_POP).  push is the      *)
(* registered framer strobe; the word is tx_wbuf at this edge.  A push to a *)
(* full FIFO is dropped by SBB-06 and overwrote the holding register        *)
(* before it; either way it sets overflow, and NoOverflow fails.            *)
Fifo(pop) ==
    LET afterPop == IF pop THEN Tail(q) ELSE q
    IN
    /\ pop => Len(q) > 0
    /\ delivered' = IF pop THEN Append(delivered, Head(q)) ELSE delivered
    /\ IF push
       THEN IF Len(afterPop) < Depth
            THEN /\ q' = Append(afterPop, wbuf) /\ UNCHANGED overflow
            ELSE /\ q' = IF Depth = 1
                          THEN Append(SubSeq(afterPop, 1, Len(afterPop) - 1), wbuf)
                          ELSE afterPop
                 /\ overflow' = TRUE
       ELSE /\ q' = afterPop /\ UNCHANGED overflow

Dreq(trig) ==
    /\ sticky' = IF trig THEN TRUE ELSE IF push THEN FALSE ELSE sticky
    /\ dreqReg' = CASE Sticky = "gated" -> TxReady \/ (sticky /\ TxSpace)
                    [] Sticky = "raw"   -> TxReady \/ sticky
                    [] OTHER            -> TxReady
    /\ seen' = IF HostSync = 0 THEN seen
               ELSE [i \in 1..HostSync |-> IF i = 1 THEN dreqReg ELSE seen[i - 1]]

Step(hmove, pop, trig) ==
    /\ Host(hmove)
    /\ Framer
    /\ Fifo(pop)
    /\ Dreq(trig)
    /\ tick' = ~tick

Trigs == IF Sticky = "off" THEN {FALSE} ELSE BOOLEAN

Next == \E hmove \in BOOLEAN, pop \in BOOLEAN, trig \in Trigs : Step(hmove, pop, trig)

HostProgress == \E pop \in BOOLEAN, trig \in Trigs : Step(TRUE, pop, trig)
Serialize    == \E hmove \in BOOLEAN, trig \in Trigs : Step(hmove, TRUE, trig)

Spec == Init /\ [][Next]_vars
             /\ WF_vars(Next) /\ WF_vars(HostProgress) /\ WF_vars(Serialize)

-----------------------------------------------------------------------------
(* Properties                                                               *)

TypeOK ==
    /\ pins \in Pin /\ sync0 \in Pin /\ sync1 \in Pin /\ sync2 \in Pin
    /\ riseD \in BOOLEAN /\ push \in BOOLEAN /\ dreqReg \in BOOLEAN /\ sticky \in BOOLEAN
    /\ fstate \in {"IDLE", "DATA_WRITE"} /\ beat \in 0..7 /\ wbuf \in Word
    /\ Len(q) <= Depth
    /\ hphase \in {"start", "high", "low", "done"}

\* REQ-VER-TLA-01: no FIFO overflow while the host obeys HOST_DREQ.
NoOverflow == ~overflow

\* Every word the serializer takes is one whole host word, in send order,
\* none lost and none duplicated.
Clean(w) == \A i \in 0..7 : w[i] = w[0]
InOrder == \A i \in 1..Len(delivered) : Clean(delivered[i]) /\ delivered[i][0] = i

\* Liveness / deadlock freedom: the whole burst is eventually delivered.
AllDelivered == <>(Len(delivered) = N)

=============================================================================
