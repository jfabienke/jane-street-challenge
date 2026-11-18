# Capturing the protocol traces

From the repository root, run `python3 sim/scope/render.py` with Icarus Verilog
(`iverilog` and `vvp`) and Pillow installed. The script runs five self-checking
benches, verifies the selected transactions and writes the [README animation](../../docs/architecture/oscilloscope-sweep.gif).

| Display | Source | What to look for |
| --- | --- | --- |
| UART | [Full-core test 3](../regress/tb_proto_core.sv) | Idle high, start low, then `0x41` least-significant bit first and a high stop bit. |
| SPI | [Flash bench, step 3](../regress/tb_spi_flash.sv) | Sample MOSI on the first eight rising SCK edges to read the JEDEC ID command `0x9F`. |
| I²C | [EEPROM bench, step 3](../regress/tb_i2c_eeprom.sv) | SDA falls while SCL is high for START. The next nine rising edges carry address `0x50`, the write bit and the peripheral’s low ACK. |
| USB LS | [USB bench, step 1](../regress/tb_usb_ls.sv) | End of a SETUP token on the modeled Wing bus. D+ and D− share the same two rails. Both go low for two bit times (SE0), then D− goes high for one driven J bit. The pull resistors maintain J after release. |
| 10BASE-T | [Ethernet bench, step 5](../regress/tb_eth_10baset.sv) | The digital TD+ leg during the alternating preamble. Each bit has a mid-bit transition. |
| IrDA SIR | [Full-core test 14](../regress/tb_proto_core.sv) | The same UART byte as the first row, sent through the infrared line coder. Each zero data bit produces a six-clock active-low pulse within a 32-clock bit cell. |

The capture wrapper samples bench signals on falling core-clock edges after the
sequential logic settles. Each row shows a separate transaction. Vertical grid
lines are 16 local core clocks apart, and the count at the right gives the full
window. The sweep speed is for playback. Electrical rise times and cable effects
are outside these digital models.
