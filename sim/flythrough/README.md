# ProtoSeq from instruction to pin

[SPI flash (28 s)](https://jfabienke.github.io/jane-street-challenge/silicon.mp4) · [USB low-speed with VLIW overlay (35 s)](https://jfabienke.github.io/jane-street-challenge/usb.mp4) · [Ethernet with Rust and Pico PIO (59 s)](https://protoseq.arqitekta.com/watch/ethernet) · [Submitted layout, netlist and delays](../../tinytapeout/tt_submission/)

## Ethernet

The [Ethernet film](https://protoseq.arqitekta.com/watch/ethernet) follows the offline [Rust HTTPS test](../../firmware/host-bus/tests/e2e_tls13_10baset.rs) with [Pico PIO simulation](../sessions/README.md#pico-pio-transport). Rust runs on the computer. The Pico board and ribbon illustrate the data path. The ribbon shows logical ASIC bus levels in signal order. The board and package use different scales.

| Film time | What to watch |
|---|---|
| 00:04 | ARP resolves the gateway. Rust injects a collision on the first SYN, calculates a 51.2 µs backoff and selects attempt 2. Only the retry reaches the simulated pins. |
| 00:10 | Two DMA words carry eight tagged nibbles of `0x55555555`. The PIO PC follows the firmware's `parallel_tx` instructions. A label of **HOST** marks the surrounding host adapter cycles. |
| 00:22 | PC 30 restarts Timer 0. PC 31 issues `0000480000001000`. The dashed arrows point to the shifter, line coder and FIFO. |
| 00:30 | The camera follows `tx_serial_out` along Metal 3. The lower scope shows the transmitted bits and the actual TD+ transitions. The vertical violet line marks a word boundary. |
| 00:38 | The TCP SYN takes 20 FIFO words, including preamble, delimiter, two alignment bytes and FCS. The gateway decodes the wire signal and checks CRC-32. |
| 00:42 | The clock restarts for the SYN-ACK. The PIO RX program branches on GPIO 15. The final tagged word `0xA5004020` reports a valid CRC. |
| 00:48 | The gateway forwards TCP data over a local socket. Payload counts group consecutive segments in the same direction. Rust verifies the certificate, TLS version, HTTP status and page text. |

The full exchange uses a Verilated core. For the close-up, [Icarus replays the pin log](eth_stimulus.sv) from reset on the SDF-annotated netlist. It compares bus outputs, output enables and driven pads during all 3,314 clocks of the retried SYN transaction, including setup and completion. [The independent check](eth.py) verifies the 1,280 Manchester half-bits of that frame. The final tally covers the full session, including six sampled idle half-bits per TX frame. This recording has 5 TX frames, 6 RX frames and 421 decrypted HTTP bytes. Local port numbers, encrypted payloads, FCS values and packetization can change between runs.

## USB low-speed

The [USB film](https://jfabienke.github.io/jane-street-challenge/usb.mp4) follows one **SETUP token**. The [stimulus](usb_stimulus.sv) loads the [51-word Wing Rev A profile](../../hardware/tt-proto-wing/profiles/usb_ls.hex) through the host bus. Its [three extra instructions](../../hardware/tt-proto-wing/profiles/usb_ls.patch) configure UIO7 to select the external inverter that generates D+ from D− during data. The bench models that inverter digitally. This pin mapping belongs to Rev A.

| Film time | What to watch |
|---|---|
| 00:06 | PC 31 issues `00005C0000025000`. One edge loads the shifter, resets the CRC unit, enables NRZI and stuffing, starts Timer 0 and pops the FIFO. |
| 00:12 | PC 33 branches while TX is busy. PC 34 is its delay-slot NOP. The engine-lets continue transmitting while these two instructions repeat. |
| 00:19 | Device address 63 starts with six ones, least-significant bit first. Watch the run counter fill while the NRZI level stays constant. |
| 00:23 | The inserted zero lights the NRZI register's Metal 3 route. D− changes about 42 ns later. The amber column marks the extra symbol in the scope. |
| 00:29 | UIO7 releases the inverter. Both lines go low for two bit times (SE0), then the host drives J for one bit time and releases the bus. |

Follow the arrow in the **13-instruction window**. The listing scrolls as the program advances and stays still during the loop at PCs 33–34. PC 31 wraps onto two lines. Its colors match the four engine-lets that act on the same clock edge.

The overlay samples `exec_pc`, `current_instr` and `issue_valid` on each rising edge. **ISSUE** counts executed words since the start of the replay, including delay slots. During **HOLD**, the arrow turns amber and stays on the pending instruction while Timer 0 runs. The count resumes when the instruction issues. At higher playback speeds several clocks fit in one video frame. The [CSV export](#reproduce-the-render) includes all 592 edges and the assembler's disassembly.

The [independent decoder](usb.py) samples the simulated pair, reverses NRZI, removes the stuffed zero and checks the 32-bit token. The result is address 63, endpoint 0, CRC-5 `0x0E`. The host supplies that CRC in the FIFO word. The film ends after the token, before any data or handshake packet.

**Timing detail.** The 1.5 Mbit/s label describes the programmed rate. The first two D− transitions occur at 293.399 ns and 1,001.830 ns relative to the window start. That first interval spans about 17 core clocks. The full TX-active window spans about 531 clocks, three more than 33 × 16. The scope preserves these timestamps. The decoder verifies the token contents and end-of-packet sequence. Electrical compliance would require separate measurements.

## SPI flash

[Watch the SPI film](https://jfabienke.github.io/jane-street-challenge/silicon.mp4) · [SPI program](../../compiler/proto-asm/examples/spi_flash.pasm)

At **00:06**, watch the colored fields in the sequencer's 64-bit instruction light up. At **00:07.9**, the rising core clock issues PC 3, `0000400000025000`. Three engine-lets act on that edge. The display holds the issued word while the registered results settle.

| Field | Engine-let | Result in the gate trace |
|---|---|---|
| Amber bit 46 | SBB-01 TX shifter | Loads `0x9F` from the FIFO head into the high byte |
| Mint bits 17 and 14 | SBB-05 Timer 0 | Starts periodic timing with an 80 ns bit period |
| Lilac bit 12 | SBB-06 TX FIFO | Pops one word, leaving the queue empty |

At **00:13**, the camera drops between Metal 3 and Metal 4. The highlighted `tx_serial_out` wire dims when its logic level falls. Compare it with MOSI at the pin. The shifter keeps working as the SBB-03 sequencer alternates between a branch at PC 4 and its delay slot at PC 5. At **00:24**, the eight rising SCK edges have sampled `10011111`. This is the Read JEDEC ID command byte. The stimulus ends without modeling a flash reply.

## How to read the picture

- The camera moves through the submitted ProtoSeq macro. The carrier, bond wires and exterior components are illustrative. The scale bar measures the width at the focal plane. Metal heights follow the IHP SG13CMOS5L cross-section. The cutaway omits dielectric and simplifies contacts and active regions.
- Dashed arrows show logical control from the sequencer. Markers track representative net locations. Solid highlights follow routed DEF segments projected onto the layout. Background pulses have 6 ns of visual persistence. Wire brightness represents digital state, with no modeled light travel or analog voltage.
- The upper clock shows elapsed simulation time from six rising edges before the featured instruction. Playback speed varies. The scope has a linear time axis and preserves transitions between frames.
- Icarus Verilog 13.0 runs the post-route netlist with the submitted slow-corner SDF (1.08 V, 125 °C). The [SPI stimulus](stimulus.sv) uses 50 MHz. USB uses a nominal 24 MHz clock with 16 clocks per bit. The [project adapters](../../tinytapeout/test/sdf/run_sdf_feasibility.py) use the worst SRAM output arc for the bus. Icarus has limited multi-bit path support and skips `TIMINGCHECK`. For timing signoff see the [timing report](../../docs/reviews/SDF_TIMING_FEASIBILITY.md).

## Reproduce the render

Use a Metal-capable Mac with Command Line Tools, `uv`, FFmpeg with libx264, Avenir Next and Menlo. All three replays include gate events and route segments, so rendering needs no local hardening run or PDK. Set up a work directory from the repository root.

```sh
work=$(mktemp -d)
uv venv --python 3.12 "$work/env"
uv pip install --python "$work/env/bin/python" numpy==2.5.5 gdstk==1.0.3 Pillow==13.0.0
py="$work/env/bin/python"
clang++ -O3 -std=c++17 -dynamiclib -fobjc-arc -framework Metal -framework Foundation \
  sim/flythrough/render.mm -o "$work/ray.dylib"
```

For Ethernet, check the bundled replay and render the Pico and ASIC.

```sh
"$py" sim/flythrough/eth.py
"$py" sim/flythrough/geometry.py "$work" --protocol eth
"$py" sim/flythrough/film.py "$work" --protocol eth --output "$work/protoseq-ethernet.mp4"
```

For USB, export the full instruction log and render the film.

```sh
"$py" sim/flythrough/usb.py --listing "$work/usb-issue.csv"
"$py" sim/flythrough/geometry.py "$work" --protocol usb
"$py" sim/flythrough/film.py "$work" --protocol usb --output "$work/protoseq-usb.mp4"
```

For SPI, rebuild the cutaway around the serializer output.

```sh
"$py" sim/flythrough/signals.py
"$py" sim/flythrough/geometry.py "$work"
"$py" sim/flythrough/film.py "$work" --output "$work/protoseq-silicon.mp4"
```

For the smaller SPI documentation copy, encode the master once more with FFmpeg.

```sh
ffmpeg -i "$work/protoseq-silicon.mp4" -an -c:v libx264 -preset slow -threads 14 \
  -crf 21 -pix_fmt yuv420p -movflags +faststart \
  -metadata title="ProtoSeq | One word, three engine-lets" \
  -metadata comment="SDF-annotated gate simulation, illustrative package and digital net highlights" \
  "$work/delivery.mp4"
```

For fast previews use `--width 960 --samples 3 --still 6.7 8.8 16 24`. Add `--clean` to hide the labels and scope. The renderer writes stills under `$work`.

## Refresh the replay

To regenerate a replay, use the same Python environment with Icarus 13, the IHP PDK below `PDK_ROOT` (defaults to `~/.pdk`), and the matching LibreLane `tinytapeout/runs/wokwi/final/{def,gds,nl}` artifacts. USB and Ethernet also use Cargo to run `proto-asm --disasm`. The extractor checks that the companion GDS and gate netlist match the submitted files byte for byte. The replay stores source hashes and validates the instruction, engine-let state, wait loop and pin samples before each render.

```sh
"$py" sim/flythrough/capture.py "$work" --protocol usb
"$py" sim/flythrough/routing.py "$work" --protocol usb
"$py" sim/flythrough/usb.py

"$py" sim/flythrough/capture.py "$work"
"$py" sim/flythrough/routing.py "$work"
"$py" sim/flythrough/signals.py
```

To refresh Ethernet, first build [the Verilator peer](../sessions/README.md). Capture only the local loopback test so the pin file and console summary describe one run. The temporary files contain the simulated traffic. The bundled replay retains the SYN, return bus, aggregate TCP sizes and test results.

```sh
bash sim/sessions/build.sh
PROTOSEQ_ETH_RTL=pio PROTOSEQ_PIO_TRACE="$work" \
  cargo test --manifest-path firmware/host-bus/Cargo.toml --test e2e_tls13_10baset \
  local_loopback -- --nocapture > "$work/test.log" 2>&1
"$py" sim/flythrough/capture.py "$work" --protocol eth
"$py" sim/flythrough/routing.py "$work" --protocol eth
"$py" sim/flythrough/eth.py
```

The camera move was inspired by [this chip flythrough](https://x.com/rohancalum/status/2132255545495290343/video/1). All frames here are rendered from the ProtoSeq scene.
