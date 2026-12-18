# ProtoSeq parallel bridge for Raspberry Pi Pico 2

This bare-metal RP2350A target implements the Rust [ParallelTransport](../host-bus/src/parallel.rs)
interface with one PIO state machine and two DMA channels. GP2 strobes the bus.
Each outgoing byte carries the DREQ wait flag, command bit and six host bits.
The paired DMA read returns the data nibble and both tag bits. The decoder
checks the phase and status tag on **every** beat. The state machine waits
with strobe low before each FIFO word. TX and RX share a direction selector.

## Reproduce without a board

From this directory, with Rust, Icarus and `patch` available, run

```sh
cargo test --locked --lib
bash sim/check.sh
python3 verify_peer.py --self-test
```

The native Rust driver exchanges actual descriptors with Icarus over pipes.
The bench models the PIO instructions at 37.5 MHz, including synchronized
returns, against the 60 MHz SystemVerilog core. It checks 256 8N1 frames
through the UART pad, a fixed-size ARP request and all 1,152 half-bits of the
reply. A damaged FCS must fail. The PIO peripheral and DMA controller still
need a hardware test.

**Open timing boundary.** With 8.333 ns core half-periods and an independent
50 ns Manchester half-bit, a request launched 1,001 ns after arming works.
At 1,007 ns the receiver aborts after seven complete words. The regression
retains that second stimulus and requires a timeout with no reply. This
prevents an incomplete request from being reported as a successful exchange.

## Run on a bench

Use a non-wireless Pico 2 and a freshly reset Tang Nano 20K. Match signals
by name in the [constraints](../../fpga/constraints/tangnano20k_pico.cst).
The numbers on the right are FPGA package pins. Connect a common ground.

| Pico GPIO | SBB-07 | Tang Nano 20K |
| --- | --- | --- |
| 2 | strobe | 41 |
| 3 | command | 42 |
| 4–9 | payload 0–5 | 48, 49, 51, 52, 53, 54 |
| 10–15 | data and tag 0–5 | 72, 73, 74, 77, 55, 56 |
| 16, 17 | DREQ, IRQ | 19, 20 |

```sh
make -C ../../fpga HOST=pico CLK_PROFILE=60mhz FREQ=60
rustup target add thumbv8m.main-none-eabihf
cargo build --locked --release --target thumbv8m.main-none-eabihf --features board
picotool uf2 convert target/thumbv8m.main-none-eabihf/release/pico-bridge -t elf loopback.uf2
```

Load the matching `_pico.fs` image first. Boot the Pico 2 with the UF2.
The default image runs 1,024 batches of four pseudorandom bytes through
the FPGA's UIO0 pad read-back at 2 Mbaud. Leave that output unloaded.
The Pico LED stays lit on completion and blinks on error. A DREQ timeout
disables the state machine. Reset both boards before repeating.

## One Wing V3 ARP exchange

Use feature `wing` instead of `board` and the [V3 Ethernet profile](../../hardware/tt-proto-wing/).
The patch shares Timer 0 between idle link pulses and TX so Timer 1 can
stay at six clocks per Manchester bit for RX. It requires the V3 idle-high
comparator and open-drain enable. Use the Wing's isolated Ethernet path
and a dedicated 10BASE-T half-duplex lab peer.

The firmware waits up to ten seconds for one minimum-size broadcast ARP
request from `02:00:00:00:00:01` / `192.0.2.1` for `192.0.2.2`. It checks
the hardware CRC status, forms a reply from `02:00:00:00:00:02` using
the generated Rust Ethernet codec and streams 18 words. Its LED records
local completion only. Save a classic Ethernet PCAP on the peer and run
`python3 verify_peer.py peer.pcap` to check the ordered exchange and
record its digest. Most NICs strip the FCS. The tool checks it when present.
No peer capture has been recorded yet.

## Build record · December 18

Yosys `synth_gowin`, nextpnr-himbaechel `0.11.1-8-g7c0c1c40` and
`gowin_pack` produced both 60 MHz GW2AR-LV18QN88C8/I7 images with seed 1.
The post-route maximum clocks were 82.28 MHz for the parallel build and
82.96 MHz with `USB_FS_DEV_DIFF_PHY=1`. No physical run is implied.
