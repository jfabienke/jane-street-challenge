# formal/tla — TLA+ models of the SBB-07 host bus

This directory holds ARS **REQ-VER-TLA-01** (host bus protocol): cycle-accurate
TLA+ models of the SBB-07 interrupt path, the HOST_DREQ-paced TX stream and,
since SBB-06, the HOST_DREQ-paced RX stream, checked with TLC, plus an Icarus
bench that replays the TLC verdicts on the real RTL. REQ-VER-TLA-02
(transport protocol) is not started.

The IRQ and TX models were transcribed from commit `e9fc44f` (SBB-07 and
`proto_core.sv` are byte-identical through `c403138`); the RX model and the
`DMA_REQ_TRIG` request were added with the SBB-06 FIFO integration
(Release 2.5). Model checking found three bugs in the RTL up to `c403138` and
one in the firmware (F1-F3, fixed in `d9526a3`), and three more when the RX
FIFO was connected (F4-F6, fixed with SBB-06 before any hardware run). Each
model has a switch per fix that selects the RTL before or after it, so every
verdict stays reproducible.

## Summary

| # | Finding | Fix (current tree) | Evidence |
|---|---|---|---|
| F1 | An IRQ event that fires between the host's `CSR_IRQ_STATUS` read and its W1C write-back is cleared without the host ever seeing it (same bit, second event). `IRQ_LINE` drops. RTL up to `c403138`. | `irq_since_read` in `sbb07_csr_bank.sv`: W1C clears only events the host has read (SBB-07 §2.6). Firmware reads before clearing. | TLC `NoSilentLoss` violated for G2, holds for G3; replay A; `tb_sbb07_bus` Test 3C |
| F2 | With the 1-word TX holding register, DREQ-paced streaming overflows unless every beat satisfies **Th + Tl ≥ 7 + D** (D = host DREQ latency in clk). SBB-07 §2.3's 4+4 beat is safe only for D ≤ 1; a PIO with a 2-FF synchronizer and a registered decision (D = 2) is one cycle short. At depth 1 watermarks 01/10 leave DREQ permanently high; depth 4 with wm 00 at 4+4, D = 2 overflows too. RTL up to `c403138`. | `tx_word_open` / `tx_space` in `sbb07_framer.sv` / `sbb07_host.sv`: a word counts against FIFO space from its first nibble, and DREQ never exceeds `TX_FIFO_DEPTH` (SBB-07 §2.5). | TLC sweep (rule exact over 100 configs; fix holds in 315); replay B/C; `tb_proto_core` Test 5 |
| F3 | Rust `write_tx_fifo` (SPI shim path) waited for shim not-busy, never for DREQ; only the Python demo paced on DREQ. | `SpiHostBus::write_tx_fifo` waits for `!busy && dreq` (`wait_dreq`); new `enable_tx_flow_control()`. | TLC `tx_fw_nodreq`; `cargo test` |
| F4 | `CMD_RX_FIFO` read path: nibble 0 of the next word is registered at the fall of the previous word's last beat (or of the header). If the RX FIFO is empty at that moment and a frame lands before the host's next beat, the host reads a stale nibble 0 followed by nibbles 1-7 of the new word. Any beat timing, any host latency. Latent in the SBB-07 read path; reachable once SBB-06 connected an RX FIFO. | Nibble-0 refresh in `sbb07_framer.sv`: while the host is between words (`beat_cnt == 0`, strobe low in all three synchronizer stages) the framer re-registers nibble 0 every cycle (SBB-07 §2.3 item 4). | TLC `rx_no_refresh` (`InOrderRx` violated at beat 8+8, D = 0); replay D (12/12 mismatch without the refresh); `tb_proto_core` Test 7 |
| F5 | RX mirror of F2: `HOST_DREQ = !rx_fifo_empty` stays high until the pop of the word being read takes effect, so a host that checks DREQ before nibble 0 of each word reads past the last word unless **Th + Tl ≥ 7 + D**, the same boundary as TX. | `rx_word_open` from the framer: the word under read stops counting as available from its first beat until its pop (`rx_avail`, `rx_occ_eff` in `sbb07_host.sv`, SBB-07 §2.5). | TLC `--sweep rxrule` (rule exact over 64 configs), `--sweep rxfix`; replay E (5 mismatches without the reservation, exactly where the rule predicts) |
| F6 | The microcode `DMA_REQ_TRIG` sticky request (`ucode_dma_sticky`) forced `HOST_DREQ` whatever the FIFO state: the host could push into a full TX FIFO or read an empty RX FIFO. RTL up to SBB-06 (a documented microcode rule since `a22a496`). | Gated by the direction's availability: `ucode_dma_sticky & (dma_dir ? rx_avail : tx_space)`; SVA `host_dreq |-> tx_space` / `rx_avail`. | TLC `tx_d1/d4_sticky_raw` and `rx_sticky_raw` violated, `*_sticky_gated` hold |

## Layout

| File | What it is |
|---|---|
| `SBB07Irq.tla` | IRQ edge detectors, `csr_irq_status` latch, W1C, re-arm, `IRQ_LINE`, host ISR (read, then W1C of what was read). `Rtl` selects the RTL generation G0..G3; G3 is the current RTL. |
| `SBB07TxStream.tla` | Host driver (beat timing, DREQ synchronizer), framer (`ui_sync0..2`, `strobe_rise_d`, CMD_TX_FIFO nibble assembly, registered push), TX FIFO (SBB-06, depth 4) or the earlier holding register (depth 1), serializer pop, `ucode_dma_sticky`, `host_dreq_reg`. `Reserve = TRUE`, `Sticky = "gated"`, `Depth = 4` is the current RTL. |
| `SBB07RxStream.tla` | Deserializer pushes at arbitrary edges (drop on full), RX FIFO (first-word-fall-through head, stale storage when empty), framer CMD_RX_FIFO read path (`uo_data_out` per beat, registered pop at beat 7, `rx_popped`), `rx_avail`, `ucode_dma_sticky`, host reading nibbles at the end of each high phase. `Reserve = TRUE`, `Refresh = TRUE`, `Sticky = "gated"` is the current RTL. |
| `MC_Irq_HEAD.cfg`, `MC_TxStream_HEAD.cfg`, `MC_RxStream_HEAD.cfg` | Standalone configs for the TLA+ Toolbox / VS Code extension, set to the current RTL (every property holds); the header comment of each names the constant that flips it to a pre-fix RTL and its counterexample. |
| `run_tlc.py` | Runs every model × property, and the four sweeps. Writes `runs/` (git-ignored). |
| `rtl_replay/tb_tla_replay.sv`, `rtl_replay/run_replay.sh` | Icarus bench driving `tt_um_proto_emu` through the TT pins with a cycle-exact host BFM; checks each TLC verdict on the RTL. |
| `proposed/f1_f2_irq_since_read_tx_reserve.patch` | The RTL and regression change for F1/F2 as reviewed; it is applied in the tree and kept only as the review record. |

## Running

TLC needs Java 11 or newer and `tla2tools.jar` (git-ignored):

```sh
cd formal/tla
curl -LO https://github.com/tlaplus/tlaplus/releases/download/v1.8.0/tla2tools.jar
python3 run_tlc.py                 # main table (IRQ, TX, RX), ~5 min on 2 cores
python3 run_tlc.py --sweep rule    # TX before F2: overflow boundary per host latency (100 configs)
python3 run_tlc.py --sweep fix     # TX, current RTL: timings, latencies, depths, watermarks (315 configs)
python3 run_tlc.py --sweep rxrule  # RX without the reservation: boundary per host latency (64 configs)
python3 run_tlc.py --sweep rxfix   # RX, current RTL: timings, latencies, depths (90 configs)
python3 run_tlc.py --only irq_G2 --trace   # keep TLC output (counterexamples) in runs/
```

The results here were produced with TLC2 build 2026.09.25 (rev 8f4bc8b) from
the rolling v1.8.0 release. The IRQ and TX results were reproduced on the Mac
with Java 11.

The RTL replay needs Icarus Verilog 12 or newer:

```sh
formal/tla/rtl_replay/run_replay.sh                       # current tinytapeout/src: 68/68
git worktree add /tmp/pre c403138                         # pre-fix tree, for comparison
formal/tla/rtl_replay/run_replay.sh pre /tmp/pre/tinytapeout/src   # the losses TLC predicts: 44/44
```

The current tree must print `RESULT: 68/68 checks match the TLC predictions`
and the `c403138` tree `RESULT: 44/44 ...` (it has no RX FIFO, so tests D and
E are not built); the script exits non-zero otherwise.

## Model conventions

One TLA+ step is one rising edge of `clk`. Registers are primed variables;
combinational signals are TLA+ definitions over the current state, so
`x' = f(state)` is exactly `x <= f(...)` in an `always_ff`. The host changes
pins between edges, asynchronously, and may hold any phase longer than its
minimum, which covers every host clock ratio and synchronizer jitter. Ghost
variables (`uncovered`, `evt`, `delivered`, `overflow`, `dropped`, `tick`)
exist only to state properties; `tick` toggles every edge so an idle cycle is
a real step and weak fairness on the clock means "the clock never stops".

| Model | RTL (IRQ/TX line numbers at `e9fc44f`) |
|---|---|
| `SBB07Irq.cond`, `prev`, `Edges` | `sbb07_csr_bank.sv` edge detectors 135-139, `prev_*` 151-156 |
| re-arm in `Step` (G2, G3) | `sbb07_csr_bank.sv` 159-166 |
| `status` latch / W1C | `sbb07_csr_bank.sv` 242-246 / 328-331 |
| `sinceRead` (G3) | `sbb07_csr_bank.sv` `irq_since_read` (F1) |
| `line` | `sbb07_host.sv` `irq_line_reg <= \|(status & mask)` |
| host `"read"` | `sbb07_framer.sv` `csr_read_snapshot <= host_csr_rdata` in the `strobe_fall` branch (`host_csr_rd_take`) |
| `SBB07TxStream.sync0..2`, `riseD` | `sbb07_framer.sv` `ui_sync0/1/2`, `strobe_rise_d` |
| `fstate`, `beat`, `wbuf`, `push` | `sbb07_framer.sv` `ST_DATA_WRITE`, `CMD_TX_FIFO`, `tx_wbuf`, `tx_fifo_push` |
| `InFlight` (Reserve) | `sbb07_framer.sv` `tx_word_open` (F2) |
| `q`, `Fifo` | `sbb06_fifo.sv` TX instance (Depth 4: drop on full) or, before SBB-06, `proto_core.sv` 67-93 `tx_holding_reg/valid` (Depth 1: overwrite when full) |
| `TxReady`, `TxSpace`, `sticky`, `dreqReg` | `sbb07_host.sv` `tx_ready`, `tx_space`, `ucode_dma_sticky`, `host_dreq`, `host_dreq_reg` |
| `SBB07RxStream.fallD` | `sbb07_framer.sv` `strobe_fall_d` |
| `fstate = "READ"`, `beat`, `uo` | `sbb07_framer.sv` `ST_DATA_READ` / `CMD_RX_FIFO`, `beat_cnt`, `uo_data_out` (which word and nibble the pins carry) |
| `popReg`, `popped`, `Open` | `sbb07_framer.sv` `rx_fifo_pop` (registered at the beat-7 rise), `rx_popped`, `rx_word_open` (F5) |
| Refresh branch of `Framer` | `sbb07_framer.sv` `rx_between_words` nibble-0 refresh (F4) |
| `q`, `stale`, `Fifo(push)` | `sbb06_fifo.sv` RX instance: head `mem[rd_ptr]`, which still holds the last popped word when empty; `push` = `rx_auto_push` |
| `RxAvail`, `sticky`, `dreqReg` | `sbb07_host.sv` `rx_avail`, `ucode_dma_sticky`, `host_dreq_reg` (`CSR_DMA_CTRL` = RX, wm 00) |
| `HostSync` | host side: clk edges from its first DREQ sample to the edge after which it raises the strobe |

## Results

### IRQ path (`SBB07Irq`, bits {tx_empty (level), frame_done, ucode_irq})

| Generation | SameCycleNoLoss | LevelArmed | NoSilentLoss | EventuallySeen |
|---|---|---|---|---|
| G0 `57894c8`: W1C overwrites the vector | violated | violated | violated | violated |
| G1 `f70b04f`: same-cycle edges kept | holds | violated | violated | violated |
| G2 `17ae10c`..`c403138`: + level re-arm on W1C | holds | holds | **violated** | **violated** |
| G3 current RTL (F1): + keep events since last status read | holds | holds | holds | holds |

`SameCycleNoLoss` is the literal reading of REQ-VER-TLA-01 ("an edge in the
W1C cycle is not dropped"); `NoSilentLoss` is the requirement's intent (an
event the host has not seen is still latched). The model reproduces both
earlier fixes (f70b04f for the first, 17ae10c's "Defect 2" for `LevelArmed`)
before finding F1.

G2 counterexample (TLC, 5 states):

| clk edge | `ucode_irq_assert` before the edge | `csr_irq_status` after | host at this edge |
|---|---|---|---|
| 1 | 1 | {uirq} | (event 1 latched) |
| 2 | 0 | {uirq} | read snapshot = {uirq} |
| 3 | 1 | {uirq} | (event 2: bit already set, no change) |
| 4 | 0 | {} | W1C {uirq}: event 2 cleared unseen, `IRQ_LINE` falls at edge 5 |

The window is not a corner case: between the snapshot (end of the read's
address phase) and the W1C edge the host still clocks two read beats and a
five-beat write, at least about 50 clk cycles at SBB-07's 8-cycle beat, plus
whatever the ISR does between the two transactions.

### TX stream (`SBB07TxStream`, 3 words at depth 1 and 6 at depth 4, host beat 4+4, D = 2 unless noted)

| Case | NoOverflow | InOrder | AllDelivered |
|---|---|---|---|
| firmware before F3, no DREQ check | violated | violated | violated |
| before F2, depth 1, wm 00, D = 0 | holds | holds | holds |
| before F2, depth 1, wm 00, D = 2 | **violated** | **violated** | **violated** |
| before F2, depth 1, wm 00, beat 3+3, D = 0 / 2 | violated | violated | violated |
| before F2, depth 1, wm 00, beat 6+6 / 8+8 | holds | holds | holds |
| before F2, depth 1, wm 01 / 10 | violated | violated | violated |
| before F2, depth 4, wm 00 | **violated** | violated | violated |
| before F2, depth 4, wm 01 / 10 / 11 | holds | holds | holds |
| F2, depth 1 (holding register), wm 00, beat 4+4 and 3+3 | holds | holds | holds |
| F2, depth 1, wm 01 / 10 | holds | holds | holds |
| F2 + ungated `DMA_REQ_TRIG`, depth 1 and depth 4 (F6) | **violated** | violated | violated |
| **current RTL**: F2, depth 4, wm 00 | holds | holds | holds |
| **current RTL**: F2 + `DMA_REQ_TRIG` gated by `tx_space`, depth 1 and depth 4 | holds | holds | holds |

`--sweep rule` (before F2, depth 1, wm 00, Th and Tl in 2..6, D in 0..3)
finds the boundary exactly: overflow if and only if **Th + Tl < 7 + D**.

| D | smallest safe beat Th + Tl (before F2) |
|---|---|
| 0 (DREQ sampled straight from `uo_out[6]`) | 7 |
| 1 (2-FF synchronizer read combinationally) | 8 |
| 2 (2-FF synchronizer, registered decision) | 9 |
| 3 | 10 |

The 7 comes from the RTL pipeline: the host raises the strobe for word k's
last nibble after edge R; `strobe_rise_d` at R+3, `tx_fifo_push` at R+4,
`tx_holding_valid` at R+5, `host_dreq_reg` low at R+6. Until then the pad
still said "space", and a host that checks DREQ after its last nibble read a
value that predated the word it had just sent. With F2, DREQ drops as soon
as nibble 0 of a word is accepted.

`--sweep fix` checks F2 over Th, Tl in 1..3, D in 0..4, depth 1 (wm
00/01/10) and depth 4 (wm 00..11): 315 configurations, `NoOverflow` and
`InOrder` hold in all of them. The TX DREQ contract does not depend on host
timing.

### RX stream (`SBB07RxStream`, host beat 4+4, D = 2, 3 frames, RX FIFO depth 2 unless noted)

The deserializer may complete a frame at any edge, including while a word is
being read and while the FIFO is full (the frame is then dropped and flagged,
as in `sbb06_fifo`). The host sends the `CMD_RX_FIFO` header once and then,
for every word, waits for DREQ before nibble 0 and samples each nibble just
before it drops the strobe. `InOrderRx`: every word the host assembles is
one whole frame, nibbles in order, and the words are the kept frames in
arrival order; `NoUnderflow`: the framer never pops an empty FIFO;
`AllDelivered`: every kept frame is eventually read.

| Case | InOrderRx | NoUnderflow | AllDelivered |
|---|---|---|---|
| without the nibble-0 refresh (F4), beat 8+8, D = 0 | **violated** | holds | holds |
| without the reservation (F5), D = 2 | **violated** | **violated** | violated |
| without the reservation (F5), D = 0 | holds | holds | holds |
| ungated `DMA_REQ_TRIG` (F6) | **violated** | **violated** | not checked (unbounded: the host can read an empty FIFO forever) |
| **current RTL** | holds | holds | holds |
| **current RTL**, depth 1 (frames dropped when full) | holds | holds | holds |
| **current RTL**, depth 4, 4 frames, beat 3+3, D = 4 | holds | holds | holds |
| **current RTL** + `DMA_REQ_TRIG` gated by `rx_avail` | holds | holds | holds |

F4 needs no timing corner: the framer registers nibble 0 of word k+1 at the
fall of word k's last beat, typically while the FIFO is still empty during a
trickle of frames, and the host raises the strobe for word k+1 only after
DREQ says a frame has arrived. The registered nibble comes from whatever the
FIFO storage holds at the read pointer (a word from an earlier lap, or
unwritten storage). The refresh makes the pins follow the FIFO head until the
host commits to the next beat.

`--sweep rxrule` (reservation off, refresh on, depth 2, Th and Tl in 2..5, D
in 0..3) finds exactly the TX boundary again: the host reads past the last
word if and only if **Th + Tl < 7 + D**.

`--sweep rxfix` (current RTL, Th and Tl in 1..3, D in 0..4, depth 1 and 2):
`InOrderRx` and `NoUnderflow` hold if and only if **Th + Tl ≥ 5**, for every
host latency and depth (90 configurations, rule exact). The failures, all at
Th + Tl ≤ 4, are the read egress timing, not flow control: the nibble for a
beat is registered at the fourth edge after the previous strobe fall, so a
host with a 4-cycle beat samples the previous nibble. SBB-07 §2.3 derives the
same zero margin at 4-cycle beats and sets the minimum at 3+3, so every host
inside the specification reads correctly, whatever its DREQ latency.

### RTL replay (`rtl_replay/`)

The bench drives `tt_um_proto_emu` (`tinytapeout/src`, functional SRAM
model) through `ui_in`/`uo_out` with host actions one ns after a clk edge and
beats of exactly Th high / Tl low, as in the model. RX frames are injected at
the RX FIFO's auto-push port (the deserializer is covered by `tb_proto_core`
Tests 6 and 7).

| Test | What it does | `c403138` (`pre`) | current RTL |
|---|---|---|---|
| A | ucode IRQ, ISR reads 0x11, second ucode IRQ, W1C 0x10, read again | event 2 lost, `IRQ_LINE` 0 | event 2 kept, line 1 |
| A2 | W1C of an event the host has seen | cleared | cleared |
| B | DREQ-paced stream of depth + 1 words into a halted core, D in 1..3, 8 beat shapes | overflow exactly where Th + Tl < 7 + D (24/24) | never (24/24) |
| C | 6-word stream, core drains every 7 / 45 / 120 clk | words lost only where TLC allows; in order otherwise | 6/6 in order everywhere |
| D | one open `CMD_RX_FIFO` read of 3 words while the frames trickle in (FIFO empty between words), D in 1..3, 4 beat shapes | (no RX FIFO) | 3 intact words, in order (12/12) |
| E | 2 frames queued, host asks for 4 words | (no RX FIFO) | reads exactly 2 (12/12) |

Word patterns differ in every nibble between words and between iterations,
so a stale FIFO entry cannot pass for the expected word. To confirm that the
bench would see F4 and F5, it was also run on the current tree with each fix
removed: without the refresh all 12 D checks fail (nibble 0 of every trickled
word is stale); without the reservation D and E each fail in the 5
configurations where Th + Tl < 7 + D, and nowhere else.

## The fixes

**F1, `irq_since_read`** (`sbb07_framer.sv`, `sbb07_csr_bank.sv`). The framer
exports `host_csr_rd_take`, the edge at which a CSR read latches its byte. The
CSR bank keeps a 5-bit register of events latched since the host last read
`CSR_IRQ_STATUS`, and W1C cannot clear those:

```systemverilog
irq_since_read <= irq_status_read ? irq_edges : irq_since_read | irq_edges;
// W1C
csr_irq_status <= (csr_irq_status & ~host_csr_wdata[4:0]) | irq_since_read | irq_edges;
```

This changes the W1C contract from "clears the bits written" to "clears the
bits written that the host has read since they last fired" (SBB-07 §2.6,
ARS REQ-INT-PIN-04). A blind W1C no longer clears unseen events, so every
blind write was changed to read first: `HostBus::init()` and `ack_trap()` in
`firmware/host-bus/src/lib.rs`, `SpiHostBus::init()`, and the IRQ clear in
`scripts/demo_uart_hardware.py`. `HostBus::take_irq_status()` is the ISR
primitive: it reads the status and writes back exactly what it read, except
bit 3, whose write also resumes a trapped core and stays with `ack_trap()`.
`MockHostBus` models `irq_since_read`. `tb_sbb07_bus.sv` Test 3B, which wrote
blind, now reads first; Test 3C checks the race.

**F2, reserve on first nibble** (`sbb07_framer.sv`, `sbb07_host.sv`). The
framer exports `tx_word_open` (a CMD_TX_FIFO word has at least one nibble
assembled, or its push is in flight). DREQ counts it against free space and
never advertises more than the FIFO holds:

```systemverilog
wire [2:0] tx_occ_eff = tx_fifo_occ + {2'b00, tx_word_open};
wire       tx_space   = ~tx_fifo_full && (tx_occ_eff < 3'(TX_FIFO_DEPTH));
wire       tx_ready   = tx_space && (watermark condition on tx_occ_eff);
```

`TX_FIFO_DEPTH` is an `sbb07_host` parameter; `proto_core` sets it to 4 for
the SBB-06 FIFO (it was 1 for the holding register). The SVA on `host_dreq`
matches. `tb_proto_core.sv` Test 5 streams six words with a D = 2 host at
4+4 into a halted core and checks that exactly four are accepted and DREQ
stays low.

**F3** (`firmware/host-bus/src/spi_shim.rs`): `write_tx_fifo` calls the new
`wait_dreq()` (shim idle and DREQ high, bounded poll) instead of
`wait_ready()`, as the Python demo already did; TX flow control must be
enabled first (`HostBus::enable_tx_flow_control()`), otherwise it times out
rather than overwrite a word.

**F4, nibble-0 refresh** (`sbb07_framer.sv`). While a `CMD_RX_FIFO` read is
open and the host is between words, the framer keeps `uo_data_out` equal to
nibble 0 of the current FIFO head; the strobe-fall branch, which registers
the next nibble during a word, still takes precedence:

```systemverilog
wire rx_between_words = (state == ST_DATA_READ) && (cmd_type == CMD_RX_FIFO) &&
                        (beat_cnt == 0) && !ui_sync0[7] && !ui_sync1[7] && !ui_sync2[7];
if (rx_between_words)
  uo_data_out <= calc_egress_nibble(CMD_RX_FIFO, 4'd0, csr_read_snapshot, rx_fifo_rdata, sram_read_word);
```

Requiring the strobe low in all three synchronizer stages ends the refresh
at the first edge after the host raises the strobe. The host raised it
because DREQ said a whole frame was at the head, so that last refresh only
re-registers the same nibble, and from then on the strobe-fall branch owns
`uo_data_out` as before.

**F5, RX reservation** (`sbb07_framer.sv`, `sbb07_host.sv`). The framer
exports `rx_word_open` (a `CMD_RX_FIFO` word has at least one beat and its
pop has not yet taken effect; `rx_popped` covers the cycle after the pop).
Availability and every watermark exclude it:

```systemverilog
wire [2:0] rx_occ_eff = (rx_word_open && rx_fifo_occ != 3'd0) ? rx_fifo_occ - 3'd1 : rx_fifo_occ;
wire       rx_avail   = ~rx_fifo_empty && !(rx_word_open && rx_fifo_occ <= 3'd1);
wire       rx_ready   = rx_avail && (watermark condition on rx_occ_eff);
```

**F6, gated `DMA_REQ_TRIG`** (`sbb07_host.sv`):

```systemverilog
wire host_dreq = (dma_en & (dma_dir ? rx_ready : tx_ready)) |
                 (ucode_dma_sticky & (dma_dir ? rx_avail : tx_space));
```

With it, `HOST_DREQ` never advertises a transfer the FIFOs cannot take or
supply (`host_dreq && !dma_dir |-> tx_space`, `host_dreq && dma_dir |->
rx_avail`), and the microcode rule of `a22a496` (never assert `DMA_REQ_TRIG`
under TX flow control) is withdrawn.

### Verification of the fixes

| Check | `c403138` | `d9526a3` (F1-F3) | SBB-06 tree (F4-F6) |
|---|---|---|---|
| `sim/run_regress.sh` | Test 3C and Test 5 fail | 11/11 | 12/12 (`tb_proto_core` Test 5 rewritten for depth 4; Tests 6, 7 new: UART RX through the RX FIFO with overflow, frames arriving during an open read; `tb_fpga_shim` Test 9 and `tb_fpga_uart_loopback` new: SPI command `0x05`, full-duplex loopback on `fpga_top`) |
| RTL replay | 44/44 match TLC (`pre`) | 44/44 | 68/68 (tests D, E new) |
| TT cocotb RTL test | 2/2 | 2/2 | 2/2 |
| `cargo test` (host-bus) | 5/5 | 8/8 (3 new) | 11/11 (3 new: `read_rx_fifo`, `try_read_rx_fifo`, mock RX FIFO) |
| Verilator `--lint-only --Wall`, TT top | 80 warnings | the same 80 | 78 |
| TT harden (LibreLane 3.1.0.dev3), setup slack typ / slow | +5.21 / +4.34 ns (`e9fc44f`) | +5.11 / +4.00 ns, 0 violations | +5.15 / +4.25 ns, 0 violations (fourth harden) |
| DRC / LVS / antenna, TT precheck | 0 / clean / 0, 9/9 | 0 / clean / 0, 9/9 | 0 / clean / 0, passes |
| TT gate-level test | 2/2 | 2/2 | 2/2 |

## Assumptions and limits

The host's CSR read and W1C are modelled as the two edges that matter
(snapshot and `host_csr_we`); the bus beats between them are abstracted to
"any number of cycles", which covers every legal timing. Payload skew is zero
(the framer's `strobe_rise_d` delay exists to absorb it). The bit-3
`trap_ack` coupling is not modelled.

The RX model checks watermark 00 only. Any other watermark makes DREQ a
subset of `rx_avail` (`rx_ready = rx_avail && ...`), and since the model host
may always wait longer, every behaviour under a stricter DREQ is already a
behaviour of the checked model: the safety properties carry over, and only
liveness depends on the watermark (at wm 11 fewer than four queued frames
never raise DREQ, by design). The TX model checks every watermark.

RX frames are abstract pushes at any edge; the deserializer, the pin-capture
push (`RX_SRC_SEL`) and a microcode `RX_FIFO_PUSH` all use the same FIFO write
port and are covered by that. Host reads use the header once per stream, as
the firmware does; a header per word is a subset of that behaviour.

TLC checks bounded instances (3 status bits; up to 6 TX words and up to 5 RX
frames); the pipelines and the RTL FIFO depth are the real ones, so the
bounds limit only burst length.

## Next steps

1. REQ-VER-TLA-02 transport protocol.
2. Trace validation: feed `tb_tla_replay` or FPGA logic-analyser traces back into TLC as behaviours to check conformance, not only replay counterexamples.
3. **Done.** Hardware confirmation of the RX path on the Tang Nano 20K with `scripts/demo_uart_rx_hardware.py` (SPI shim command `0x05`, `HostBus::read_rx_fifo`); the same sequence passes in simulation on `fpga_top` (`sim/regress/tb_fpga_uart_loopback.sv`).
   On the FPGA, 52 of 52 bytes arrived intact and in order through pad read-back. [FPGA record](../../fpga/README.md#27-staging-fifos--dma-verification)
4. **Done with Yosys SAT.** Check the `sbb06_fifo` `FORMAL_SBB06` assertions (occupancy bound, pointer consistency). [Runner](../sbb06/run_formal.sh)
