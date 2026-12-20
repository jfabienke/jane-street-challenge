# ProtoSeq parallel bridge for Raspberry Pi Pico 2

This bare-metal RP2350A target implements the Rust [ParallelTransport](../host-bus/src/parallel.rs)
interface with one PIO state machine and two DMA channels. GP2 strobes the bus.
Each outgoing byte carries the DREQ wait flag, command bit and six host bits.
The paired DMA read returns the data nibble and both tag bits. The decoder
checks the phase and status tag on **every** beat. The state machine waits
with strobe low before each FIFO word. TX and RX share a direction selector.

## Protocol catalog

[All 65 profiles](PROTOCOLS.md) bind a program, clock, CSR table and Rust codec types to the same parallel transport. Use [`catalog`](src/catalog.rs) and [`Binding::prepare`](src/program.rs) with a freshly reset core. Pass the actual core clock in Hz. A mismatched clock fails before any bus access. The caller supplies packed FIFO words and checks protocol-specific response tags.

```rust
let ready = catalog::UART_TX.prepare(&mut bus, 50_000_000).await?;
let mut running = ready.start(&[host_bus::codecs::uart8(b'A')]).await?;
running.send(&[host_bus::codecs::uart8(b'B')]).await?;
// Wait for transmission to finish before calling running.stop().await.
```

A session queues up to four words before RUN, then streams further words under DREQ. The loader test decodes every SRAM and CSR write for every entry. This covers the transfer format. Each board setup still needs a compatible pin map, transceiver, timing and peer. Use the fixtures below for the tested overrides.

## Reproduce without a board

From this directory, with Rust, Python 3, Icarus and `patch` available, run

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

### Ethernet receive timing

The original Timer 1 reload of six worked with a request launched 1,001 ns
after the first rising edge following arming. At 1,015.455 ns the receiver
aborted after seven words. The regression keeps the original setting as a
negative control and requires that specific timeout with no reply.

The [Manchester decoder](../../rtl/sbb02_line/sbb02_rx_decode.sv) resets
its phase after each accepted bit centre. With a reload of six it accepts
another transition four to seven clocks later. A late boundary edge can
arrive on clock four. Setting Timer 1 to seven moves the next window to
clocks five through eight. The expected bit centre still arrives on clock six.
Timer 0 independently paces TX at six clocks per bit.

The [sweep](examples/rtl.rs) checks 18 launch offsets (0–16 ns in 1 ns
steps plus 15.455 ns) after a 1 µs delay at each of three Manchester
half-periods (49.995, 50 and 50.005 ns). The modeled core half-period is
8.333 ns. Each run requires a valid receive CRC and a matching reply
through the final FCS bit. These digital cases do not measure analog margin.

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

## Protocol fixtures

Build a single fixture from this directory. The default `fixture` reads a JEDEC ID. The default `board` image remains UART loopback. A fixture name is selected at **build time**.

```sh
PROTOSEQ_FIXTURE=spi_flash cargo build --locked --release --target thumbv8m.main-none-eabihf --features fixture
bash sim/check.sh spi_flash
```

Use a 60 MHz core unless the table specifies another clock. See the [Wing switch settings](../../hardware/tt-proto-wing/README.md) before connecting any board. The two full-speed USB examples use the Tang differential host wrapper with `USB_HOST_DIFF_PHY=1`, UIO4 as D+ and UIO5 as D−. The Wing USB port has the opposite low-speed mapping.

| `PROTOSEQ_FIXTURE` | Operation and evidence |
|---|---|
| `spi_flash` | Mode 0 JEDEC read 0x9F on UIO0/4/5/6. Accepts 85 60 17 or EF 40 16. The RTL peer checks all 32 MOSI bits. |
| `i2c_write_scratch` | **Overwrites EEPROM bytes 0x10–0x13 at address 0x50** with DE AD BE EF. Use a disposable scratch area. The peer checks START, seven bytes and STOP. Rust detects a NACK from the ninth clock. |
| `onewire_master` | Single-drop READ ROM on UIO0 with a 500 µs reset and 70 µs slots. Checks the ROM CRC. |
| `swd` | DP IDCODE read on UIO0 SWDIO and UIO1 SWCLK. Accepts 0x0BC12477 or 0x4C013477. The RTL suite also exercises parity failure, DP SELECT write, AP read and WAIT. AP reads return the posted value. |
| `can_2_0b`, `can_extended` | One 1 Mbit/s data frame with ID 0x123 or 0x1234567. The peer checks stuffing, CRC-15 and EOF and drives the ACK on UIO5. The [Pico patch](can60.patch) enables RX auto-push during TX so the second monitor word cannot overrun the holding register. |
| `fs_host` | **48 MHz**. Enumerates a modeled 0424:2514 hub, retries a corrupt descriptor and an endpoint NAK, then reads a port-change bitmap. The native run shortens reset. |
| `keyboard` | Two 60 MHz images for GL850G hub setup and low-speed PRE transfers to a Holtek keyboard. The [FIFO replay](sim/keyboard.py) uses the [recorded descriptor bytes](../../docs/hardware/CUT-CABLE-TESTING.md) and Python LED pattern. It checks 69 transactions. The keyboard replay runs with the full suite, separately from pin simulation. |
| `udp_echo` | One ARP handshake followed by eight paced UDP echoes with a dedicated Ethernet peer. |

Run `bash sim/check.sh` without a filter for every peer and negative case. This also reassembles the board-specific CAN, 1-Wire, Ethernet and mass-storage programs and compares their checked-in images. The [Rust sessions](src/fixtures.rs) and [USB host](src/usb_host.rs) have been built for Pico 2. Live Pico validation is pending.

## Wing V3 ARP and UDP exchanges

Use feature `wing` instead of `board` and the [V3 Ethernet profile](../../hardware/tt-proto-wing/).
The patch shares Timer 0 between idle link pulses and TX so Timer 1 can
control the [RX window](#ethernet-receive-timing). It requires the V3 idle-high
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

Set `PROTOSEQ_ARP_REQUESTS=8` when building the `wing` image to repeat eight exchanges without reloading SRAM. For the `udp_echo` fixture, use the same MAC and IP addresses, then send eight 18-byte payloads from UDP port 49152 to 49153, waiting for each reply. Only minimum-sized, unfragmented IPv4 frames with a 20-byte IP header and a valid nonzero UDP checksum are accepted. The [independent peer](sim/udp_peer.py) builds expected bytes with Python, including an invalid UDP checksum inside a valid Ethernet FCS. This is a fixed bench exchange with one outstanding packet at a time.

## Read-only USB mass storage

The [SCSI target](src/storage.rs) generates a 1.44 MB FAT12 volume on demand.
Create a new image from 180 sixteen-sector `READ(10)` commands and inspect it
with mtools. The example refuses to overwrite an existing file.

```sh
image="$(mktemp -d)/protoseq.img"
cargo run --locked --example disk -- "$image"
mdir -i "$image" ::
mtype -i "$image" ::README.TXT
```

Separately, `bash sim/check.sh` applies [msc.patch](msc.patch) to the
[BL616 program](../../fpga/demos/usb_fs_msc_enum.pasm), reassembles the
254-word image and compares it with [msc.hex](msc.hex). The Rust endpoint
and an [independent USB host](sim/usb_peer.py) then communicate through
the simulated core. The replay shortens the initial soft disconnect.
It checks enumeration, `GET_MAX_LUN`, an idle NAK and nine SCSI commands,
including a protected write and a 512-byte read of sector 33.

For the full-speed device fixture, build the matching `_pico_fsdevdphy.fs`
image and set the address to the value expected from the host (default 62).
Convert the resulting ELF to a separate UF2 as above.

```sh
make -C ../../fpga HOST=pico CLK_PROFILE=60mhz FREQ=60 USB_FS_DEV_DIFF_PHY=1
PROTOSEQ_USB_ADDRESS=6 cargo build --locked --release --target thumbv8m.main-none-eabihf --features msc
```

This experimental endpoint expects the recorded macOS control-transfer order
and uses eight-byte bulk packets. It supports IN lengths of 0, 1, 2, 4, 5,
6 and 8 bytes. The microcode acknowledges OUT before Rust checks the CRC.
It skips a fixed window for the host ACK and cannot recover lost ACKs or
handle Bulk-Only Reset. The Pico serves commands continuously and blinks on
error. A live mount over this USB path remains unverified.

## Build record · December 18

Yosys `synth_gowin`, nextpnr-himbaechel `0.11.1-8-g7c0c1c40` and
`gowin_pack` produced both 60 MHz GW2AR-LV18QN88C8/I7 images with seed 1.
The post-route maximum clocks were 82.28 MHz for the parallel build and
82.96 MHz with `USB_FS_DEV_DIFF_PHY=1`. No physical run is implied.
