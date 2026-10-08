---------------------------- MODULE SBB07RxStream ----------------------------
(***************************************************************************)
(* SBB-07/SBB-06 RX streaming: SBB-01 frames into the RX FIFO, host reads  *)
(* them with CMD_RX_FIFO paced by HOST_DREQ.  Clock-cycle accurate.        *)
(*                                                                         *)
(* One TLA+ step = one rising edge of clk.  The host drives ui_in between  *)
(* edges, asynchronously to clk, and may hold any phase longer than its    *)
(* minimum.  The deserializer may complete a frame at any edge.            *)
(*                                                                         *)
(* Transcribed from the SBB-06 integration (sbb06_fifo.sv, sbb07_framer.sv *)
(* CMD_RX_FIFO read path, sbb07_host.sv rx_avail):                          *)
(*   sync0..2, riseD, fallD  ui_sync0/1/2, strobe_rise_d, strobe_fall_d    *)
(*   fstate, beat            ST_IDLE / ST_DATA_READ, beat_cnt              *)
(*   uo                      uo_data_out: which word/nibble is on the pins  *)
(*   popReg, popped          rx_fifo_pop (registered, beat 7), rx_popped    *)
(*   q                       RX FIFO contents (word ids), first-word-fall-   *)
(*                           through head, pop on empty ignored, push on    *)
(*                           full dropped                                   *)
(*   dreqReg                 host_dreq_reg, CSR_DMA_CTRL = RX, wm 00         *)
(*                                                                         *)
(* Switches for the two framer/bridge measures added with SBB-06:          *)
(*   Reserve  rx_word_open: the word under read stops counting as          *)
(*            available from its first nibble (RX mirror of F2)            *)
(*   Refresh  nibble 0 of the next word is re-registered while the host    *)
(*            is between words (it is otherwise registered at the fall of   *)
(*            the previous word's last beat, when the FIFO may be empty)   *)
(***************************************************************************)
EXTENDS Integers, Sequences, FiniteSets

CONSTANTS
    N,          \* frames the deserializer completes
    Depth,      \* RX FIFO depth (4 in RTL; smaller values shrink the model)
    Beats,      \* nibble beats per word (8 in RTL)
    Th, Tl,     \* host minimum strobe high / low time, clk cycles
    HostSync,   \* clk cycles between the DREQ pad and the value the host acts on
    Sticky,     \* microcode DMA_REQ_TRIG: "off" | "raw" (forces DREQ) | "gated" (only with rx_avail)
    Reserve,    \* rx_word_open reservation in rx_avail
    Refresh,    \* nibble-0 refresh between words
    StatusWords \* set of word IDs that represent tagged status words (Layer 1 contract)

ASSUME N \in 1..6 /\ Depth \in 1..4 /\ Beats \in 1..8
ASSUME Th \in 1..8 /\ Tl \in 1..8 /\ HostSync \in 0..4
ASSUME Reserve \in BOOLEAN /\ Refresh \in BOOLEAN /\ Sticky \in {"off", "raw", "gated"}
ASSUME StatusWords \subseteq 1..N

Ids         == 0..N                                  \* 0 = stale / never-written storage
IsStatus(w) == w \in StatusWords
Nib         == [w : Ids, k : 0..7, isStatus : BOOLEAN] \* nibble k of word w with status tag
Pin         == [s : {0, 1}, c : {0, 1}]
Idle        == [s |-> 0, c |-> 0]

VARIABLES
    pins, sync0, sync1, sync2, riseD, fallD,
    fstate, beat, uo, popReg, popped,
    q, stale,              \* FIFO contents; what the head reads when empty
    dreqReg, seen, sticky,
    hphase, hb, hcnt, hbuf,   \* host: phase, beat (-1 = header), cycles, nibbles of current word
    nextId, dropped,       \* deserializer: next frame id, frames lost to a full FIFO
    delivered,             \* ghost: words the host assembled
    tick

vars == <<pins, sync0, sync1, sync2, riseD, fallD, fstate, beat, uo, popReg, popped,
          q, stale, dreqReg, seen, sticky, hphase, hb, hcnt, hbuf, nextId, dropped,
          delivered, tick>>

HostSeen == IF HostSync = 0 THEN dreqReg ELSE seen[HostSync]
FifoHead == IF Len(q) > 0 THEN Head(q) ELSE stale
Occ      == Len(q)
Open     == fstate = "READ" /\ beat # 0 /\ ~popped
RxAvail  == IF Reserve THEN Occ > 0 /\ ~(Open /\ Occ <= 1) ELSE Occ > 0

Init ==
    /\ pins = Idle /\ sync0 = Idle /\ sync1 = Idle /\ sync2 = Idle
    /\ riseD = FALSE /\ fallD = FALSE
    /\ fstate = "IDLE" /\ beat = 0
    /\ uo = [w |-> 0, k |-> 0, isStatus |-> FALSE]
    /\ popReg = FALSE /\ popped = FALSE
    /\ q = <<>> /\ stale = 0
    /\ dreqReg = FALSE /\ sticky = FALSE
    /\ seen = [i \in 1..HostSync |-> FALSE]
    /\ hphase = "start" /\ hb = -1 /\ hcnt = 0 /\ hbuf = <<>>
    /\ nextId = 1 /\ dropped = {}
    /\ delivered = <<>>
    /\ tick = FALSE

-----------------------------------------------------------------------------
(* Host: header, then per word: wait for DREQ, Beats x (high Th, sample the *)
(* pins just before dropping the strobe, low Tl).                          *)

Host(hmove) ==
    CASE hphase = "start" ->
            IF hmove THEN /\ pins' = [s |-> 1, c |-> 1] /\ hphase' = "high" /\ hcnt' = 1
                          /\ UNCHANGED <<hb, hbuf, delivered>>
                     ELSE UNCHANGED <<pins, hphase, hb, hcnt, hbuf, delivered>>
      [] hphase = "high" ->
            IF hcnt >= Th /\ hmove
            THEN /\ pins' = [pins EXCEPT !.s = 0] /\ hphase' = "low" /\ hcnt' = 1
                 /\ UNCHANGED hb
                 /\ IF hb >= 0                       \* data beat: sample uo now
                    THEN LET nb == Append(hbuf, uo) IN
                         IF hb = Beats - 1
                         THEN /\ delivered' = Append(delivered, nb) /\ hbuf' = <<>>
                         ELSE /\ hbuf' = nb /\ UNCHANGED delivered
                    ELSE UNCHANGED <<hbuf, delivered>>
            ELSE /\ hcnt' = IF hcnt < Th THEN hcnt + 1 ELSE hcnt
                 /\ UNCHANGED <<pins, hphase, hb, hbuf, delivered>>
      [] hphase = "low" ->
            LET nb == IF hb = Beats - 1 THEN 0 ELSE hb + 1
                startsWord == nb = 0
            IN
            IF hcnt >= Tl /\ hmove /\ (startsWord => HostSeen)
            THEN /\ pins' = [s |-> 1, c |-> 0] /\ hphase' = "high" /\ hcnt' = 1
                 /\ hb' = nb /\ UNCHANGED <<hbuf, delivered>>
            ELSE /\ hcnt' = IF hcnt < Tl THEN hcnt + 1 ELSE hcnt
                 /\ UNCHANGED <<pins, hphase, hb, hbuf, delivered>>

-----------------------------------------------------------------------------
(* Framer CMD_RX_FIFO read path.                                           *)

Framer ==
    /\ sync0' = pins /\ sync1' = sync0 /\ sync2' = sync1
    /\ riseD' = (sync1.s = 1 /\ sync2.s = 0)
    /\ fallD' = (sync1.s = 0 /\ sync2.s = 1)
    /\ popReg' = (riseD /\ sync1.c = 0 /\ fstate = "READ" /\ beat = Beats - 1)
    /\ popped' = IF popReg THEN TRUE ELSE IF beat = 0 THEN FALSE ELSE popped
    /\ IF riseD /\ sync1.c = 1
       THEN fstate' = "READ"                    \* CMD_RX_FIFO header
       ELSE UNCHANGED fstate
    /\ CASE riseD /\ sync1.c = 1 ->
              /\ beat' = 0 /\ UNCHANGED uo
         [] fallD /\ fstate = "READ" /\ sync1.c = 1 ->      \* header beat fall
              /\ beat' = 0 /\ uo' = [w |-> FifoHead, k |-> 0, isStatus |-> IsStatus(FifoHead)]
         [] fallD /\ fstate = "READ" /\ sync1.c = 0 ->      \* data beat fall
              IF beat = Beats - 1
              THEN /\ beat' = 0 /\ uo' = [w |-> FifoHead, k |-> 0, isStatus |-> IsStatus(FifoHead)]
              ELSE /\ beat' = beat + 1 /\ uo' = [w |-> FifoHead, k |-> beat + 1, isStatus |-> IsStatus(FifoHead)]
         [] Refresh /\ fstate = "READ" /\ beat = 0
                    /\ sync0.s = 0 /\ sync1.s = 0 /\ sync2.s = 0 ->  \* between words
              /\ UNCHANGED beat /\ uo' = [w |-> FifoHead, k |-> 0, isStatus |-> IsStatus(FifoHead)]
         [] OTHER -> UNCHANGED <<beat, uo>>

(* RX FIFO (sbb06_fifo.sv) with the deserializer as its writer.            *)
Fifo(push) ==
    LET doPop  == popReg /\ Occ > 0
        doPush == push /\ nextId <= N /\ (Occ < Depth \/ doPop)
        afterPop == IF doPop THEN Tail(q) ELSE q
    IN
    /\ q' = IF doPush THEN Append(afterPop, nextId) ELSE afterPop
    \* Head when empty: never the next frame.  The RTL shows mem[rd_ptr], a
    \* word from an earlier lap or unwritten storage; the model shows the last
    \* popped word, which is just as wrong for the next frame.
    /\ stale' = IF doPop THEN Head(q) ELSE stale
    /\ nextId' = IF push /\ nextId <= N THEN nextId + 1 ELSE nextId
    /\ dropped' = IF push /\ nextId <= N /\ ~doPush THEN dropped \cup {nextId} ELSE dropped

Dreq(trig) ==
    /\ sticky' = IF trig THEN TRUE ELSE IF popReg THEN FALSE ELSE sticky
    /\ dreqReg' = CASE Sticky = "raw" -> RxAvail \/ sticky
                    [] OTHER         -> RxAvail          \* gated: sticky /\ RxAvail adds nothing
    /\ seen' = IF HostSync = 0 THEN seen
               ELSE [i \in 1..HostSync |-> IF i = 1 THEN dreqReg ELSE seen[i - 1]]

Step(hmove, push, trig) ==
    /\ Host(hmove) /\ Framer /\ Fifo(push) /\ Dreq(trig) /\ tick' = ~tick

Trigs == IF Sticky = "off" THEN {FALSE} ELSE BOOLEAN

Next == \E hmove \in BOOLEAN, push \in BOOLEAN, trig \in Trigs : Step(hmove, push, trig)

HostProgress == \E push \in BOOLEAN, trig \in Trigs : Step(TRUE, push, trig)
FramesArrive == \E hmove \in BOOLEAN, trig \in Trigs : Step(hmove, TRUE, trig)

Spec == Init /\ [][Next]_vars
             /\ WF_vars(Next) /\ WF_vars(HostProgress) /\ WF_vars(FramesArrive)

-----------------------------------------------------------------------------
(* Properties                                                               *)

TypeOK ==
    /\ pins \in Pin /\ sync0 \in Pin /\ sync1 \in Pin /\ sync2 \in Pin
    /\ fstate \in {"IDLE", "READ"} /\ beat \in 0..7 /\ uo \in Nib
    /\ Len(q) <= Depth /\ stale \in Ids
    /\ hphase \in {"start", "high", "low"}

\* Frames that were not dropped, in arrival order.
Kept == LET ids == {i \in 1..(nextId - 1) : i \notin dropped}
            RECURSIVE Sorted(_)
            Sorted(S) == IF S = {} THEN <<>>
                         ELSE LET m == CHOOSE x \in S : \A y \in S : x <= y
                              IN <<m>> \o Sorted(S \ {m})
        IN Sorted(ids)

\* Each word the host assembles is one whole frame, nibbles in order, with uniform status tag.
Clean(wd) ==
    /\ \A i \in 1..Beats :
        /\ wd[i].w = wd[1].w
        /\ wd[i].k = i - 1
        /\ wd[i].isStatus = wd[1].isStatus
    /\ wd[1].w # 0

\* REQ-VER-TLA-01 RX: every kept frame is delivered once, in order, intact with correct status tag.
InOrderRx == \A i \in 1..Len(delivered) :
                 /\ Clean(delivered[i])
                 /\ i <= Len(Kept)
                 /\ delivered[i][1].w = Kept[i]
                 /\ delivered[i][1].isStatus = IsStatus(Kept[i])

\* The host never makes the framer pop an empty FIFO.
NoUnderflow == popReg => Len(q) > 0

\* Every kept frame is eventually delivered.
AllDelivered == <>(nextId > N /\ Len(delivered) = N - Cardinality(dropped))

=============================================================================
