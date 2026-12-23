# Capturing the protocol traces

From the repository root, run `python3 sim/scope/render.py` with Icarus Verilog
(`iverilog` and `vvp`) and Pillow installed. The script runs five self-checking
benches, verifies the selected transactions and writes the [README animation](../../docs/architecture/oscilloscope-sweep.gif).

| Display | Source | What to look for |
| --- | --- | --- |
| UART | [Full-core test 3](../regress/tb_proto_core.sv) | Idle high, start low, then `0x41` least-significant bit first and a high stop bit. |
| SPI | [Flash bench, step 3](../regress/tb_spi_flash.sv) | Sample MOSI on the first eight rising SCK edges to read the JEDEC ID command `0x9F`. |
| I²C | [EEPROM bench, step 3](../regress/tb_i2c_eeprom.sv) | SDA falls while SCL is high for START. The next nine rising edges carry address `0x50`, the write bit and the peripheral’s low ACK. |
| USB LS | [USB bench, step 1](../regress/tb_usb_ls.sv) | End of a SETUP token on the modeled Rev A Wing bus (UIO0/1). D+ and D− share the same two rails. Both go low for two bit times (SE0), then D− goes high for one driven J bit. The pull resistors maintain J after release. |
| 10BASE-T | [Ethernet bench, step 5](../regress/tb_eth_10baset.sv) | The digital TD+ leg during the alternating preamble. Each bit has a mid-bit transition. |
| IrDA SIR | [Full-core test 14](../regress/tb_proto_core.sv) | The same UART byte as the first row, sent through the infrared line coder. Each zero data bit produces a six-clock active-low pulse within a 32-clock bit cell. |

The capture wrapper samples bench signals on falling core-clock edges after the
sequential logic settles. Each row shows a separate transaction. Vertical grid
lines are 16 local core clocks apart, and the count at the right gives the full
window. The sweep speed is for playback. Electrical rise times and cable effects
are outside these digital models.

## Animating a protocol change

Run `node sim/scope/render-switch.mjs` from the repository root with Node.js 20+,
Python 3, Cargo and Icarus Verilog installed. The [generator](render-switch.mjs)
produces a self-contained [animated SVG](../../docs/architecture/protocol-switch.svg)
for the README. Reduced-motion viewers see both complete waveforms.

The capture assembles `uart_tx.pasm` and passes it to the SPI flash bench
with `+UART_IMAGE`. One core sends a UART character, pauses in its idle loop and accepts the SPI
image over the host bus without a reset. The generator checks the address and value of every
SRAM write, decodes the UART start, data and stop bits, and samples MOSI and
MISO on all 32 rising SCK edges. The bench also reads the ID through the RX
FIFO. The sweep speeds and upload interval are scaled separately for playback.

The same run produces [protocol-switch.json](protocol-switch.json) for the viewer.
Run `python3 scripts/build_viewer_data.py` to refresh the offline bundle.
Run `node sim/scope/render-tour.mjs` with `rsvg-convert` and FFmpeg (libx264)
to render the [18-second walkthrough](https://jfabienke.github.io/jane-street-challenge/protocol-switch.mp4).
The UART, upload and SPI sections use separate time scales. The independent
pad-7 timestamp is checked in the [bench](../regress/tb_spi_flash.sv).

## Replaying the VLIW sequencer

Run `node sim/scope/render-execution.mjs` with Node.js 20+, Python 3 and Icarus
Verilog to rebuild the [execution replay](../../docs/architecture/vliw-execution.svg).
It runs the SPI flash bench and captures the executing PC, issued word and
engine-let control inputs at each rising core-clock edge of the JEDEC ID read.
FIFO occupancy, shift-register contents, timer count and pin levels are sampled
after that edge settles.

The left column shows the SRAM program. The highlighted row and the 64-bit word
belong to the same issued instruction. Colored lines mark asserted load, pop
and start strobes. The clock label counts from the successful FIFO poll.
Playback holds selected edges, including all eight rising SCK edges of the
command byte. With reduced motion enabled, the replay shows the first PC 03
issue. For the full instruction trace, run `python3 sim/scope/capture.py spi-execution`.
