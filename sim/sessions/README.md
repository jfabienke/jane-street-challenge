# Stateful protocol tests

Run `bash sim/sessions/run.sh` from the repository root with Verilator 5, a C++ compiler, Make, Python 3.10+ and stable Rust. Cargo needs its usual dependencies. All peers are local and the TLS test binds to loopback. No board, scope, PDK or Internet service participates.

For an individual case, build once with `bash sim/sessions/build.sh`, then run a command below. Rebuild after changing RTL or the C++ adapter. The dynamic library lives under the ignored `sim/obj_dir/sessions/` directory.

| Command | What it exercises |
|---|---|
| `python3 sim/sessions/storage.py` | I3C address assignment and native SD block reads |
| `python3 sim/sessions/usb.py` | Two low-speed USB cores and a HID mouse |
| `python3 sim/sessions/ethernet.py` | 10BASE-T UDP echo and FCS errors |
| `PROTOSEQ_ETH_RTL=1 cargo test --manifest-path firmware/host-bus/Cargo.toml --test e2e_tls13_10baset -- --nocapture` | Local TLS 1.3 exchange through the Ethernet core, plus the existing software padding test |
| `PROTOSEQ_ETH_RTL=pio cargo test --manifest-path firmware/host-bus/Cargo.toml --test e2e_tls13_10baset local_loopback -- --nocapture` | Same offline HTTPS test with the Pico TX and RX programs driving FIFO transfers |
| `python3 sim/sessions/can_fd.py` | Fixed-rate CAN FD, 16 DLCs and ACK retries |
| `python3 sim/sessions/usb_pd.py` | Fixed-supply USB Power Delivery negotiation |

[core.cpp](core.cpp) clocks an unmodified [proto_core](../../rtl/proto_core.sv) and synchronous SRAM model. [core.py](core.py) loads the committed images over the parallel bus, reads tagged FIFO words and drives the peer at each core clock. These tests run against Verilated RTL. The [Tiny Tapeout suite](../../tinytapeout/test/test.py) runs shorter pin tests against RTL and the routed netlist. The [depth matrix](../../docs/project/PROTOCOL_DEPTH.md) separates those results from physical evidence.

## I3C and native SD

[storage.py](storage.py) selects the exchange path at boot with `HOST_FLAG0`. One TX word generates 1–32 clocks and one RX word, including released slots. The clock stops low between bursts while the host selects direction and length. The models observe the pins and assert that the controller releases the response slots.

- One [I3C Basic](https://www.mipi.org/resources/i3c-frequently-asked-questions) target supplies a 64-bit identity during ENTDAA. The controller assigns address `0x32`, observes a NACK at `0x33`, then writes and reads three bytes in separate transactions. There is no multi-target arbitration or interrupt model. The default microcode also branches on the sampled ACK. Its pin test requires ACK → NACK → ACK, including STOP, clean hardware error flags and empty FIFOs on each path. The default path samples SDA with the sequencer at the ninth SCL high phase. Capturing the address with the RX shifter instead left an unread word and produced `0x1100D009` (NACK plus RX overrun) on the next transfer.
- The [SDHC model](https://www.sdcard.org/cms/wp-content/themes/sdcard-org/dl.php?f=Part1_Physical_Layer_Simplified_Specification_Ver6.00.pdf) handles CMD0, CMD8, repeated CMD55/ACMD41, CMD2, CMD3, CMD7 and CMD17. A bad R7 and a bad block CRC each require a retry. The host checks both 512-byte blocks, including independent CRC-7 and CRC-16 calculations. The card assumes immediate readiness after selection. Writes, busy timing and four-bit mode remain outside this test.

## Low-speed USB

[usb.py](usb.py) resolves D−/D+ for two instances using the Wing differential driver model. It checks contention and decodes packets from sampled line states. Both cores run at 24 MHz. The host uses the shortened reset path. The device starts with `HOST_FLAG0` set and firmware preloads the expected token signature and reply. The device microcode gates the reply on the received token and checks SETUP and status data. Firmware supplies framed reply bytes and implements descriptor policy.

Each enumeration returns device, configuration and HID report descriptors, then a four-byte mouse report. A damaged SETUP data CRC and a damaged IN packet each suppress ACK. A wrong address and a bad token CRC-5 time out. A NAK precedes the report. The monitor requires two bit periods of SE0 at every packet end. The test checks every device turnaround and repeats after disconnect, reset and image reload. It covers specific packet lengths and an ideal shared clock. See the [separate USB clock sweep](../../scripts/check_usb_clocks.py) for host timing variation.

## Ethernet

[ethernet.py](ethernet.py) keeps one 40 MHz core alive across frames. The UDP test checks payloads of 1, 18, 19, 127, 512 and 1,470 bytes. Each damaged FCS must clear the hardware CRC-valid flag before a valid retry. A host model validates IP and UDP checksums and forms the echo.

With `PROTOSEQ_ETH_RTL=1`, the [Rust client](../../firmware/host-bus/tests/e2e_tls13_10baset.rs) sends complete FIFO words after its modeled collision and backoff. The peer samples TD+ on a fixed half-bit clock, checks the idle tail and returns the waveform for comparison against the Rust encoder. Gateway replies enter RD as Manchester samples. Rust checks the received bytes, FCS and tagged hardware status before passing the frame to `smoltcp`. The host supplies the frame length, requests the end status and switches direction. Carrier detection, physical link establishment and the collision remain modeled.

### Pico PIO transport

[Watch the exchange](../../docs/architecture/protoseq-ethernet.mp4) · [Reproduce the trace](../flythrough/README.md#ethernet)

With `PROTOSEQ_ETH_RTL=pio`, the Rust test passes the [firmware’s compiled PIO instructions](../../firmware/host-bus/src/parallel.rs) to the [PIO subset interpreter](pico.py). Rust packs each TX word into two DMA words with `encode_tx_word_dma`. The interpreter runs the shift, side-set, loop and delay operations against the same Verilated core. RX checks the alternating phase tags and branches on GPIO 15 to flag the status word. The existing Manchester, CRC, TLS and HTTP assertions still run.

The model uses one 25 ns PIO tick per core cycle. DMA is always ready and the model samples GPIO directly. The host adapter issues the FIFO headers, configures CSRs and waits for readiness before starting a transfer. This test excludes Cortex-M instruction timing, asynchronous GPIO synchronization, DMA contention, the physical Pico and the Ethernet analog front end. The padding case remains a separate Rust check.

## CAN FD and USB Power Delivery

[stream.py](stream.py) selects transparent mode with `HOST_FLAG0`. Timer 0 serializes auto-chained FIFO words. For receive, `HOST_FLAG1` arms first-level acquisition and mid-cell sampling. Clearing the flag in the final word stops the sampler on its boundary. The harness supplies packet lengths and idle fill. Timing is ideal, without oscillator drift or continuous clock recovery.

- [CAN FD](can_fd.py) sends 11-bit identifiers at 1 Mbit/s with BRS clear. Software handles dynamic stuffing, Gray-coded count, fixed stuffing and [CRC-17/21](https://www.can-cia.org/can-knowledge/can-fd-the-basic-idea). The peer checks the transmitted prefix by polynomial division before driving ACK. The core samples the resolved bus through its RX FIFO. Tests inject stuffing, count and CRC faults, withhold ACK and retry. The reverse leg uses a scripted ACK from another node. The [rate-switch bench](../regress/tb_can_fd.sv) tests BRS and hardware CRC-17 separately. Full fault confinement and active error flags are outside this model.
- [USB PD](usb_pd.py) uses 300 kbit/s BMC with host 4b/5b and CRC-32 codecs. A simulated sink and source exchange Source_Capabilities, Request, GoodCRC, Reject, Accept and PS_RDY. A corrupt offer is discarded and a lost GoodCRC causes one retry with the same message ID. The source applies that request once. The result is a simulated 5 V, 1 A contract. There is no CC analog model, power switching or response-time qualification.
