# formal/tla — TLA+ models of the SBB-07 host bus

This directory holds ARS **REQ-VER-TLA-01** (host bus protocol): cycle-accurate
TLA+ models of the SBB-07 interrupt path and the HOST_DREQ-paced TX stream,
checked with TLC, plus an Icarus bench that replays every TLC verdict on the
real RTL. REQ-VER-TLA-02 (transport protocol) is not started.

The models were transcribed from commit `e9fc44f` (SBB-07 and `proto_core.sv`
are byte-identical through `c403138`). Model checking found two bugs in that
RTL and one in the firmware; all three are fixed after `c403138` (F1, F2, F3
below), and each model has a switch that selects the RTL before or after the
fix, so both verdicts stay reproducible.

## Summary

| # | Finding (RTL up to `c403138`) | Fix (current tree) | Evidence |
|---|---|---|---|
| F1 | An IRQ event that fires between the host's `CSR_IRQ_STATUS` read and its W1C write-back is cleared without the host ever seeing it (same bit, second event). `IRQ_LINE` drops. | `irq_since_read` in `sbb07_csr_bank.sv`: W1C clears only events the host has read (SBB-07 §2.6). Firmware reads before clearing. | TLC `NoSilentLoss` violated for G2, holds for G3; replay A; `tb_sbb07_bus` Test 3C |
| F2 | With the 1-word TX holding register, DREQ-paced streaming overflows unless every beat satisfies **Th + Tl ≥ 7 + D** (D = host DREQ latency in clk). SBB-07 §2.3's 4+4 beat is safe only for D ≤ 1; a PIO with a 2-FF synchronizer and a registered decision (D = 2) is one cycle short. At depth 1 watermarks 01/10 leave DREQ permanently high; depth 4 with wm 00 at 4+4, D = 2 overflows too. | `tx_word_open` / `tx_space` in `sbb07_framer.sv` / `sbb07_host.sv`: a word counts against FIFO space from its first nibble, and DREQ never exceeds `TX_FIFO_DEPTH` (SBB-07 §2.5). | TLC sweep (rule exact over 100 configs; fix holds in 315); replay B/C; `tb_proto_core` Test 5 |
| F3 | Rust `write_tx_fifo` (SPI shim path) waited for shim not-busy, never for DREQ; only the Python demo paced on DREQ. | `SpiHostBus::write_tx_fifo` waits for `!busy && dreq` (`wait_dreq`); new `enable_tx_flow_control()`. | TLC `tx_fw_nodreq`; `cargo test` |

## Layout

| File | What it is |
|---|---|
| `SBB07Irq.tla` | IRQ edge detectors, `csr_irq_status` latch, W1C, re-arm, `IRQ_LINE`, host ISR (read, then W1C of what was read). `Rtl` selects the RTL generation G0..G3; G3 is the current RTL. |
| `SBB07TxStream.tla` | Host driver (beat timing, DREQ synchronizer), framer (`ui_sync0..2`, `strobe_rise_d`, CMD_TX_FIFO nibble assembly, registered push), TX FIFO / holding register, serializer pop, `host_dreq_reg`. `Reserve = TRUE` is the current RTL. |
| `MC_Irq_HEAD.cfg`, `MC_TxStream_HEAD.cfg` | Standalone configs for the TLA+ Toolbox / VS Code extension, set to the current RTL (every property holds); one constant flips each to the pre-fix RTL and its counterexample. |
| `run_tlc.py` | Runs every model × property, and the two sweeps. Writes `runs/` (git-ignored). |
| `rtl_replay/tb_tla_replay.sv`, `rtl_replay/run_replay.sh` | Icarus bench driving `tt_um_proto_emu` through the TT pins with a cycle-exact host BFM; checks each TLC verdict on the RTL. |

## Running

TLC needs Java 11 or newer and `tla2tools.jar` (git-ignored):

```sh
cd formal/tla
curl -LO https://github.com/tlaplus/tlaplus/releases/download/v1.8.0/tla2tools.jar
python3 run_tlc.py                 # main table, ~2 min on 2 cores
python3 run_tlc.py --sweep rule    # pre-F2 RTL: overflow boundary per host latency (100 configs)
python3 run_tlc.py --sweep fix     # current RTL: stress over timings, latencies, depths (315 configs)
python3 run_tlc.py --only irq_G2 --trace   # keep TLC output (counterexamples) in runs/
```

The results here were produced with TLC2 build 2026.09.25 (rev 8f4bc8b) from
the rolling v1.8.0 release, and reproduced on the Mac with Java 11.

The RTL replay needs Icarus Verilog 12 or newer:

```sh
formal/tla/rtl_replay/run_replay.sh                       # current tinytapeout/src: no losses
git worktree add /tmp/pre c403138                         # pre-fix tree, for comparison
formal/tla/rtl_replay/run_replay.sh pre /tmp/pre/tinytapeout/src   # the losses TLC predicts
```

Both modes must print `RESULT: 44/44 checks match the TLC predictions`; the
script exits non-zero otherwise.

## Model conventions

One TLA+ step is one rising edge of `clk`. Registers are primed variables;
combinational signals are TLA+ definitions over the current state, so
`x' = f(state)` is exactly `x <= f(...)` in an `always_ff`. The host changes
pins between edges, asynchronously, and may hold any phase longer than its
minimum, which covers every host clock ratio and synchronizer jitter. Ghost
variables (`uncovered`, `evt`, `delivered`, `overflow`, `tick`) exist only to
state properties; `tick` toggles every edge so an idle cycle is a real step
and weak fairness on the clock means "the clock never stops".

| Model | RTL (line numbers at `e9fc44f`) |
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
| `q`, `Fifo` | `proto_core.sv` 67-93 `tx_holding_reg/valid` (Depth 1; push wins over take, overwrite when full) or the SBB-06 FIFO (Depth 4) |
| `TxReady`, `dreqReg` | `sbb07_host.sv` `tx_space`, `tx_ready`, `host_dreq`, `host_dreq_reg` |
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

### TX stream (`SBB07TxStream`, 3 words, host beat 4+4, D = 2 unless noted)

| Case | NoOverflow | InOrder | AllDelivered |
|---|---|---|---|
| firmware before F3, no DREQ check | violated | violated | violated |
| pre-F2, depth 1, wm 00, D = 0 | holds | holds | holds |
| pre-F2, depth 1, wm 00, D = 2 | **violated** | **violated** | **violated** |
| pre-F2, depth 1, wm 00, beat 3+3, D = 0 / 2 | violated | violated | violated |
| pre-F2, depth 1, wm 00, beat 6+6 / 8+8 | holds | holds | holds |
| pre-F2, depth 1, wm 01 / 10 | violated | violated | violated |
| pre-F2, depth 4 (SBB-06), wm 00, 6 words | **violated** | violated | violated |
| pre-F2, depth 4, wm 01 / 10 / 11 | holds | holds | holds |
| current RTL (F2): depth 1, wm 00, beat 4+4 and 3+3 | holds | holds | holds |
| current RTL (F2): depth 1, wm 01 / 10 | holds | holds | holds |
| current RTL (F2): depth 4, wm 00 | holds | holds | holds |

`--sweep rule` (pre-F2, depth 1, wm 00, Th and Tl in 2..6, D in 0..3) finds
the boundary exactly: overflow if and only if **Th + Tl < 7 + D**.

| D | smallest safe beat Th + Tl (pre-F2) |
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

`--sweep fix` checks the current RTL over Th, Tl in 1..3, D in 0..4, depth 1
(wm 00/01/10) and depth 4 (wm 00..11): 315 configurations, `NoOverflow` and
`InOrder` hold in all of them. The DREQ contract no longer depends on host
timing.

### RTL replay (`rtl_replay/`)

The bench drives `tt_um_proto_emu` (`tinytapeout/src`, functional SRAM
model) through `ui_in`/`uo_out` with host actions one ns after a clk edge and
beats of exactly Th high / Tl low, as in the model.

| Test | What it does | `c403138` (`pre`) | current RTL |
|---|---|---|---|
| A | ucode IRQ, ISR reads 0x11, second ucode IRQ, W1C 0x10, read again | event 2 lost, `IRQ_LINE` 0 | event 2 kept, line 1 |
| A2 | W1C of an event the host has seen | cleared | cleared |
| B | 2-word DREQ-paced stream into a halted core, D in 1..3, 8 beat shapes | overflow exactly where Th + Tl < 7 + D (24/24) | never (24/24) |
| C | 6-word stream, core drains every 7 / 45 / 120 clk | words lost only where TLC allows; in order otherwise | 6/6 in order everywhere |

Both trees: 44/44 checks match TLC.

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

`TX_FIFO_DEPTH` is a new `sbb07_host` parameter, default 1 for the holding
register; set it to 4 where SBB-06 is instantiated. The SVA on `host_dreq`
matches. At depth 1 the host cannot start word k+1 until word k has drained,
which the holding register forced anyway. `tb_proto_core.sv` Test 5 streams
with a D = 2 host at 4+4 and checks the second word is held back.

**F3** (`firmware/host-bus/src/spi_shim.rs`): `write_tx_fifo` calls the new
`wait_dreq()` (shim idle and DREQ high, bounded poll) instead of
`wait_ready()`, as the Python demo already did; TX flow control must be
enabled first (`HostBus::enable_tx_flow_control()`), otherwise it times out
rather than overwrite the holding register.

### Verification of the fixes

| Check | `c403138` | current tree |
|---|---|---|
| `sim/run_regress.sh` (11 suites, new tests included) | Test 3C and Test 5 fail | 11/11 |
| RTL replay | 44/44 match TLC (`pre`) | 44/44 match TLC |
| TT cocotb RTL test | 2/2 | 2/2 |
| `cargo test` (host-bus) | 5/5 | 8/8 (3 new) |
| Verilator `--lint-only --Wall`, TT top | 80 warnings | the same 80 |
| Yosys generic synth of `sbb07_host` | 509 flops, 4317 cells | 514 flops, 4351 cells |
| TT harden (LibreLane 3.1.0.dev3), setup slack typ / slow | +5.21 / +4.34 ns (`e9fc44f`) | +5.11 / +4.00 ns, 0 violations |
| DRC / LVS / antenna, TT precheck | 0 / clean / 0, 9/9 | 0 / clean / 0, 9/9 |
| TT gate-level test | 2/2 | 2/2 |

## Assumptions and limits

The host's CSR read and W1C are modelled as the two edges that matter
(snapshot and `host_csr_we`); the bus beats between them are abstracted to
"any number of cycles", which covers every legal timing. Payload skew is zero
(the framer's `strobe_rise_d` delay exists to absorb it). `ucode_dma_sticky`
is not modelled: it raises DREQ regardless of FIFO space, so F2's guarantee
holds only while microcode does not use `DMA_REQ_TRIG` in the TX direction.
The bit-3 `trap_ack` coupling is not modelled. The RX direction
(`CMD_RX_FIFO`, `rx_ready` watermarks) is not modelled: with `proto_core`
there is no RX FIFO yet. TLC checks bounded instances (3 status bits; up to 6
words); the pipeline and FIFO depths are the real ones, so the bounds limit
only burst length.

## Next steps

1. RX model once SBB-06 lands: `CMD_RX_FIFO` pop timing vs `rx_ready`, exactly-once delivery, and whether RX DREQ has the same staleness in the other direction. Set `TX_FIFO_DEPTH = 4` where SBB-06 is instantiated.
2. Gate `ucode_dma_sticky` with `tx_space` in the TX direction together with SBB-06 integration (SBB-07 §2.5), and add it to `SBB07TxStream` so the model covers it; until then microcode must not use `DMA_REQ_TRIG` while TX flow control is enabled.
3. REQ-VER-TLA-02 transport protocol.
4. Trace validation: feed `tb_tla_replay` or FPGA logic-analyser traces back into TLC as behaviours to check conformance, not only replay counterexamples.
