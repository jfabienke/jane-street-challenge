<!---

This file is used to generate your project datasheet. Please fill in the information below and delete any unused
sections.

You can also include images in this folder and reference them in the markdown. Each image must be less than
512 kb in size, and the combined size of all images must be less than 1 MB.
-->

## How it works

A microcoded protocol emulator. A 64-bit VLIW sequencer (SBB-03) fetches one instruction per cycle from a 256 x 64 on-chip SRAM (the IHP `RM_IHPSG13_1P_256x64_c2_bm_bist` macro) and drives, in the same word, a shift/CRC/pattern-match datapath (SBB-01), two fractional-N timers with a glitch generator and timestamp counter (SBB-05), and a host bridge with a 128-byte CSR map (SBB-07). Protocol behaviour (UART, SPI, CAN-style CRC framing, and so on) is defined by the microcode, not by fixed logic.

The host talks to the chip over an 8-bit strobed bus on the dedicated pins: `ui_in[7]` is the strobe, `ui_in[6]` selects command/address versus data, and `ui_in[5:0]` carries a tagged 4-bit nibble. Commands read and write CSRs, load microcode into the SRAM (16 nibbles per 64-bit word, with read-back), and move data through the TX/RX FIFOs. The chip answers on `uo_out[5:0]` (tagged nibble), with `uo_out[6]` as a DMA request and `uo_out[7]` as an interrupt line. All host inputs pass through 2-flop synchronizers, so the host may run from its own clock (SBB-07 §2 gives the minimum strobe high/low times; the reference shim and the test use 4 to 6 clocks each).

The protocol channels are on the bidirectional pins: `uio[0]` is the TX serializer output, `uio[7:1]` are inputs selectable by CSR as RX data, external shift clock or branch condition.

## How to test

Hold `rst_n` low for at least 2 clocks with a 50 MHz clock running. Over the host bus, read CSR `0x7F`; it returns `0x53`. Load a program with the SRAM command (header, PC low/high nibbles, 16 data nibbles per word), verify it with a read-back, then write `CSR_CORE_CTRL` (`0x00`) = `0x01` to start the sequencer. `test/test.py` does exactly this at pin level and is the reference for the bus timing.

## External hardware

A host that can drive the strobed bus: the RP2350 on the Tiny Tapeout demo board, or any MCU with 8 spare GPIOs out and 8 in. For protocol work, a PMOD or jumper wires on `uio[7:0]` to the device under test (or a USB-UART adapter on `uio[0]` to watch TX).
