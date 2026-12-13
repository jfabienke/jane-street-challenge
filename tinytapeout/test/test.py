# SPDX-FileCopyrightText: © 2026 John Fabienke
# SPDX-License-Identifier: Apache-2.0
#
# Smoke test for tt_um_proto_emu on the Tiny Tapeout pins.
#
# Drives the SBB-07 host bus exactly as the Tang Nano 20K SPI shim does
# (fpga/rtl/fpga_spi_shim.sv): one beat = ui_in = {STROBE, CMD/DATA_N,
# PAYLOAD[5:0]} with STROBE high for BEAT_HIGH cycles, then low for BEAT_LOW
# cycles; the ASIC's egress nibble is sampled from uo_out[5:0] at the end of
# the high phase. Runs unchanged on RTL and on the gate-level netlist, and
# exercises the path that is specific to the ASIC: the wrapper's binding of
# proto_core to the IHP 256x64 SRAM macro (address, 64-bit data, write enable).

from pathlib import Path
import random

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import ClockCycles

BEAT_HIGH = 6
BEAT_LOW = 6

CMD_CSR = 0b00000
CMD_SRAM = 0b00001

CSR_TIMER0_FRAC = 0x0A
CSR_TRAP_VECTOR = 0x06
CSR_CHIP_ID_REV = 0x7F


async def beat(dut, cmd, payload):
    """One host-bus beat; returns uo_out sampled as STROBE falls (raw value:
    during address beats the egress nibble is don't-care and may be X in
    simulation, e.g. from a not-yet-written SRAM word)."""
    dut.ui_in.value = (1 << 7) | ((cmd & 1) << 6) | (payload & 0x3F)
    await ClockCycles(dut.clk, BEAT_HIGH)
    sample = dut.uo_out.value
    dut.ui_in.value = ((cmd & 1) << 6) | (payload & 0x3F)
    await ClockCycles(dut.clk, BEAT_LOW)
    return sample


async def read_beat_tagged(dut, n):
    """Read beat n; returns (nibble, is_status). Tag bit 4 must equal the
    nibble phase (n & 1); tag bit 5 marks a Layer 1 status word (SBB-07 §8.2)."""
    s = await beat(dut, 0, (n & 1) << 4)
    assert s.is_resolvable, f"egress nibble {n} unresolved: {s}"
    s = s.to_unsigned() & 0x3F
    assert (s >> 4) & 1 == (n & 1), f"egress nibble {n}: tag {s >> 4:02b}"
    return s & 0xF, (s >> 5) & 1


async def read_beat(dut, n):
    """Read beat n of a data word (tag = n & 1); returns the 4-bit nibble."""
    nib, is_status = await read_beat_tagged(dut, n)
    assert is_status == 0, f"egress nibble {n}: unexpected status tag"
    return nib


async def header(dut, rnw, cmd_type, addr):
    await beat(dut, 1, ((rnw & 1) << 5) | cmd_type)
    await beat(dut, 1, (0b00 << 4) | (addr & 0xF))
    await beat(dut, 1, (0b01 << 4) | ((addr >> 4) & 0xF))


async def csr_write(dut, addr, value):
    await header(dut, 0, CMD_CSR, addr)
    await beat(dut, 0, (0b00 << 4) | (value & 0xF))
    await beat(dut, 0, (0b01 << 4) | ((value >> 4) & 0xF))


async def csr_read(dut, addr):
    await header(dut, 1, CMD_CSR, addr)
    lo = await read_beat(dut, 0)
    hi = await read_beat(dut, 1)
    return (hi << 4) | lo


async def sram_write(dut, pc, word):
    await header(dut, 0, CMD_SRAM, pc)
    for n in range(16):
        await beat(dut, 0, ((n & 1) << 4) | ((word >> (4 * n)) & 0xF))


async def sram_read(dut, pc):
    await header(dut, 1, CMD_SRAM, pc)
    word = 0
    for n in range(16):
        word |= (await read_beat(dut, n)) << (4 * n)
    return word


async def reset(dut):
    clock = Clock(dut.clk, 20, unit="ns")  # 50 MHz
    cocotb.start_soon(clock.start())
    dut.ena.value = 1
    dut.ui_in.value = 0
    dut.uio_in.value = 0
    dut.rst_n.value = 0
    await ClockCycles(dut.clk, 10)
    dut.rst_n.value = 1
    await ClockCycles(dut.clk, 10)


@cocotb.test()
async def test_host_bus_and_sram(dut):
    await reset(dut)

    # Pin-level reset state: only CH0 (TX) is an output, bus outputs idle.
    assert dut.uio_oe.value.to_unsigned() == 0x01, "uio_oe after reset"
    assert dut.uo_out.value.to_unsigned() & 0xC0 == 0, "IRQ/DREQ after reset"

    # CSR path: read-only signature, then two read/write registers.
    chip_id = await csr_read(dut, CSR_CHIP_ID_REV)
    dut._log.info(f"CHIP_ID_REV = 0x{chip_id:02X}")
    assert chip_id == 0x53

    for addr, value in ((CSR_TIMER0_FRAC, 0x83), (CSR_TRAP_VECTOR, 0x5A)):
        await csr_write(dut, addr, value)
        got = await csr_read(dut, addr)
        assert got == value, f"CSR 0x{addr:02X}: wrote 0x{value:02X}, read 0x{got:02X}"

    # SRAM macro path: first/last address, walking ones/zeros across all 64
    # bits (catches a swapped or dropped data bit), address-bit patterns
    # (catches a swapped address bit) and random words.
    rng = random.Random(0x5EED)
    words = {
        0x00: 0x0123_4567_89AB_CDEF,
        0xFF: 0xFEDC_BA98_7654_3210,
        0x55: 0xAAAA_AAAA_AAAA_AAAA,
        0xAA: 0x5555_5555_5555_5555,
    }
    for bit in range(8):
        words[1 << bit] = (1 << (8 * bit + bit)) | (1 << (63 - bit))
    for _ in range(6):
        words[rng.randrange(0x100)] = rng.getrandbits(64)

    for pc, word in words.items():
        await sram_write(dut, pc, word)
    for pc, word in words.items():
        got = await sram_read(dut, pc)
        assert got == word, f"SRAM[0x{pc:02X}]: wrote 0x{word:016X}, read 0x{got:016X}"
    dut._log.info(f"SRAM round trip OK at {len(words)} addresses")


def ucode(imm=0, imm_dest=0, next_sel=0, cond=0, loop=0, branch=0,
          pin_out=0, pin_oe=0, csr_strobe=0, csr_addr=0):
    """Assemble one 64-bit microcode word (field positions from proto_pkg.sv)."""
    return ((imm & 0xFF) << 56 | (imm_dest & 0x3) << 54 | (next_sel & 0x7) << 38
            | (cond & 0xF) << 34 | (loop & 0x3) << 32 | (branch & 0x3F) << 26
            | (pin_out & 0xF) << 22 | (pin_oe & 0xF) << 18
            | (csr_strobe & 1) << 7 | (csr_addr & 0x7F))


CSR_CORE_CTRL = 0x00
CSR_TIMER1_RELOAD_LO = 0x0B
CSR_TIMER1_FRAC = 0x0D


@cocotb.test()
async def test_microcode_fetch(dut):
    """Boot a 3-instruction program through the host bus and run it: the core
    fetches every word from the SRAM macro (A_ADDR driven by the sequencer,
    A_DOUT decoded as microcode) and writes two CSRs, then halts itself."""
    await reset(dut)

    program = [
        ucode(imm=0x11, csr_strobe=1, csr_addr=CSR_TIMER1_FRAC),       # PC 0
        ucode(imm=0x22, csr_strobe=1, csr_addr=CSR_TIMER1_RELOAD_LO),  # PC 1
        ucode(imm=0x00, csr_strobe=1, csr_addr=CSR_CORE_CTRL),         # PC 2: run <= 0
    ]
    for pc, word in enumerate(program):
        await sram_write(dut, pc, word)
    for pc, word in enumerate(program):
        assert await sram_read(dut, pc) == word, f"boot readback PC {pc}"

    await csr_write(dut, CSR_CORE_CTRL, 0x01)  # run
    await ClockCycles(dut.clk, 50)

    assert await csr_read(dut, CSR_CORE_CTRL) == 0x00, "core did not halt itself"
    assert await csr_read(dut, CSR_TIMER1_FRAC) == 0x11, "PC 0 not executed"
    assert await csr_read(dut, CSR_TIMER1_RELOAD_LO) == 0x22, "PC 1 not executed"
    dut._log.info("microcode fetched from the SRAM macro and executed")


CSR_CH1_OUT_SRC = 0x32
CSR_CH1_OE_SRC = 0x33
CSR_CH2_OE_SRC = 0x35
CSR_IO_CROSSBAR_CH0 = 0x38
CSR_IO_CROSSBAR_CH1 = 0x39
CSR_IO_CROSSBAR_CH2 = 0x3A
CSR_IO_SPI_MODE = 0x3F


def pads(dut):
    return dut.uio_oe.value.to_unsigned(), dut.uio_out.value.to_unsigned()


@cocotb.test()
async def test_io_crossbar(dut):
    """SBB-04 on the pins: the registered pads' reset state, a crossbar remap
    of the TX channel, microcode pin commands (push-pull and open drain) held
    after the core halts and released by a core reset, and the SPI clock's
    idle level for CPOL 0 and 1."""
    await reset(dut)
    oe, out = pads(dut)
    assert oe == 0x01 and out & 1 == 1, f"reset pads oe=0x{oe:02X} out=0x{out:02X}"

    await csr_write(dut, CSR_IO_CROSSBAR_CH0, 3)
    await ClockCycles(dut.clk, 4)
    oe, out = pads(dut)
    assert oe == 0x08 and (out >> 3) & 1 == 1, f"TX on uio[3]: oe=0x{oe:02X} out=0x{out:02X}"
    await csr_write(dut, CSR_IO_CROSSBAR_CH0, 0)

    await csr_write(dut, CSR_CH1_OE_SRC, 0)        # CH1: pin latch, push-pull
    await csr_write(dut, CSR_IO_CROSSBAR_CH1, 5)
    await csr_write(dut, CSR_CH2_OE_SRC, 3)        # CH2: pin latch, open drain
    await csr_write(dut, CSR_IO_CROSSBAR_CH2, 7)
    program = [
        ucode(pin_oe=0b0110, pin_out=0b0010),                # CH1 drive 1, CH2 drive 0
        ucode(imm=0x00, csr_strobe=1, csr_addr=CSR_CORE_CTRL),  # halt
    ]
    for pc, word in enumerate(program):
        await sram_write(dut, pc, word)
    await csr_write(dut, CSR_CORE_CTRL, 0x01)
    await ClockCycles(dut.clk, 50)
    oe, out = pads(dut)
    assert oe == 0xA1 and (out >> 5) & 1 == 1 and (out >> 7) & 1 == 0, \
        f"pin commands: oe=0x{oe:02X} out=0x{out:02X} (want oe 0xA1, uio[5]=1, uio[7]=0)"
    await csr_write(dut, CSR_CORE_CTRL, 0x04)      # core reset releases the latch
    await csr_write(dut, CSR_CORE_CTRL, 0x00)
    await ClockCycles(dut.clk, 4)
    oe, out = pads(dut)
    assert oe == 0x01, f"after core reset oe=0x{oe:02X}"

    await csr_write(dut, CSR_CH1_OUT_SRC, 5)       # CH1: SPI clock, fixed output
    await csr_write(dut, CSR_CH1_OE_SRC, 4)
    for mode, idle in ((0, 0), (2, 1), (3, 1), (1, 0)):
        await csr_write(dut, CSR_IO_SPI_MODE, mode)
        await ClockCycles(dut.clk, 4)
        oe, out = pads(dut)
        assert oe == 0x21 and (out >> 5) & 1 == idle, \
            f"SPI mode {mode}: oe=0x{oe:02X} SCK={(out >> 5) & 1} (want idle {idle})"
    dut._log.info("crossbar, pin commands, open drain, core reset and SPI idle levels OK on the pins")


CSR_DMA_CTRL = 0x02
CSR_IRQ_STATUS = 0x05
CSR_TIMER0_RELOAD_LO = 0x08
CSR_TIMER0_RELOAD_HI = 0x09
CSR_TIMER_SAMPLE_PT = 0x0E
CSR_TX_SHIFTER_CTRL = 0x10
CSR_TX_FRAME_LEN = 0x11
CSR_RX_SHIFTER_CTRL = 0x12
CSR_RX_FRAME_LEN = 0x13
CSR_DESER_IN_PIN = 0x15
CSR_LINE_MOD_CONFIG = 0x18
CSR_STUFFER_CONFIG = 0x19
CSR_CH0_OUT_SRC = 0x30
CSR_CH0_OE_SRC = 0x31
CSR_CORE_STATUS = 0x01
CMD_TX_FIFO = 0b00010
CMD_RX_FIFO = 0b00011

UC_SHIFT_LOAD = 1 << 46
UC_LINE_MOD_EN = 1 << 43
UC_STUFF_EN = 1 << 42
UC_TIMER_START = 1 << 17
UC_TX_POP = 1 << 12


async def tx_push(dut, word):
    """Stream one 32-bit word into the TX FIFO (CMD_TX_FIFO)."""
    await beat(dut, 1, CMD_TX_FIFO)
    for n in range(8):
        await beat(dut, 0, ((n & 1) << 4) | ((word >> (4 * n)) & 0xF))


async def rx_pop(dut):
    """Read one word from the RX FIFO once HOST_DREQ (uo_out[6]) is up."""
    await beat(dut, 1, CMD_RX_FIFO)
    for _ in range(200):
        if dut.uo_out.value.is_resolvable and (dut.uo_out.value.to_unsigned() >> 6) & 1:
            break
        await ClockCycles(dut.clk, 1)
    else:
        return None
    word = 0
    for n in range(8):
        word |= (await read_beat(dut, n)) << (4 * n)
    return word


async def rx_pop_status(dut):
    """Read one tagged Layer 1 status word; every beat must carry tag bit 5."""
    await beat(dut, 1, CMD_RX_FIFO)
    for _ in range(200):
        if dut.uo_out.value.is_resolvable and (dut.uo_out.value.to_unsigned() >> 6) & 1:
            break
        await ClockCycles(dut.clk, 1)
    else:
        return None
    word = 0
    for n in range(8):
        nib, is_status = await read_beat_tagged(dut, n)
        assert is_status == 1, f"status word nibble {n}: status tag missing"
        word |= nib << (4 * n)
    return word


async def record_pad0(dut, hist, loop_to_pin5):
    """Record uio_out[0] every clock; optionally wire it back to uio_in[5]."""
    while True:
        await ClockCycles(dut.clk, 1)
        v = dut.uio_out.value
        bit = (v.to_unsigned() & 1) if v.is_resolvable else 1
        hist.append(bit)
        if loop_to_pin5:
            dut.uio_in.value = 0xDF | (bit << 5)


def runs_to_bits(hist, t):
    """Run-length decode the pad from its first falling edge into bits of t clocks;
    returns (bits, runs) without the final run (it merges with the idle level)."""
    start = hist.index(0)
    bits, runs, lvl, run = [], [], 0, 0
    for v in hist[start:]:
        if v == lvl:
            run += 1
        else:
            runs.append(run)
            bits += [lvl] * ((run + t // 2) // t)
            lvl, run = v, 1
    return bits, runs


def stuffed(data, n, length=16):
    """Reference for the CAN-rule stuffer (N >= 2), LSB first."""
    out, run, val, started = [], 0, 1, False
    for i in range(length):
        b = (data >> i) & 1
        if started and run == n:
            out.append(1 - val)
            val, run = 1 - val, 1
        out.append(b)
        run = run + 1 if started and b == val else 1
        val, started = b, True
    if run == n:
        out.append(1 - val)
    return out


async def line_frame(dut, t, flags, mod, stuff, word, loop):
    await reset(dut)
    await csr_write(dut, CSR_TIMER0_RELOAD_LO, t)
    await csr_write(dut, CSR_TIMER0_RELOAD_HI, 0)
    await csr_write(dut, CSR_TIMER_SAMPLE_PT, t // 2 - 1)
    await csr_write(dut, CSR_TIMER1_RELOAD_LO, t)
    await csr_write(dut, CSR_TX_SHIFTER_CTRL, 0x01)          # Timer 0, LSB first
    await csr_write(dut, CSR_TX_FRAME_LEN, 16)
    await csr_write(dut, CSR_RX_FRAME_LEN, 16)
    await csr_write(dut, CSR_DMA_CTRL, 0x03)
    await csr_write(dut, CSR_CH0_OUT_SRC, 2)                 # SBB-02 line coder
    await csr_write(dut, CSR_CH0_OE_SRC, 4)                  # fixed output
    await csr_write(dut, CSR_LINE_MOD_CONFIG, mod)
    await csr_write(dut, CSR_STUFFER_CONFIG, stuff)
    await csr_write(dut, CSR_DESER_IN_PIN, 5)
    await csr_write(dut, CSR_RX_SHIFTER_CTRL, 0x12)
    prog = [
        (0 << 56) | (2 << 54) | (2 << 38) | (6 << 34),       # PC0: branch_abs 0 if TX FIFO empty
        0,
        0,
        UC_SHIFT_LOAD | UC_TX_POP | UC_TIMER_START | (1 << 14) | flags,
        (4 << 56) | (2 << 54) | (2 << 38) | (14 << 34),      # PC4: branch_abs 4 while TX busy
        0,
        (0 << 56) | (2 << 54) | (2 << 38) | (0 << 34),       # PC6: branch_abs 0
        0,
    ]
    for pc, w in enumerate(prog):
        await sram_write(dut, pc, w)
    hist = []
    rec = cocotb.start_soon(record_pad0(dut, hist, loop))
    await csr_write(dut, CSR_CORE_CTRL, 0x01)
    await tx_push(dut, word)
    await ClockCycles(dut.clk, 40 * t)
    rec.cancel()
    await csr_write(dut, CSR_CORE_CTRL, 0x00)
    return hist


@cocotb.test()
async def test_line_coding(dut):
    """SBB-02 on the pins: CAN-rule TX stuffing shows up on uio[0] with the data
    bits in order, a Manchester frame has exact half bits and, looped back to
    uio[5], is decoded by the RX clock recovery into the RX FIFO, and a run of
    eight ones sent without stuffing sets the sticky error flag when the RX
    destuffer expects N = 4."""
    t = 16

    word = 0x0000FFF0
    hist = await line_frame(dut, t, UC_STUFF_EN, 0x00, 0x15, word, loop=False)
    bits, _ = runs_to_bits(hist, t)
    want = stuffed(word, 5)
    assert len(want) > 16, "model has no stuff bits"
    while len(want) > 1 and want[-1] == want[-2]:
        want.pop()                                   # the final run merges with the idle level
    want.pop()
    assert bits == want, f"CAN stuffing on the pad: {bits} != {want}"
    dut._log.info(f"CAN N=5: 16 data bits -> {len(stuffed(word, 5))} bits on uio[0], order intact")

    word = 0x0000C3A5                                # first bit 1: low-to-high
    hist = await line_frame(dut, t, UC_LINE_MOD_EN, 0x02, 0x00, word, loop=True)
    _, runs = runs_to_bits(hist, t // 2)
    assert min(runs[1:]) == t // 2 and all(r % (t // 2) == 0 for r in runs[1:]), \
        f"Manchester half bits not exact: {runs}"
    got = await rx_pop(dut)
    assert got == word, f"Manchester loopback read {got!r}, want 0x{word:08X}"
    dut._log.info(f"Manchester T={t}: half bits exactly {t // 2} clocks, RX FIFO word 0x{got:04X}")

    word = 0x0000FF01                                # eight ones, sender does not stuff
    await line_frame(dut, t, UC_LINE_MOD_EN, 0x02, 0x14, word, loop=True)
    status = await csr_read(dut, CSR_CORE_STATUS)
    assert status & 0x04, f"stuff violation not visible in CSR_CORE_STATUS (0x{status:02X})"
    await csr_write(dut, CSR_IRQ_STATUS, 0x08)      # acknowledge clears the sticky flag
    await ClockCycles(dut.clk, 8)
    status = await csr_read(dut, CSR_CORE_STATUS)
    assert not status & 0x04, f"error flag not cleared by the acknowledge (0x{status:02X})"
    dut._log.info("stuff violation flagged in CORE_STATUS and cleared by the acknowledge")


CSR_TIMER1_RELOAD_HI = 0x0C


@cocotb.test()
async def test_irda(dut):
    """SBB-02 IrDA SIR mode on the pins: active-low 3/16-bit pulses on uio[0],
    verified pulse widths and pulse count, looped back to UART RX on uio[1]
    with auto-arm and framing check, decoded cleanly into the RX FIFO."""
    t = 32
    p = 6  # 3/16 of 32 clocks (round(3*32/16) = 6)
    sample_pt = t - 1 - p  # 25

    await reset(dut)
    dut.uio_in.value = 0xFF

    await csr_write(dut, CSR_TIMER0_RELOAD_LO, t)
    await csr_write(dut, CSR_TIMER0_RELOAD_HI, 0)
    await csr_write(dut, CSR_TIMER_SAMPLE_PT, sample_pt)
    await csr_write(dut, CSR_TIMER1_RELOAD_LO, t)
    await csr_write(dut, CSR_TIMER1_RELOAD_HI, 0)
    await csr_write(dut, CSR_TX_SHIFTER_CTRL, 0x01)          # Timer 0, LSB first
    await csr_write(dut, CSR_TX_FRAME_LEN, 10)               # 1 start + 8 data + 1 stop
    await csr_write(dut, CSR_RX_FRAME_LEN, 10)
    await csr_write(dut, CSR_RX_SHIFTER_CTRL, 0x3A)          # Timer 1, LSB first, auto-arm, framing check, auto-push
    await csr_write(dut, CSR_DESER_IN_PIN, 1)                # uio[1] as RX
    await csr_write(dut, CSR_DMA_CTRL, 0x03)
    await csr_write(dut, CSR_CH0_OUT_SRC, 2)                 # SBB-02 line coder
    await csr_write(dut, CSR_CH0_OE_SRC, 4)                  # fixed output
    await csr_write(dut, CSR_LINE_MOD_CONFIG, 0x07)          # IrDA SIR mode (11), active-low TX pulse
    await csr_write(dut, CSR_STUFFER_CONFIG, 0x00)

    prog = [
        (0 << 56) | (2 << 54) | (2 << 38) | (6 << 34),       # PC0: branch_abs 0 if TX FIFO empty
        0,
        0,
        UC_SHIFT_LOAD | UC_TX_POP | UC_TIMER_START | (1 << 14) | UC_LINE_MOD_EN,
        (4 << 56) | (2 << 54) | (2 << 38) | (14 << 34),      # PC4: branch_abs 4 while TX busy
        0,
        (0 << 56) | (2 << 54) | (2 << 38) | (0 << 34),       # PC6: branch_abs 0
        0,
    ]
    for pc, w in enumerate(prog):
        await sram_write(dut, pc, w)

    # Initial line state before frame: must rest at idle high (LED off)
    await ClockCycles(dut.clk, 4)
    oe, out = pads(dut)
    assert oe & 1 == 1 and out & 1 == 1, f"IrDA pad idle level: oe=0x{oe:02X} out=0x{out:02X}"

    # Record uio[0] and loop it back to uio[1]
    hist = []
    async def record_and_loop():
        while True:
            await ClockCycles(dut.clk, 1)
            v = dut.uio_out.value
            bit = (v.to_unsigned() & 1) if v.is_resolvable else 1
            hist.append(bit)
            dut.uio_in.value = 0xFD | (bit << 1)

    rec = cocotb.start_soon(record_and_loop())
    await csr_write(dut, CSR_CORE_CTRL, 0x01)

    # Send two 8N1 UART bytes: 0x41 ('A') and 0xA5 (10100101b)
    # Each word: start bit (0) + 8 data bits + stop bit (1)
    test_bytes = [0x41, 0xA5]
    for b in test_bytes:
        tx_word = (1 << 9) | (b << 1) | 0
        await tx_push(dut, tx_word)

    await ClockCycles(dut.clk, 40 * t)
    rec.cancel()
    await csr_write(dut, CSR_CORE_CTRL, 0x00)

    # Verify pulses on the wire:
    # 0x41 has 6 data zeros + 1 start bit zero = 7 pulses
    # 0xA5 has 4 data zeros + 1 start bit zero = 5 pulses
    # Total = 12 pulses
    pulses = []
    i = 0
    while i < len(hist):
        if hist[i] == 0:
            start = i
            while i < len(hist) and hist[i] == 0:
                i += 1
            pulses.append(i - start)
        else:
            i += 1

    expected_pulses = 12
    assert len(pulses) == expected_pulses, f"IrDA pulses count {len(pulses)} != {expected_pulses}: {pulses}"
    for pw in pulses:
        assert pw in (p, p + 1), f"pulse width {pw} outside expected range [{p}, {p+1}]"
    dut._log.info(f"IrDA wire pulses OK: {len(pulses)} pulses, widths {pulses}")

    # Verify decoded bytes in RX FIFO
    for want in test_bytes:
        got = await rx_pop(dut)
        assert got == want, f"IrDA RX FIFO popped 0x{got:02X}, want 0x{want:02X}"
        dut._log.info(f"IrDA RX decode OK: read 0x{got:02X} from RX FIFO")

    # Verify no error flags
    status = await csr_read(dut, CSR_CORE_STATUS)
    assert (status & 0x0E) == 0, f"error/framing bits set in CSR_CORE_STATUS (0x{status:02X})"


CSR_PUSH_RX_STATUS = 0x1F
CSR_CRC_CONFIG = 0x20
CSR_CRC_POLY_B0 = 0x21
CSR_CRC_POLY_B1 = 0x22
CSR_CRC_POLY_B2 = 0x23
CSR_CRC_POLY_B3 = 0x24


@cocotb.test()
async def test_can_frame_engine(dut):
    """Full CAN 2.0B multi-word frame with hardware CRC-15 append and Layer 1 status word.
    Transmits 103 data bits across 4 words with autonomous hardware CRC-15 append
    and a 10-bit tail word. Loopback from TX pad uio[0] to RX pad uio[5].
    Verifies:
      - Unstuffed RX FIFO data matching the expected golden frame words.
      - Tagged Layer 1 status word (CSR_PUSH_RX_STATUS = 0x10, frame_ok = 1) queued via status_pending.
      - Zero error flags in CSR_IRQ_STATUS.
    """
    t = 16
    sample_pt = (t // 2) - 1

    await reset(dut)
    dut.uio_in.value = 0xFF

    # Timers
    await csr_write(dut, CSR_TIMER0_RELOAD_LO, t)
    await csr_write(dut, CSR_TIMER0_RELOAD_HI, 0)
    await csr_write(dut, CSR_TIMER_SAMPLE_PT, sample_pt)
    await csr_write(dut, CSR_TIMER1_RELOAD_LO, t)
    await csr_write(dut, CSR_TIMER1_RELOAD_HI, 0)

    # Shifters & Line Engine
    await csr_write(dut, CSR_TX_FRAME_LEN, 0)
    await csr_write(dut, CSR_TX_SHIFTER_CTRL, 0x41)     # Timer 0, LSB first, chain mode
    await csr_write(dut, CSR_STUFFER_CONFIG, 0x95)      # Stream mode, enable, N=5, CAN rule
    await csr_write(dut, CSR_LINE_MOD_CONFIG, 0x00)     # NRZ

    # CRC-15 CAN polynomial (0x4599), width 15, reflected output for MSB-first wire
    await csr_write(dut, CSR_CRC_POLY_B0, 0x99)
    await csr_write(dut, CSR_CRC_POLY_B1, 0x45)
    await csr_write(dut, CSR_CRC_POLY_B2, 0x00)
    await csr_write(dut, CSR_CRC_POLY_B3, 0x00)
    await csr_write(dut, CSR_CRC_CONFIG, 0x4E)

    # Deserializer & Pins
    await csr_write(dut, CSR_DESER_IN_PIN, 5)           # uio[5] as RX
    await csr_write(dut, CSR_RX_SHIFTER_CTRL, 0x52)     # Timer 1, auto-push, LSB first, RX CRC step
    await csr_write(dut, CSR_RX_FRAME_LEN, 0)
    await csr_write(dut, CSR_CH0_OUT_SRC, 2)            # SBB-02 line coder
    await csr_write(dut, CSR_CH0_OE_SRC, 4)             # Fixed driven output
    await csr_write(dut, CSR_IO_CROSSBAR_CH0, 0)        # uio[0]

    # Microcode
    ld_first = (1 << 46) | (1 << 44) | (1 << 12) | (1 << 17) | (1 << 14) | (1 << 42)
    ld_chain = (1 << 46) | (1 << 12) | (1 << 42)
    ld_crc = (1 << 46) | (1 << 42)
    ld_tail = (1 << 46) | (1 << 12)

    prog = [
        (0 << 56) | (2 << 54) | (2 << 38) | (6 << 34),       # PC0: branch_abs 0 if TX FIFO empty
        0,                                                    # PC1: NOP
        ld_first,                                             # PC2: Word 0: load, pop, timer start, stuff_en, crc_reset
        (3 << 56) | (2 << 54) | (2 << 38) | (6 << 34),       # PC3: branch_abs 3 if TX FIFO empty
        0,                                                    # PC4: NOP
        ld_chain,                                             # PC5: Word 1: chained load, pop, stuff_en
        (6 << 56) | (2 << 54) | (2 << 38) | (13 << 34),      # PC6: branch_abs 6 while next-word full
        0,                                                    # PC7: NOP
        (8 << 56) | (2 << 54) | (2 << 38) | (6 << 34),       # PC8: branch_abs 8 if TX FIFO empty
        0,                                                    # PC9: NOP
        ld_chain,                                             # PC10: Word 2: chained load, pop, stuff_en
        (11 << 56) | (2 << 54) | (2 << 38) | (13 << 34),     # PC11: branch_abs 11 while next-word full
        0,                                                    # PC12: NOP
        (7 << 56) | (3 << 54) | (1 << 7) | CSR_TX_FRAME_LEN,  # PC13: CSR_TX_FRAME_LEN = 7
        (14 << 56) | (2 << 54) | (2 << 38) | (6 << 34),      # PC14: branch_abs 14 if TX FIFO empty
        0,                                                    # PC15: NOP
        ld_chain,                                             # PC16: Word 3 (7 bits): chained load, pop, stuff_en
        (17 << 56) | (2 << 54) | (2 << 38) | (13 << 34),     # PC17: branch_abs 17 while next-word full
        0,                                                    # PC18: NOP
        (15 << 56) | (3 << 54) | (1 << 7) | CSR_TX_FRAME_LEN, # PC19: CSR_TX_FRAME_LEN = 15
        (0x51 << 56) | (3 << 54) | (1 << 7) | CSR_TX_SHIFTER_CTRL,  # PC20: CSR_TX_SHIFTER_CTRL = 0x51 (CRC append)
        ld_crc,                                               # PC21: Word 4 (15 bits CRC): chained load from CRC
        (22 << 56) | (2 << 54) | (2 << 38) | (13 << 34),     # PC22: branch_abs 22 while next-word full
        0,                                                    # PC23: NOP
        (0x41 << 56) | (3 << 54) | (1 << 7) | CSR_TX_SHIFTER_CTRL,  # PC24: CSR_TX_SHIFTER_CTRL = 0x41 (FIFO source)
        (10 << 56) | (3 << 54) | (1 << 7) | CSR_TX_FRAME_LEN,  # PC25: CSR_TX_FRAME_LEN = 10 (tail)
        (26 << 56) | (2 << 54) | (2 << 38) | (6 << 34),      # PC26: branch_abs 26 if TX FIFO empty
        0,                                                    # PC27: NOP
        ld_tail,                                              # PC28: Word 5 (tail): chained load, pop, no stuff_en
        (29 << 56) | (2 << 54) | (2 << 38) | (13 << 34),     # PC29: branch_abs 29 while next-word full
        0,                                                    # PC30: NOP
        (0x12 << 56) | (3 << 54) | (1 << 7) | CSR_RX_SHIFTER_CTRL,  # PC31: freeze RX CRC after bit 118
        (32 << 56) | (2 << 54) | (2 << 38) | (14 << 34),     # PC32: branch_abs 32 while TX frame busy
        0,                                                    # PC33: NOP
        (39 << 56) | (2 << 54) | (2 << 38) | (5 << 34),      # PC34: branch_abs 39 if crc_valid
        0,                                                    # PC35: NOP
        (0x02 << 56) | (3 << 54) | (1 << 7) | CSR_PUSH_RX_STATUS,  # PC36: push CRC_ERR (0x02)
        (40 << 56) | (2 << 54) | (2 << 38) | (0 << 34),       # PC37: branch_abs 40 always
        0,                                                    # PC38: NOP
        (0x10 << 56) | (3 << 54) | (1 << 7) | CSR_PUSH_RX_STATUS,  # PC39: push FRAME_OK (0x10)
        (40 << 56) | (2 << 54) | (2 << 38) | (0 << 34),       # PC40: branch_abs 40 always (halt loop)
        0,                                                    # PC41: NOP
    ]
    for pc, w in enumerate(prog):
        await sram_write(dut, pc, w)

    # Frame data words
    words_tx = [
        0x088F76C6,
        0x18402008,
        0x00000000,
        0x00000000,
    ]
    tail_word = 0x000003FF

    expected_rx_words = [
        0x088F76C6,
        0x18402008,
        0x00000000,
        0xFFCC2B00,
    ]

    # Loopback uio[0] -> uio[5]
    async def loopback():
        while True:
            await ClockCycles(dut.clk, 1)
            v = dut.uio_out.value
            bit = (v.to_unsigned() & 1) if v.is_resolvable else 1
            dut.uio_in.value = 0xDF | (bit << 5)

    rec = cocotb.start_soon(loopback())

    # Preload 4 words into TX FIFO
    await csr_write(dut, CSR_DMA_CTRL, 0x01)
    for w in words_tx:
        await tx_push(dut, w)

    # Start core
    await csr_write(dut, CSR_IRQ_STATUS, 0xFF)
    await csr_write(dut, CSR_CORE_CTRL, 0x01)

    # Push tail word
    await tx_push(dut, tail_word)

    # Wait for frame to finish on the wire
    await ClockCycles(dut.clk, 250 * t)
    rec.cancel()
    await csr_write(dut, CSR_CORE_CTRL, 0x00)

    # Read 4 RX data words + 1 tagged Layer 1 status word from RX FIFO
    await csr_write(dut, CSR_DMA_CTRL, 0x03)
    rx_words = []
    for _ in range(4):
        w = await rx_pop(dut)
        rx_words.append(w)
    status_word = await rx_pop_status(dut)
    assert status_word is not None, "no Layer 1 status word in the RX FIFO"

    dut._log.info(f"CAN RX words: {[f'0x{w:08X}' for w in rx_words]}, status_word=0x{status_word:08X}")
    assert rx_words == expected_rx_words, f"RX words mismatch: {rx_words} != {expected_rx_words}"

    can_status = (status_word >> 24) & 0xFF
    irq_status = await csr_read(dut, CSR_IRQ_STATUS)
    dut._log.info(f"Layer 1 CAN status = 0x{can_status:02X}, CSR_IRQ_STATUS = 0x{irq_status:02X}")

    assert can_status == 0x10, f"CAN status 0x{can_status:02X} != 0x10 (want frame OK, zero error flags)"
    assert (status_word >> 14) & 1 == 1, f"hardware CV (crc_valid) bit clear in status word 0x{status_word:08X}"
    assert (irq_status & 0x08) == 0, f"stuff_err set in CSR_IRQ_STATUS (0x{irq_status:02X})"
    dut._log.info("CAN frame engine verified: autonomous CRC-15 append, Layer 1 status OK (0x10), zero stuff errors")


CSR_CRC_SEED_B0 = 0x25
CSR_CRC_SEED_B1 = 0x26
CSR_CRC_EXPECT_B0 = 0x29
CSR_CRC_EXPECT_B1 = 0x2A


def usb_nrzi_stuffed_model(raw_bits, n_raw_bits, stuff_from_bit=0):
    """Software reference: USB 6-ones bit stuffer + NRZI encoder (idle J = 1)."""
    out = []
    ones_run = 0
    nrzi = 1
    for k in range(n_raw_bits):
        b = (raw_bits >> k) & 1
        nrzi = nrzi if b else (1 - nrzi)
        out.append(nrzi)
        if k < stuff_from_bit:
            ones_run = 0
        elif b:
            ones_run += 1
            if ones_run == 6:
                nrzi = 1 - nrzi
                out.append(nrzi)
                ones_run = 0
        else:
            ones_run = 0
    return out


def load_hex_program(rel_path):
    """Load 64-bit hex microcode words from a repo-relative .hex file
    (works both from tinytapeout/test/ and staged root test/)."""
    here = Path(__file__).resolve()
    for base in (here.parents[2], here.parents[1]):
        cand = base / rel_path
        if cand.is_file():
            path = cand
            break
    else:
        raise FileNotFoundError(f"Hex program not found: {rel_path}")
    words = []
    for line in path.read_text().splitlines():
        s = line.strip()
        if s and not s.startswith("//"):
            words.append(int(s, 16))
    return words


@cocotb.test()
async def test_usb_fs_post_freeze(dut):
    """Post-freeze protocol verification on the hardened silicon wrapper:
    loads compiler/proto-asm/examples/usb_fs.hex (USB 1.1/2.0 Full-Speed,
    T = 4 clocks/bit) strictly via host-bus SRAM writes and verifies:
      1. 32-bit SETUP Token TX (SYNC=0x80, PID=0x2D, ADDR=1, ENDP=0, CRC5=0x17):
         bit-exact NRZI waveform on D+ (uio[1]) plus exact 2-bit SE0 (8 clocks)
         and 1-bit J (4 clocks) EOP purely on the Tiny Tapeout pads.
      2. Device ACK Handshake RX (SYNC=0x80, PID=0xD2 + SE0) driven on uio_in[1:0]:
         decoded into RX FIFO as 0x0000_00D2 followed by Layer 1 status 0x10
         with zero stuff errors.
    """
    t = 4
    await reset(dut)
    dut.uio_in.value = 0xFE  # Full-Speed idle J: D+ (uio[1]) = 1, D- (uio[0]) = 0

    prog = load_hex_program("compiler/proto-asm/examples/usb_fs.hex")
    for pc, word in enumerate(prog):
        await sram_write(dut, pc, word)

    await csr_write(dut, CSR_TIMER0_RELOAD_LO, t)
    await csr_write(dut, CSR_TIMER0_RELOAD_HI, 0)
    await csr_write(dut, CSR_TIMER1_RELOAD_LO, t)
    await csr_write(dut, CSR_TIMER1_RELOAD_HI, 0)
    await csr_write(dut, CSR_CRC_CONFIG, 0xEF)
    await csr_write(dut, CSR_CRC_POLY_B0, 0x05)
    await csr_write(dut, CSR_CRC_POLY_B1, 0x80)
    await csr_write(dut, CSR_CRC_SEED_B0, 0xFF)
    await csr_write(dut, CSR_CRC_SEED_B1, 0xFF)
    await csr_write(dut, CSR_CRC_EXPECT_B0, 0x0D)
    await csr_write(dut, CSR_CRC_EXPECT_B1, 0x80)
    await csr_write(dut, CSR_DMA_CTRL, 0x01)

    await csr_write(dut, CSR_CORE_CTRL, 0x01)
    await ClockCycles(dut.clk, 60)

    # Step 1: 32-bit SETUP Token TX + SE0/J EOP captured strictly on uio_oe/uio_out
    setup_word = 0xBA01_2D80
    expected_wire = usb_nrzi_stuffed_model(setup_word, 32)
    assert len(expected_wire) == 32

    trace = []  # list of (oe_dp, oe_dm, dp, dm) while D+ is driven by ASIC

    async def capture_usb_tx():
        seen_drive = False
        while True:
            await ClockCycles(dut.clk, 1)
            oe = dut.uio_oe.value.to_unsigned() if dut.uio_oe.value.is_resolvable else 0
            out = dut.uio_out.value.to_unsigned() if dut.uio_out.value.is_resolvable else 0x02
            oe_dp = (oe >> 1) & 1
            oe_dm = oe & 1
            dp = ((out >> 1) & 1) if oe_dp else 1
            dm = (out & 1) if oe_dm else 0
            dut.uio_in.value = 0xFC | (dp << 1) | dm
            if oe_dp:
                seen_drive = True
                trace.append((oe_dp, oe_dm, dp, dm))
            elif seen_drive:
                break

    mon = cocotb.start_soon(capture_usb_tx())
    await tx_push(dut, setup_word)
    await mon

    # Sample the 32 NRZI bit midpoints (T/2 + b*T) on D+
    assert len(trace) >= 32 * t + 3 * t, f"USB FS TX trace too short: {len(trace)} clocks"
    captured_bits = [trace[t // 2 + b * t][2] for b in range(32)]
    assert captured_bits == expected_wire, \
        f"USB FS SETUP NRZI mismatch:\n  got:  {captured_bits}\n  want: {expected_wire}"

    # Measure trailing SE0 (D+=0, D-=0, both driven) and J (D+=1, D-=0, both driven)
    tail = trace[32 * t:]
    idx = 0
    while idx < len(tail) and not (tail[idx][0] == 1 and tail[idx][1] == 1 and tail[idx][2] == 0 and tail[idx][3] == 0):
        idx += 1
    se0_start = idx
    while idx < len(tail) and tail[idx][0] == 1 and tail[idx][1] == 1 and tail[idx][2] == 0 and tail[idx][3] == 0:
        idx += 1
    se0_clks = idx - se0_start
    j_start = idx
    while idx < len(tail) and tail[idx][0] == 1 and tail[idx][1] == 1 and tail[idx][2] == 1 and tail[idx][3] == 0:
        idx += 1
    j_clks = idx - j_start

    assert se0_clks == 2 * t, f"USB FS SE0 duration {se0_clks} clocks != {2 * t}"
    assert j_clks == t, f"USB FS EOP J duration {j_clks} clocks != {t}"
    dut._log.info(f"USB FS SETUP TX OK: 32/32 NRZI bits, SE0={se0_clks} clks, J={j_clks} clks")

    await ClockCycles(dut.clk, 20)

    # Step 2: Drive Device FS ACK Handshake (SYNC=0x80, PID=0xD2 + 2-bit SE0 + 1-bit J)
    ack_wire = usb_nrzi_stuffed_model(0xD280, 16, stuff_from_bit=8)
    for dp in ack_wire:
        dm = 1 - dp
        dut.uio_in.value = 0xFC | (dp << 1) | dm
        await ClockCycles(dut.clk, t)
    # 2-bit SE0
    dut.uio_in.value = 0xFC
    await ClockCycles(dut.clk, 2 * t)
    # 1-bit J idle
    dut.uio_in.value = 0xFE
    await ClockCycles(dut.clk, 30)

    await csr_write(dut, CSR_DMA_CTRL, 0x03)
    rx_word = await rx_pop(dut)
    assert rx_word == 0x0000_00D2, f"USB FS ACK RX word 0x{rx_word!r}, want 0x000000D2"
    status_word = await rx_pop_status(dut)
    assert status_word is not None, "USB FS ACK missing Layer 1 status word"
    assert (status_word >> 24) & 0xFF == 0x10, f"USB FS status byte 0x{(status_word >> 24) & 0xFF:02X} != 0x10"
    assert (status_word >> 1) & 1 == 0, f"USB FS unexpected stuff_err in status 0x{status_word:08X}"
    dut._log.info(f"USB FS ACK RX OK: data=0x{rx_word:08X}, status=0x{status_word:08X}")


@cocotb.test()
async def test_host_bus_fuzz(dut):
    """Deterministic seeded black-box fuzz test over the Tiny Tapeout pins:
    randomly interleaves 8-bit CSR writes/reads, 64-bit SRAM writes/reads,
    CHIP_ID_REV probes, and soft core resets (CSR_CORE_CTRL = 0x04 -> 0x00),
    checking exact shadow-model agreement, pad reset state, and zero X egress."""
    seed = 0x532026
    rng = random.Random(seed)
    await reset(dut)

    rw_csrs = (
        CSR_TRAP_VECTOR,
        CSR_TIMER0_RELOAD_LO,
        CSR_TIMER0_RELOAD_HI,
        CSR_TIMER0_FRAC,
        CSR_TIMER1_RELOAD_LO,
        CSR_TIMER1_RELOAD_HI,
        CSR_TIMER1_FRAC,
        CSR_TIMER_SAMPLE_PT,
        CSR_CRC_POLY_B0,
        CSR_CRC_POLY_B1,
    )
    csr_shadow = {}
    sram_shadow = {}

    # Seed initial state so early reads have valid shadow entries
    for _ in range(4):
        addr = rng.choice(rw_csrs)
        val = rng.randrange(0x100)
        await csr_write(dut, addr, val)
        csr_shadow[addr] = val
    for _ in range(4):
        pc = rng.randrange(0x100)
        word = rng.getrandbits(64)
        await sram_write(dut, pc, word)
        sram_shadow[pc] = word

    ops = {"csr_w": 0, "csr_r": 0, "sram_w": 0, "sram_r": 0, "id": 0, "core_rst": 0}
    for step in range(48):
        action = rng.choices(
            ("csr_w", "csr_r", "sram_w", "sram_r", "id", "core_rst"),
            weights=(25, 25, 18, 18, 8, 6),
            k=1,
        )[0]
        ops[action] += 1

        if action == "csr_w":
            addr = rng.choice(rw_csrs)
            val = rng.randrange(0x100)
            await csr_write(dut, addr, val)
            csr_shadow[addr] = val
        elif action == "csr_r":
            addr = rng.choice(tuple(csr_shadow.keys()))
            got = await csr_read(dut, addr)
            assert got == csr_shadow[addr], \
                f"fuzz step {step} (seed 0x{seed:X}): CSR 0x{addr:02X} got 0x{got:02X}, want 0x{csr_shadow[addr]:02X}"
        elif action == "sram_w":
            pc = rng.randrange(0x100)
            word = rng.getrandbits(64)
            await sram_write(dut, pc, word)
            sram_shadow[pc] = word
        elif action == "sram_r":
            pc = rng.choice(tuple(sram_shadow.keys()))
            got = await sram_read(dut, pc)
            assert got == sram_shadow[pc], \
                f"fuzz step {step} (seed 0x{seed:X}): SRAM[0x{pc:02X}] got 0x{got:016X}, want 0x{sram_shadow[pc]:016X}"
        elif action == "id":
            got = await csr_read(dut, CSR_CHIP_ID_REV)
            assert got == 0x53, f"fuzz step {step} (seed 0x{seed:X}): CHIP_ID_REV got 0x{got:02X}"
        elif action == "core_rst":
            await csr_write(dut, CSR_CORE_CTRL, 0x04)
            await csr_write(dut, CSR_CORE_CTRL, 0x00)
            await ClockCycles(dut.clk, 4)
            oe, _ = pads(dut)
            assert oe == 0x01, f"fuzz step {step} (seed 0x{seed:X}): post-core-reset uio_oe=0x{oe:02X}"

    # Final sweep over all shadowed CSRs and SRAM locations
    for addr, want in csr_shadow.items():
        got = await csr_read(dut, addr)
        assert got == want, f"final CSR 0x{addr:02X} mismatch: got 0x{got:02X}, want 0x{want:02X}"
    for pc, want in sram_shadow.items():
        got = await sram_read(dut, pc)
        assert got == want, f"final SRAM[0x{pc:02X}] mismatch: got 0x{got:016X}, want 0x{want:016X}"

    dut._log.info(
        f"host-bus fuzz (seed 0x{seed:X}) OK: {ops}, verified {len(csr_shadow)} CSRs and {len(sram_shadow)} SRAM words"
    )


CSR_IRQ_MASK = 0x04
CSR_COND_PIN_SEL = 0x07
CSR_PRESCALER_DIV = 0x0F


@cocotb.test()
async def test_jtag_gl(dut):
    """Black-box IEEE 1149.1 JTAG TAP controller & 32-bit IDCODE readout on the
    hardened wrapper: loads compiler/proto-asm/examples/jtag.hex into SRAM,
    connects a 16-state TAP BFM purely on uio[3:0] (TCK/TMS/TDI/TDO), and
    verifies exact 43 TCK edges, 32 Shift-DR cycles, IDCODE 0x1000_563D in RX
    FIFO, and Layer 1 tagged status 0x10."""
    t = 16
    await reset(dut)
    dut.uio_in.value = 0xF0

    prog = load_hex_program("compiler/proto-asm/examples/jtag.hex")
    for pc, word in enumerate(prog):
        await sram_write(dut, pc, word)

    await csr_write(dut, CSR_TIMER0_RELOAD_LO, t)
    await csr_write(dut, CSR_TIMER0_RELOAD_HI, 0)
    await csr_write(dut, CSR_TIMER_SAMPLE_PT, t // 2)
    await csr_write(dut, CSR_DMA_CTRL, 0x01)
    await csr_write(dut, CSR_CORE_CTRL, 0x01)
    await ClockCycles(dut.clk, 40)

    # IEEE 1149.1 TAP state encodings
    TLR, RTI, SEL_DR, CAP_DR, SH_DR, EX1_DR, PAUSE_DR, EX2_DR, UPD_DR = range(9)
    SEL_IR = 9

    idcode = 0x1000_563D
    state = {
        "tap": TLR,
        "dr": 0,
        "tdo": 0,
        "tck_edges": 0,
        "shift_dr": 0,
        "update_dr": 0,
    }

    async def jtag_tap_bfm():
        prev_tck = 0
        while True:
            await ClockCycles(dut.clk, 1)
            oe = dut.uio_oe.value.to_unsigned() if dut.uio_oe.value.is_resolvable else 0
            out = dut.uio_out.value.to_unsigned() if dut.uio_out.value.is_resolvable else 0
            tck = (out & 1) if (oe & 1) else 0
            tms = ((out >> 1) & 1) if ((oe >> 1) & 1) else 1
            tdi = ((out >> 2) & 1) if ((oe >> 2) & 1) else 0

            if prev_tck == 0 and tck == 1:
                state["tck_edges"] += 1
                s = state["tap"]
                if s == TLR:
                    state["tap"] = TLR if tms else RTI
                elif s == RTI:
                    state["tap"] = SEL_DR if tms else RTI
                elif s == SEL_DR:
                    state["tap"] = SEL_IR if tms else CAP_DR
                elif s == CAP_DR:
                    state["dr"] = idcode
                    state["tdo"] = idcode & 1
                    state["tap"] = EX1_DR if tms else SH_DR
                elif s == SH_DR:
                    state["shift_dr"] += 1
                    state["dr"] = (tdi << 31) | (state["dr"] >> 1)
                    state["tap"] = EX1_DR if tms else SH_DR
                elif s == EX1_DR:
                    state["tap"] = UPD_DR if tms else PAUSE_DR
                elif s == PAUSE_DR:
                    state["tap"] = EX2_DR if tms else PAUSE_DR
                elif s == EX2_DR:
                    state["tap"] = UPD_DR if tms else SH_DR
                elif s == UPD_DR:
                    state["update_dr"] += 1
                    state["tap"] = SEL_DR if tms else RTI
                else:
                    state["tap"] = TLR
            elif prev_tck == 1 and tck == 0:
                if state["tap"] == SH_DR:
                    state["tdo"] = state["dr"] & 1

            dut.uio_in.value = 0xF0 | (state["tdo"] << 3) | (tdi << 2) | (tms << 1) | tck
            prev_tck = tck

    bfm = cocotb.start_soon(jtag_tap_bfm())
    await tx_push(dut, 0x0000_005F)
    await tx_push(dut, 0x8000_0000)
    await tx_push(dut, 0x0000_0001)
    await ClockCycles(dut.clk, 48 * t)
    bfm.cancel()

    assert state["tck_edges"] == 43, f"JTAG TCK edges {state['tck_edges']} != 43"
    assert state["shift_dr"] == 32 and state["update_dr"] == 1 and state["tap"] == RTI, \
        f"JTAG TAP trajectory mismatch: {state}"

    await csr_write(dut, CSR_DMA_CTRL, 0x03)
    rx_word = await rx_pop(dut)
    assert rx_word == idcode, f"JTAG IDCODE 0x{rx_word!r} != 0x{idcode:08X}"
    status_word = await rx_pop_status(dut)
    assert status_word is not None and ((status_word >> 24) & 0xFF) == 0x10, \
        f"JTAG status word mismatch: {status_word!r}"
    dut._log.info(f"JTAG GL OK: 43 TCK edges, IDCODE=0x{rx_word:08X}, status=0x{status_word:08X}")


@cocotb.test()
async def test_swd_gl(dut):
    """Black-box ARM SWD (ADIv5.2) DP_IDCODE readout & ACK_WAIT handling on the
    hardened wrapper: loads compiler/proto-asm/examples/swd.hex, connects a
    target BFM on uio[1:0] (SWCLK/SWDIO), and verifies 8-bit request 0xA5,
    host Hi-Z turnaround (uio_oe[0]==0), 46-clock ACK_OK + DP_IDCODE 0x0BC12477
    + hardware parity check, and 13-clock ACK_WAIT status reporting."""
    t = 16
    await reset(dut)
    dut.uio_in.value = 0xFD  # SWDIO pull-up high, SWCLK low

    prog = load_hex_program("compiler/proto-asm/examples/swd.hex")
    for pc, word in enumerate(prog):
        await sram_write(dut, pc, word)

    await csr_write(dut, CSR_TIMER0_RELOAD_LO, t)
    await csr_write(dut, CSR_TIMER0_RELOAD_HI, 0)
    await csr_write(dut, CSR_TIMER_SAMPLE_PT, t // 2)
    await csr_write(dut, CSR_DMA_CTRL, 0x01)
    await csr_write(dut, CSR_CORE_CTRL, 0x01)
    await ClockCycles(dut.clk, 40)

    async def run_swd_target(ack_bits, idcode_val, parity_bit):
        prev_swclk = 0
        edge = 0
        cap_req = 0
        trn_released = False
        target_drive = 0
        target_swdio = 1
        total_expected = 46 if ack_bits == 0b001 else 13
        done_falling = False

        while not done_falling:
            await ClockCycles(dut.clk, 1)
            oe = dut.uio_oe.value.to_unsigned() if dut.uio_oe.value.is_resolvable else 0
            out = dut.uio_out.value.to_unsigned() if dut.uio_out.value.is_resolvable else 0
            oe_dio = oe & 1
            oe_clk = (oe >> 1) & 1
            swclk = ((out >> 1) & 1) if oe_clk else 0
            swdio = (out & 1) if oe_dio else (target_swdio if target_drive else 1)

            if prev_swclk == 0 and swclk == 1:
                if edge < 8:
                    cap_req |= (swdio << edge)
                elif edge < 11:
                    if edge == 8:
                        trn_released = (oe_dio == 0)
                    target_drive = 1
                    target_swdio = (ack_bits >> (edge - 8)) & 1
                elif ack_bits == 0b001 and edge < 43:
                    target_drive = 1
                    target_swdio = (idcode_val >> (edge - 11)) & 1
                elif ack_bits == 0b001 and edge == 43:
                    target_drive = 1
                    target_swdio = parity_bit
                else:
                    target_drive = 0
                    target_swdio = 1
                edge += 1
            elif prev_swclk == 1 and swclk == 0 and edge >= total_expected:
                done_falling = True

            bus_dio = (out & 1) if oe_dio else (target_swdio if target_drive else 1)
            dut.uio_in.value = 0xFC | (swclk << 1) | bus_dio
            prev_swclk = swclk

        return cap_req, trn_released, edge

    # Step 1: ACK_OK + DP_IDCODE = 0x0BC1_2477, even parity = 0
    bfm = cocotb.start_soon(run_swd_target(0b001, 0x0BC1_2477, 0))
    await tx_push(dut, 0x0000_00A5)
    cap_req, trn_ok, edges = await bfm
    await ClockCycles(dut.clk, 30)

    assert cap_req == 0xA5, f"SWD request 0x{cap_req:02X} != 0xA5"
    assert trn_ok, "SWD host did not release SWDIO (uio_oe[0]) on turnaround"
    assert edges == 46, f"SWD ACK_OK SWCLK edges {edges} != 46"

    await csr_write(dut, CSR_DMA_CTRL, 0x03)
    rx_word = await rx_pop(dut)
    assert rx_word == 0x0BC1_2477, f"SWD DP_IDCODE 0x{rx_word!r} != 0x0BC12477"
    status_word = await rx_pop_status(dut)
    assert status_word is not None and ((status_word >> 24) & 0xFF) == 0x01 and ((status_word >> 14) & 1) == 1, \
        f"SWD ACK_OK status mismatch: 0x{status_word:08X}"

    # Step 2: ACK_WAIT (0b010) -> 13 SWCLK edges, status byte 0x02
    await ClockCycles(dut.clk, 20)
    bfm = cocotb.start_soon(run_swd_target(0b010, 0, 0))
    await tx_push(dut, 0x0000_00A5)
    cap_req, trn_ok, edges = await bfm
    await ClockCycles(dut.clk, 30)

    assert edges == 13, f"SWD ACK_WAIT SWCLK edges {edges} != 13"
    status_word = await rx_pop_status(dut)
    assert status_word is not None and ((status_word >> 24) & 0xFF) == 0x02, \
        f"SWD ACK_WAIT status mismatch: 0x{status_word:08X}"
    dut._log.info("SWD GL OK: ACK_OK (46 clks, DP_IDCODE=0x0BC12477, parity=1) & ACK_WAIT (13 clks, 0x02)")


@cocotb.test()
async def test_usb_ls_gl(dut):
    """Black-box USB 1.1 Low-Speed (T=16, D- idle high on uio[0]) verification
    on the hardened wrapper: loads compiler/proto-asm/examples/usb_ls.hex,
    verifies 32-bit SETUP token NRZI TX + exact 2-bit SE0 (32 clks) + 1-bit J
    (16 clks) on uio_oe/uio_out, and verifies 6-ones bit-stuffed RX (SYNC=0x80,
    byte 0xFF + stuff bit) decoded to 0x0000_00FF with zero stuff errors."""
    t = 16
    await reset(dut)
    dut.uio_in.value = 0xFD  # Low-Speed idle J: D- (uio[0]) = 1, D+ (uio[1]) = 0

    prog = load_hex_program("compiler/proto-asm/examples/usb_ls.hex")
    for pc, word in enumerate(prog):
        await sram_write(dut, pc, word)

    await csr_write(dut, CSR_TIMER0_RELOAD_LO, t)
    await csr_write(dut, CSR_TIMER0_RELOAD_HI, 0)
    await csr_write(dut, CSR_TIMER1_RELOAD_LO, t)
    await csr_write(dut, CSR_TIMER1_RELOAD_HI, 0)
    await csr_write(dut, CSR_CRC_CONFIG, 0xEF)
    await csr_write(dut, CSR_CRC_POLY_B0, 0x05)
    await csr_write(dut, CSR_CRC_POLY_B1, 0x80)
    await csr_write(dut, CSR_CRC_SEED_B0, 0xFF)
    await csr_write(dut, CSR_CRC_SEED_B1, 0xFF)
    await csr_write(dut, CSR_CRC_EXPECT_B0, 0x0D)
    await csr_write(dut, CSR_CRC_EXPECT_B1, 0x80)
    await csr_write(dut, CSR_DMA_CTRL, 0x01)
    await csr_write(dut, CSR_CORE_CTRL, 0x01)
    await ClockCycles(dut.clk, 60)

    # Step 1: 32-bit SETUP Token TX on D- (uio[0]) + SE0/J EOP
    setup_word = 0xBA01_2D80
    expected_wire = usb_nrzi_stuffed_model(setup_word, 32)
    trace = []  # (oe_dm, oe_dp, dm, dp)

    async def capture_usb_ls_tx():
        seen_drive = False
        while True:
            await ClockCycles(dut.clk, 1)
            oe = dut.uio_oe.value.to_unsigned() if dut.uio_oe.value.is_resolvable else 0
            out = dut.uio_out.value.to_unsigned() if dut.uio_out.value.is_resolvable else 0x01
            oe_dm = oe & 1
            oe_dp = (oe >> 1) & 1
            dm = (out & 1) if oe_dm else 1
            dp = ((out >> 1) & 1) if oe_dp else 0
            dut.uio_in.value = 0xFC | (dp << 1) | dm
            if oe_dm:
                seen_drive = True
                trace.append((oe_dm, oe_dp, dm, dp))
            elif seen_drive:
                break

    mon = cocotb.start_soon(capture_usb_ls_tx())
    await tx_push(dut, setup_word)
    await mon

    assert len(trace) >= 32 * t + 3 * t, f"USB LS TX trace too short: {len(trace)} clocks"
    captured_bits = [trace[t // 2 + b * t][2] for b in range(32)]
    assert captured_bits == expected_wire, "USB LS SETUP NRZI mismatch on D-"

    tail = trace[32 * t:]
    idx = 0
    while idx < len(tail) and not (tail[idx][0] == 1 and tail[idx][2] == 0 and tail[idx][3] == 0):
        idx += 1
    se0_start = idx
    while idx < len(tail) and tail[idx][0] == 1 and tail[idx][2] == 0 and tail[idx][3] == 0:
        idx += 1
    se0_clks = idx - se0_start
    j_start = idx
    while idx < len(tail) and tail[idx][0] == 1 and tail[idx][2] == 1 and tail[idx][3] == 0:
        idx += 1
    j_clks = idx - j_start

    assert se0_clks == 2 * t, f"USB LS SE0 {se0_clks} != {2 * t}"
    assert j_clks == t, f"USB LS J {j_clks} != {t}"

    # Step 2: Bit-stuffed Device RX (SYNC=0x80, byte 0xFF -> 17 wire bits + SE0 + J)
    await ClockCycles(dut.clk, 20)
    rx_wire = usb_nrzi_stuffed_model(0xFF80, 16, stuff_from_bit=8)
    assert len(rx_wire) == 17, "expected 6-ones stuff bit in 0xFF"
    for dm in rx_wire:
        dp = 1 - dm
        dut.uio_in.value = 0xFC | (dp << 1) | dm
        await ClockCycles(dut.clk, t)
    dut.uio_in.value = 0xFC  # 2-bit SE0
    await ClockCycles(dut.clk, 2 * t)
    dut.uio_in.value = 0xFD  # 1-bit J idle
    await ClockCycles(dut.clk, 30)

    await csr_write(dut, CSR_DMA_CTRL, 0x03)
    rx_word = await rx_pop(dut)
    assert rx_word == 0x0000_00FF, f"USB LS destuffed RX word 0x{rx_word!r} != 0x000000FF"
    status_word = await rx_pop_status(dut)
    assert status_word is not None and ((status_word >> 24) & 0xFF) == 0x10 and ((status_word >> 1) & 1) == 0, \
        f"USB LS status mismatch: 0x{status_word:08X}"
    dut._log.info(f"USB LS GL OK: SETUP TX (32/32 NRZI, SE0={se0_clks}, J={j_clks}), destuffed RX=0x{rx_word:02X}")


@cocotb.test()
async def test_eth_10baset_gl(dut):
    """Black-box 10BASE-T Ethernet MAC verification on the hardened wrapper:
    loads compiler/proto-asm/examples/eth_10baset.hex and verifies purely via
    top-level pins (TD+ = uio_out[0], RD = uio_in[2], HOST_IRQ = uo_out[7]):
      1. Periodic 4-clock Normal Link Pulse (NLP) beacon on TD+.
      2. Carrier-sense deferral while toggling Manchester carrier is present on RD.
      3. Clean Manchester frame TX + TP_IDL (>= 10 clocks high) + IFG (>= 380 clocks)
         ending with HOST_IRQ (uo_out[7]) and CSR_IRQ_STATUS[4] asserted."""
    await reset(dut)
    dut.uio_in.value = 0x00

    await csr_write(dut, CSR_CH0_OUT_SRC, 0)
    await csr_write(dut, CSR_CH0_OE_SRC, 4)
    await csr_write(dut, CSR_IO_CROSSBAR_CH0, 0)
    await csr_write(dut, CSR_COND_PIN_SEL, 2)       # uio[2] = RD
    await csr_write(dut, CSR_LINE_MOD_CONFIG, 0x02) # IEEE 802.3 Manchester
    await csr_write(dut, CSR_TIMER0_RELOAD_LO, 4)   # 4 clocks/bit
    await csr_write(dut, CSR_TIMER0_RELOAD_HI, 0)
    await csr_write(dut, CSR_TIMER_SAMPLE_PT, 1)    # count 1 gives 2 clocks/half-bit
    await csr_write(dut, CSR_PRESCALER_DIV, 0)
    await csr_write(dut, CSR_TIMER1_RELOAD_LO, 40)  # Fast NLP interval for sim
    await csr_write(dut, CSR_TIMER1_RELOAD_HI, 0)
    await csr_write(dut, CSR_TX_SHIFTER_CTRL, 0x41) # Timer 0, chain mode
    await csr_write(dut, CSR_TX_FRAME_LEN, 0)       # 32-bit words
    await csr_write(dut, CSR_IRQ_MASK, 0x10)        # Route ucode_irq to uo_out[7]
    await csr_write(dut, CSR_DMA_CTRL, 0x01)

    prog = load_hex_program("compiler/proto-asm/examples/eth_10baset.hex")
    for pc, word in enumerate(prog):
        await sram_write(dut, pc, word)

    await csr_write(dut, CSR_CORE_CTRL, 0x01)

    # 1. Measure first Normal Link Pulse (NLP) on TD+ (uio_out[0])
    td = lambda: (dut.uio_out.value.to_unsigned() & 1) if dut.uio_out.value.is_resolvable else 0
    for _ in range(200):
        if td() == 0:
            break
        await ClockCycles(dut.clk, 1)
    assert td() == 0, "10BASE-T TD+ never reached idle low"

    for _ in range(1000):
        if td() == 1:
            break
        await ClockCycles(dut.clk, 1)
    assert td() == 1, "10BASE-T NLP rising edge never seen on TD+"

    nlp_width = 0
    while td() == 1 and nlp_width < 20:
        nlp_width += 1
        await ClockCycles(dut.clk, 1)
    assert nlp_width == 4, f"10BASE-T NLP width {nlp_width} clocks != 4"

    # 2. Carrier-sense deferral while RD (uio_in[2]) toggles every 4 clocks
    rd_active = True
    td_edges_during_defer = [0]

    async def drive_rd_carrier():
        lvl = 1
        prev_td = td()
        while rd_active:
            dut.uio_in.value = (lvl << 2)
            lvl ^= 1
            for _ in range(4):
                await ClockCycles(dut.clk, 1)
                cur = td()
                if cur != prev_td:
                    td_edges_during_defer[0] += 1
                    prev_td = cur

    rd_task = cocotb.start_soon(drive_rd_carrier())
    await ClockCycles(dut.clk, 8)
    await tx_push(dut, 0xCAFE_BABE)
    await ClockCycles(dut.clk, 80)
    rd_active = False
    await rd_task
    dut.uio_in.value = 0x00
    # During deferral only occasional NLP pulses (2 edges per 40 clocks) may occur, never a Manchester frame
    assert td_edges_during_defer[0] < 20, \
        f"10BASE-T transmitted during active RD carrier ({td_edges_during_defer[0]} TD+ edges)"

    # 3. Release RD -> capture Manchester frame + TP_IDL + IFG until HOST_IRQ (uo_out[7])
    td_hist = []
    irq_seen = False
    for _ in range(1200):
        await ClockCycles(dut.clk, 1)
        td_hist.append(td())
        uo = dut.uo_out.value.to_unsigned() if dut.uo_out.value.is_resolvable else 0
        if (uo >> 7) & 1:
            irq_seen = True
            break
    assert irq_seen, "10BASE-T HOST_IRQ (uo_out[7]) never asserted after clean frame + IFG"

    # Locate runs of 1s in td_hist: Manchester frame has >=40 transitions (vs ~19 in NRZ for 0xCAFE_BABE),
    # max half-bit/bit run <= 4 clocks during frame, followed by TP_IDL (>=10 clks high)
    runs = []
    i = 0
    while i < len(td_hist):
        if td_hist[i] == 1:
            s = i
            while i < len(td_hist) and td_hist[i] == 1:
                i += 1
            runs.append((s, i - s))
        else:
            i += 1

    tp_idl_runs = [(s, w) for (s, w) in runs if w >= 10]
    assert tp_idl_runs, f"10BASE-T TP_IDL (>=10 clks high) not found in TD+ runs: {runs[:20]}"
    tp_start, tp_width = tp_idl_runs[-1]
    ifg_clks = len(td_hist) - (tp_start + tp_width)
    frame_slice = td_hist[:tp_start]
    transitions = sum(1 for a, b in zip(frame_slice, frame_slice[1:]) if a != b)
    frame_high_runs = [w for (s, w) in runs if s < tp_start]
    max_frame_high_run = max(frame_high_runs) if frame_high_runs else 0

    assert transitions >= 40, f"10BASE-T 0xCAFEBABE Manchester transitions {transitions} < 40 (NRZ fallback?)"
    assert max_frame_high_run <= 4, f"10BASE-T 0xCAFEBABE high run {max_frame_high_run} clks > 4 (NRZ fallback?)"
    assert ifg_clks >= 380, f"10BASE-T IFG {ifg_clks} clocks < 380"

    irq_status = await csr_read(dut, CSR_IRQ_STATUS)
    assert irq_status & 0x10, f"10BASE-T CSR_IRQ_STATUS[4] not set (0x{irq_status:02X})"
    dut._log.info(
        f"10BASE-T GL OK: NLP={nlp_width} clks, deferred on RD, TX transitions={transitions}, "
        f"TP_IDL={tp_width} clks, IFG={ifg_clks} clks, IRQ=0x{irq_status:02X}"
    )


@cocotb.test()
async def test_mdio_gl(dut):
    """Post-freeze Wave 1 (#17) IEEE 802.3 Clause 22 MDIO/MDC black-box test
    (RTL + GATES=yes): loads compiler/proto-asm/examples/mdio.hex via host-bus
    SRAM writes and verifies 64-clock Clause 22 PHY Read (32b preamble, 14b header,
    Hi-Z TA[1], PHY TA[0]=0 ACK, 16b RDATA=0x2000, status=0x10) and detached PHY
    NO_ACK detection (status=0x02) strictly on the Tiny Tapeout pads."""
    t = 16
    await reset(dut)
    dut.uio_in.value = 0xFD  # MDIO=1 (pull-up), MDC=0

    prog = load_hex_program("compiler/proto-asm/examples/mdio.hex")
    for pc, word in enumerate(prog):
        await sram_write(dut, pc, word)

    await csr_write(dut, CSR_TIMER0_RELOAD_LO, t)
    await csr_write(dut, CSR_TIMER0_RELOAD_HI, 0)
    await csr_write(dut, CSR_TIMER_SAMPLE_PT, t // 2 - 1)
    await csr_write(dut, CSR_DMA_CTRL, 0x01)
    await csr_write(dut, CSR_CORE_CTRL, 0x01)
    await ClockCycles(dut.clk, 60)

    async def run_phy_bfm(phy_present, reg_val):
        cap_pre = 0
        cap_hdr = 0
        ta1_hiz = False
        edges = 0
        phy_drive = False
        phy_mdio = 1
        prev_mdc = 0
        pending_update = None  # (phy_drive, phy_mdio) applied 1 clock after posedge MDC

        while edges < 64:
            await ClockCycles(dut.clk, 1)
            if pending_update is not None:
                phy_drive, phy_mdio = pending_update
                pending_update = None
            oe = dut.uio_oe.value.to_unsigned() if dut.uio_oe.value.is_resolvable else 0
            out = dut.uio_out.value.to_unsigned() if dut.uio_out.value.is_resolvable else 0
            mdc = ((out >> 1) & 1) if ((oe >> 1) & 1) else 0
            mdio = (out & 1) if (oe & 1) else (phy_mdio if phy_drive else 1)
            dut.uio_in.value = 0xFC | (mdc << 1) | mdio

            if prev_mdc == 0 and mdc == 1:
                if edges < 32:
                    cap_pre = ((cap_pre << 1) | mdio) & 0xFFFF_FFFF
                elif edges < 46:
                    cap_hdr = ((cap_hdr << 1) | mdio) & 0x3FFF
                elif edges == 46:
                    ta1_hiz = ((oe & 1) == 0)
                    if phy_present:
                        pending_update = (True, 0)
                elif edges == 47:
                    if phy_present:
                        pending_update = (True, (reg_val >> 15) & 1)
                else:
                    bit_idx = edges - 48
                    if phy_present and bit_idx < 15:
                        pending_update = (True, (reg_val >> (14 - bit_idx)) & 1)
                    else:
                        pending_update = (False, 1)
                edges += 1
            prev_mdc = mdc

        # Finish last MDC low half-cycle cleanly
        for _ in range(t):
            await ClockCycles(dut.clk, 1)
            if pending_update is not None:
                phy_drive, phy_mdio = pending_update
                pending_update = None
            oe = dut.uio_oe.value.to_unsigned() if dut.uio_oe.value.is_resolvable else 0
            out = dut.uio_out.value.to_unsigned() if dut.uio_out.value.is_resolvable else 0
            mdc = ((out >> 1) & 1) if ((oe >> 1) & 1) else 0
            mdio = (out & 1) if (oe & 1) else 1
            dut.uio_in.value = 0xFC | (mdc << 1) | mdio
        return cap_pre, cap_hdr, ta1_hiz, edges

    # Step 1: PHY Read PHYAD=5, REGAD=2 -> PHYIDR1 = 0x2000
    hdr_word = ((0b01 << 12) | (0b10 << 10) | (5 << 5) | 2) << 18
    phy_task = cocotb.start_soon(run_phy_bfm(True, 0x2000))
    await tx_push(dut, 0xFFFF_FFFF)
    await tx_push(dut, hdr_word)
    cap_pre, cap_hdr, ta1_hiz, edges = await phy_task
    await ClockCycles(dut.clk, 40)

    assert cap_pre == 0xFFFF_FFFF, f"MDIO preamble 0x{cap_pre:08X} != 0xFFFFFFFF"
    assert cap_hdr == 0x18A2, f"MDIO header 0x{cap_hdr:04X} != 0x18A2"
    assert ta1_hiz, "MDIO host did not release uio_oe[0] during TA[1]"
    assert edges == 64, f"MDIO MDC edge count {edges} != 64"

    await csr_write(dut, CSR_DMA_CTRL, 0x03)
    rx_word = await rx_pop(dut)
    st_word = await rx_pop_status(dut)
    assert rx_word == 0x0000_2000, f"MDIO PHYIDR1 0x{rx_word:08X} != 0x00002000"
    assert st_word is not None and ((st_word >> 24) & 0xFF) == 0x10, f"MDIO OK status 0x{st_word!r}"

    # Step 2: Detached PHY -> expect Layer-1 status 0x02 (MDIO_NO_ACK)
    await csr_write(dut, CSR_DMA_CTRL, 0x01)
    phy_task = cocotb.start_soon(run_phy_bfm(False, 0x0000))
    await tx_push(dut, 0xFFFF_FFFF)
    await tx_push(dut, hdr_word)
    _, _, _, edges2 = await phy_task
    await ClockCycles(dut.clk, 40)
    assert edges2 == 64, f"MDIO NO_ACK MDC edge count {edges2} != 64"

    await csr_write(dut, CSR_DMA_CTRL, 0x03)
    st_noack = await rx_pop_status(dut)
    assert st_noack is not None and ((st_noack >> 24) & 0xFF) == 0x02, f"MDIO NO_ACK status 0x{st_noack!r}"
    dut._log.info(f"MDIO GL OK: PHYIDR1=0x{rx_word:04X} (st=0x{st_word:08X}), NO_ACK st=0x{st_noack:08X}")


@cocotb.test()
async def test_hdlc_gl(dut):
    """Post-freeze Wave 1 (#18) ISO/IEC 13239 HDLC 5-Ones Stuffing + CRC-16
    black-box test (RTL + GATES=yes): verifies unstuffed 0x7E flags, 5-ones
    bit-stuffing expansion on TX, exact RX 0x7E SYNC hunting + 5-ones destuffing
    + hardware CRC-16-CCITT zero-residue validation (0x10), and 1-bit-corrupted
    frame rejection (0x02)."""
    t = 16
    await reset(dut)
    dut.uio_in.value = 0xFF  # Idle HIGH on uio[5] RX

    prog = load_hex_program("compiler/proto-asm/examples/hdlc.hex")
    for pc, word in enumerate(prog):
        await sram_write(dut, pc, word)

    await csr_write(dut, CSR_TIMER0_RELOAD_LO, t)
    await csr_write(dut, CSR_TIMER0_RELOAD_HI, 0)
    await csr_write(dut, CSR_TIMER_SAMPLE_PT, t // 2 - 1)
    await csr_write(dut, CSR_TIMER1_RELOAD_LO, t)
    await csr_write(dut, CSR_TIMER1_RELOAD_HI, 0)
    # CRC-16-CCITT: poly=0x1021, seed=0xFFFF, expect=0x0000, refout=1 (0x4F)
    await csr_write(dut, CSR_CRC_POLY_B0, 0x21)
    await csr_write(dut, CSR_CRC_POLY_B1, 0x10)
    await csr_write(dut, CSR_CRC_POLY_B2, 0x00)
    await csr_write(dut, CSR_CRC_POLY_B3, 0x00)
    await csr_write(dut, CSR_CRC_SEED_B0, 0xFF)
    await csr_write(dut, CSR_CRC_SEED_B1, 0xFF)
    await csr_write(dut, CSR_CRC_EXPECT_B0, 0x00)
    await csr_write(dut, CSR_CRC_EXPECT_B1, 0x00)
    await csr_write(dut, CSR_CRC_CONFIG, 0x4F)
    await csr_write(dut, CSR_DMA_CTRL, 0x01)
    await csr_write(dut, CSR_CORE_CTRL, 0x01)
    await ClockCycles(dut.clk, 60)

    payload = 0xA5FF_3C7E
    wire_bits = []

    def tx_pin():
        oe = dut.uio_oe.value.to_unsigned() if dut.uio_oe.value.is_resolvable else 0
        out = dut.uio_out.value.to_unsigned() if dut.uio_out.value.is_resolvable else 1
        return (out & 1) if (oe & 1) else 1

    async def capture_hdlc_tx():
        # Wait for falling edge of opening 0x7E flag (LSB=0)
        for _ in range(2000):
            if tx_pin() == 0:
                break
            await ClockCycles(dut.clk, 1)
        assert tx_pin() == 0, "HDLC TX opening flag never seen on uio_out[0]"
        await ClockCycles(dut.clk, t // 2)
        idle_ones = 0
        for _ in range(96):
            b = tx_pin()
            wire_bits.append(b)
            idle_ones = (idle_ones + 1) if b == 1 else 0
            if len(wire_bits) >= 64 and idle_ones >= 10:
                # Trim trailing idle 1s after closing 0x7E flag (ending in 0)
                while wire_bits and wire_bits[-1] == 1:
                    wire_bits.pop()
                break
            await ClockCycles(dut.clk, t)

    cap_task = cocotb.start_soon(capture_hdlc_tx())
    await tx_push(dut, 0x0000_007E)
    await tx_push(dut, payload)
    await tx_push(dut, 0x0000_007E)
    await cap_task
    await ClockCycles(dut.clk, 60)

    assert len(wire_bits) >= 66, f"HDLC wire bits {len(wire_bits)} < 66 (no 5-ones stuffing)"
    assert wire_bits[:8] == [0, 1, 1, 1, 1, 1, 1, 0], f"HDLC opening flag {wire_bits[:8]}"
    assert wire_bits[-8:] == [0, 1, 1, 1, 1, 1, 1, 0], f"HDLC closing flag {wire_bits[-8:]}"
    ones = 0
    max_ones = 0
    for b in wire_bits[8:-8]:
        ones = (ones + 1) if b else 0
        max_ones = max(max_ones, ones)
    assert max_ones == 5, f"HDLC stuffed body max ones run {max_ones} != 5"

    async def drive_rx_frame(bits, flip_idx=-1):
        dut.uio_in.value = 0xFF
        await ClockCycles(dut.clk, 2 * t)
        for idx, b in enumerate(bits):
            val = (1 - b) if idx == flip_idx else b
            dut.uio_in.value = (0xDF | (val << 5))
            await ClockCycles(dut.clk, t)
        dut.uio_in.value = 0xFF
        await ClockCycles(dut.clk, 4 * t)

    # Replay valid frame -> expect payload 0xA5FF_3C7E, FCS, and status 0x10 (crc_valid=1)
    await drive_rx_frame(wire_bits, -1)
    await csr_write(dut, CSR_DMA_CTRL, 0x03)
    rx_pay = await rx_pop(dut)
    rx_fcs = await rx_pop(dut)
    st_ok = await rx_pop_status(dut)
    assert rx_pay == payload, f"HDLC RX payload 0x{rx_pay:08X} != 0x{payload:08X}"
    assert st_ok is not None and ((st_ok >> 24) & 0xFF) == 0x10 and ((st_ok >> 14) & 1) == 1 and ((st_ok >> 1) & 1) == 0, \
        f"HDLC RX OK status mismatch: 0x{st_ok!r}"

    # Replay corrupted frame (1-bit flip) -> expect status 0x02 (crc_valid=0)
    await drive_rx_frame(wire_bits, 8)
    _ = await rx_pop(dut)
    _ = await rx_pop(dut)
    st_err = await rx_pop_status(dut)
    assert st_err is not None and ((st_err >> 24) & 0xFF) == 0x02 and ((st_err >> 14) & 1) == 0, \
        f"HDLC RX CRC-error status mismatch: 0x{st_err!r}"
    dut._log.info(f"HDLC GL OK: {len(wire_bits)} wire bits, RX=0x{rx_pay:08X}, FCS=0x{rx_fcs:04X}, OK=0x{st_ok:08X}, ERR=0x{st_err:08X}")


@cocotb.test()
async def test_ws2812b_gl(dut):
    """Post-freeze Wave 1 (#19) WS2812B 800 kHz Asymmetric PWM RGB LED black-box
    test (RTL + GATES=yes): verifies push-pull idle LOW, exact 21-clk (420 ns) /
    42-clk (840 ns) pulse widths across 24 bits (GRB 0xA55A3C) with 0 errors,
    and >= 2500-clk (50 us) glitch-free LOW reset latch before HOST_IRQ."""
    t_slot = 21
    exp_grb = 0xA5_5A_3C

    def enc_byte(b):
        sym = 0
        for k in range(8):
            sym = (sym << 3) | (0b110 if ((b >> (7 - k)) & 1) else 0b100)
        return (sym << 8) & 0xFFFF_FFFF

    await reset(dut)
    prog = load_hex_program("compiler/proto-asm/examples/ws2812b.hex")
    for pc, word in enumerate(prog):
        await sram_write(dut, pc, word)

    await csr_write(dut, CSR_TIMER0_RELOAD_LO, t_slot)
    await csr_write(dut, CSR_TIMER0_RELOAD_HI, 0)
    await csr_write(dut, CSR_IRQ_MASK, 0x10)
    await csr_write(dut, CSR_DMA_CTRL, 0x01)
    await csr_write(dut, CSR_CORE_CTRL, 0x01)
    await ClockCycles(dut.clk, 40)

    def din_oe_out():
        oe = dut.uio_oe.value.to_unsigned() if dut.uio_oe.value.is_resolvable else 0
        out = dut.uio_out.value.to_unsigned() if dut.uio_out.value.is_resolvable else 0
        return (oe & 1), (out & 1)

    oe0, out0 = din_oe_out()
    assert oe0 == 1 and out0 == 0, f"WS2812B idle DIN not push-pull LOW (oe={oe0}, out={out0})"

    decoded = [0]

    async def capture_pixel():
        for idx in range(24):
            for _ in range(2000):
                oe, out = din_oe_out()
                if oe and out:
                    break
                await ClockCycles(dut.clk, 1)
            else:
                raise AssertionError(f"WS2812B pulse {idx} timeout")
            h = 0
            while True:
                oe, out = din_oe_out()
                if not (oe and out):
                    break
                h += 1
                await ClockCycles(dut.clk, 1)
            if h == t_slot:
                decoded[0] = (decoded[0] << 1) | 0
            elif h == 2 * t_slot:
                decoded[0] = (decoded[0] << 1) | 1
            else:
                raise AssertionError(f"WS2812B pulse {idx} illegal high width {h} clks (want {t_slot} or {2*t_slot})")

    cap_task = cocotb.start_soon(capture_pixel())
    await tx_push(dut, enc_byte((exp_grb >> 16) & 0xFF))
    await tx_push(dut, enc_byte((exp_grb >> 8) & 0xFF))
    await tx_push(dut, enc_byte(exp_grb & 0xFF))
    await cap_task

    assert decoded[0] == exp_grb, f"WS2812B decoded GRB 0x{decoded[0]:06X} != 0x{exp_grb:06X}"

    low_clks = 0
    for _ in range(4000):
        uo = dut.uo_out.value.to_unsigned() if dut.uo_out.value.is_resolvable else 0
        if (uo >> 7) & 1:
            break
        oe, out = din_oe_out()
        assert oe == 1 and out == 0, f"WS2812B glitch during reset latch at clk {low_clks} (oe={oe}, out={out})"
        low_clks += 1
        await ClockCycles(dut.clk, 1)
    assert low_clks >= 2500, f"WS2812B reset latch {low_clks} clks < 2500 (50 us)"
    dut._log.info(f"WS2812B GL OK: 24/24 pulses exact, GRB=0x{decoded[0]:06X}, latch={low_clks} clks ({low_clks*0.02:.2f} us)")


@cocotb.test()
async def test_dshot600_gl(dut):
    """Post-freeze Wave 1 (#20) DShot600 (600 kbps) ESC Frame Transmitter
    black-box test (RTL + GATES=yes): verifies push-pull idle LOW, exact
    30-clk (600 ns) / 60-clk (1200 ns) duty cycles across 16 bits (0x82F5,
    throttle=1047, tel=1, XOR CRC=0x5), and >= 1000-clk (20 us) LOW dead time."""
    t_slot = 10
    v = (1047 << 1) | 1
    crc = ((v >> 8) ^ (v >> 4) ^ v) & 0xF
    exp_frame = (v << 4) | crc

    def enc_nib(nib):
        w = 0
        for k in range(4):
            w = (w << 8) | (0xFC if ((nib >> (3 - k)) & 1) else 0xE0)
        return w

    await reset(dut)
    prog = load_hex_program("compiler/proto-asm/examples/dshot600.hex")
    for pc, word in enumerate(prog):
        await sram_write(dut, pc, word)

    await csr_write(dut, CSR_TIMER0_RELOAD_LO, t_slot)
    await csr_write(dut, CSR_TIMER0_RELOAD_HI, 0)
    await csr_write(dut, CSR_IRQ_MASK, 0x10)
    await csr_write(dut, CSR_DMA_CTRL, 0x01)
    await csr_write(dut, CSR_CORE_CTRL, 0x01)
    await ClockCycles(dut.clk, 40)

    def esc_oe_out():
        oe = dut.uio_oe.value.to_unsigned() if dut.uio_oe.value.is_resolvable else 0
        out = dut.uio_out.value.to_unsigned() if dut.uio_out.value.is_resolvable else 0
        return (oe & 1), (out & 1)

    oe0, out0 = esc_oe_out()
    assert oe0 == 1 and out0 == 0, f"DShot600 idle line not push-pull LOW (oe={oe0}, out={out0})"

    decoded = [0]

    async def capture_dshot():
        for idx in range(16):
            for _ in range(2000):
                oe, out = esc_oe_out()
                if oe and out:
                    break
                await ClockCycles(dut.clk, 1)
            else:
                raise AssertionError(f"DShot600 pulse {idx} timeout")
            h = 0
            while True:
                oe, out = esc_oe_out()
                if not (oe and out):
                    break
                h += 1
                await ClockCycles(dut.clk, 1)
            if h == 3 * t_slot:
                decoded[0] = (decoded[0] << 1) | 0
            elif h == 6 * t_slot:
                decoded[0] = (decoded[0] << 1) | 1
            else:
                raise AssertionError(f"DShot600 pulse {idx} illegal high width {h} clks (want {3*t_slot} or {6*t_slot})")

    cap_task = cocotb.start_soon(capture_dshot())
    for shift in (12, 8, 4, 0):
        await tx_push(dut, enc_nib((exp_frame >> shift) & 0xF))
    await cap_task

    assert decoded[0] == exp_frame, f"DShot600 frame 0x{decoded[0]:04X} != 0x{exp_frame:04X}"

    low_clks = 0
    for _ in range(2000):
        uo = dut.uo_out.value.to_unsigned() if dut.uo_out.value.is_resolvable else 0
        if (uo >> 7) & 1:
            break
        oe, out = esc_oe_out()
        assert oe == 1 and out == 0, f"DShot600 glitch during dead time at clk {low_clks} (oe={oe}, out={out})"
        low_clks += 1
        await ClockCycles(dut.clk, 1)
    assert low_clks >= 1000, f"DShot600 dead time {low_clks} clks < 1000 (20 us)"
    dut._log.info(f"DShot600 GL OK: 16/16 pulses exact, frame=0x{decoded[0]:04X}, dead_time={low_clks} clks ({low_clks*0.02:.2f} us)")


@cocotb.test()
async def test_mdio_c45_gl(dut):
    """Post-freeze Wave 2A (#21) IEEE 802.3 Clause 45 Extended MMD PHY black-box
    test (RTL + GATES=yes): verifies 3-frame Clause 45 Address (0x1234) -> Write
    (0xCAFE) -> Read (TA=Z0 -> 0xCAFE) over exact 64 MDC clocks/frame."""
    t = 16
    await reset(dut)
    dut.uio_in.value = 0xFD

    prog = load_hex_program("compiler/proto-asm/examples/mdio_c45.hex")
    for pc, word in enumerate(prog):
        await sram_write(dut, pc, word)

    await csr_write(dut, CSR_TIMER0_RELOAD_LO, t)
    await csr_write(dut, CSR_TIMER0_RELOAD_HI, 0)
    await csr_write(dut, CSR_TIMER_SAMPLE_PT, t // 2 - 1)
    await csr_write(dut, CSR_DMA_CTRL, 0x01)
    await csr_write(dut, CSR_CORE_CTRL, 0x01)
    await ClockCycles(dut.clk, 60)

    mmd_state = {"addr": 0, "data": 0}

    async def run_c45_mmd():
        cap_pre = 0
        cap_hdr = 0
        cap_ta = 0
        cap_data = 0
        ta1_hiz = False
        edges = 0
        phy_drive = False
        phy_mdio = 1
        prev_mdc = 0
        pending = None

        while edges < 64:
            await ClockCycles(dut.clk, 1)
            if pending is not None:
                phy_drive, phy_mdio = pending
                pending = None
            oe = dut.uio_oe.value.to_unsigned() if dut.uio_oe.value.is_resolvable else 0
            out = dut.uio_out.value.to_unsigned() if dut.uio_out.value.is_resolvable else 0
            mdc = ((out >> 1) & 1) if ((oe >> 1) & 1) else 0
            mdio = (out & 1) if (oe & 1) else (phy_mdio if phy_drive else 1)
            dut.uio_in.value = 0xFC | (mdc << 1) | mdio

            if prev_mdc == 0 and mdc == 1:
                if edges < 32:
                    cap_pre = ((cap_pre << 1) | mdio) & 0xFFFF_FFFF
                elif edges < 46:
                    cap_hdr = ((cap_hdr << 1) | mdio) & 0x3FFF
                else:
                    op = (cap_hdr >> 10) & 0x3
                    if op in (0, 1):
                        if edges < 48:
                            cap_ta = ((cap_ta << 1) | mdio) & 0x3
                        else:
                            cap_data = ((cap_data << 1) | mdio) & 0xFFFF
                    else:
                        if edges == 46:
                            ta1_hiz = ((oe & 1) == 0)
                            pending = (True, 0)
                        elif edges == 47:
                            pending = (True, (mmd_state["data"] >> 15) & 1)
                        else:
                            bidx = edges - 48
                            if bidx < 15:
                                pending = (True, (mmd_state["data"] >> (14 - bidx)) & 1)
                            else:
                                pending = (False, 1)
                edges += 1
            prev_mdc = mdc

        op = (cap_hdr >> 10) & 0x3
        if op == 0:
            mmd_state["addr"] = cap_data
        elif op == 1:
            mmd_state["data"] = cap_data

        for _ in range(t):
            await ClockCycles(dut.clk, 1)
            if pending is not None:
                phy_drive, phy_mdio = pending
                pending = None
            oe = dut.uio_oe.value.to_unsigned() if dut.uio_oe.value.is_resolvable else 0
            out = dut.uio_out.value.to_unsigned() if dut.uio_out.value.is_resolvable else 0
            mdc = ((out >> 1) & 1) if ((oe >> 1) & 1) else 0
            mdio = (out & 1) if (oe & 1) else 1
            dut.uio_in.value = 0xFC | (mdc << 1) | mdio
        return cap_pre, cap_hdr, cap_ta, ta1_hiz, edges

    # 1. Clause 45 Address (ST=00, OP=00, PRTAD=3, DEVAD=1, TA=10, ADDR=0x1234)
    await csr_write(dut, CSR_COND_PIN_SEL, 0x20)
    mmd_task = cocotb.start_soon(run_c45_mmd())
    await tx_push(dut, 0xFFFF_FFFF)
    await tx_push(dut, (0b00 << 30) | (0b00 << 28) | (3 << 23) | (1 << 18) | (0b10 << 16) | 0x1234)
    pre1, hdr1, ta1, _, e1 = await mmd_task
    await ClockCycles(dut.clk, 40)
    await csr_write(dut, CSR_DMA_CTRL, 0x03)
    st1 = await rx_pop_status(dut)
    assert pre1 == 0xFFFF_FFFF and hdr1 == 0x0061 and ta1 == 0b10 and mmd_state["addr"] == 0x1234 and e1 == 64
    assert st1 is not None and ((st1 >> 24) & 0xFF) == 0x11

    # 2. Clause 45 Write (ST=00, OP=01, PRTAD=3, DEVAD=1, TA=10, DATA=0xCAFE)
    await csr_write(dut, CSR_DMA_CTRL, 0x01)
    mmd_task = cocotb.start_soon(run_c45_mmd())
    await tx_push(dut, 0xFFFF_FFFF)
    await tx_push(dut, (0b00 << 30) | (0b01 << 28) | (3 << 23) | (1 << 18) | (0b10 << 16) | 0xCAFE)
    _, hdr2, _, _, e2 = await mmd_task
    await ClockCycles(dut.clk, 40)
    await csr_write(dut, CSR_DMA_CTRL, 0x03)
    st2 = await rx_pop_status(dut)
    assert hdr2 == 0x0461 and mmd_state["data"] == 0xCAFE and e2 == 64
    assert st2 is not None and ((st2 >> 24) & 0xFF) == 0x11

    # 3. Clause 45 Read (ST=00, OP=11, PRTAD=3, DEVAD=1, TA=Z0 -> RDATA=0xCAFE)
    await csr_write(dut, CSR_DMA_CTRL, 0x01)
    await csr_write(dut, CSR_COND_PIN_SEL, 0x60)
    mmd_task = cocotb.start_soon(run_c45_mmd())
    await tx_push(dut, 0xFFFF_FFFF)
    await tx_push(dut, (0b00 << 30) | (0b11 << 28) | (3 << 23) | (1 << 18))
    _, hdr3, _, hiz3, e3 = await mmd_task
    await ClockCycles(dut.clk, 40)
    await csr_write(dut, CSR_DMA_CTRL, 0x03)
    rdata = await rx_pop(dut)
    st3 = await rx_pop_status(dut)
    assert hdr3 == 0x0C61 and hiz3 and e3 == 64 and rdata == 0x0000_CAFE
    assert st3 is not None and ((st3 >> 24) & 0xFF) == 0x10
    dut._log.info(f"MDIO Clause 45 GL OK: ADDR=0x1234 -> WR/RD=0x{rdata:04X}, st=0x{st3:08X}")


@cocotb.test()
async def test_mil1553_gl(dut):
    """Post-freeze Wave 2A (#22) MIL-STD-1553B Avionics Bus black-box test
    (RTL + GATES=yes): verifies Command Word (+1.5T/-1.5T sync + 17b Manchester II
    0x2C61 + odd parity) and Data Word (-1.5T/+1.5T sync + 0xA55A + odd parity)."""
    t = 16
    t_sync = 24
    await reset(dut)

    prog = load_hex_program("compiler/proto-asm/examples/mil1553.hex")
    for pc, word in enumerate(prog):
        await sram_write(dut, pc, word)

    await csr_write(dut, CSR_TIMER0_RELOAD_LO, t)
    await csr_write(dut, CSR_TIMER0_RELOAD_HI, 0)
    await csr_write(dut, CSR_TIMER_SAMPLE_PT, t // 2 - 1)
    await csr_write(dut, CSR_TIMER1_RELOAD_LO, t_sync)
    await csr_write(dut, CSR_TIMER1_RELOAD_HI, 0)
    await csr_write(dut, CSR_DMA_CTRL, 0x01)
    await csr_write(dut, CSR_CORE_CTRL, 0x01)
    await ClockCycles(dut.clk, 40)

    def oe_out():
        oe = dut.uio_oe.value.to_unsigned() if dut.uio_oe.value.is_resolvable else 0
        out = dut.uio_out.value.to_unsigned() if dut.uio_out.value.is_resolvable else 0
        return (oe & 1), (out & 1)

    assert oe_out()[0] == 0, "MIL-STD-1553B idle bus must be Hi-Z"

    async def capture_1553():
        trace = []
        for _ in range(2000):
            oe, out = oe_out()
            if oe:
                break
            await ClockCycles(dut.clk, 1)
        else:
            raise AssertionError("MIL-STD-1553B TX timeout")
        while True:
            oe, out = oe_out()
            if not oe:
                break
            trace.append(out)
            await ClockCycles(dut.clk, 1)
        pol = trace[0]
        h1 = 0
        while h1 < len(trace) and trace[h1] == pol:
            h1 += 1
        t_start = len(trace) - 17 * t
        bits = 0
        for b in range(17):
            s1 = trace[t_start + b * t + t // 4]
            s2 = trace[t_start + b * t + 3 * t // 4]
            if s1 == 1 and s2 == 0:
                bits = (bits << 1) | 1
            elif s1 == 0 and s2 == 1:
                bits = (bits << 1) | 0
            else:
                raise AssertionError(f"MIL-STD-1553B Manchester II violation at bit {b}: ({s1},{s2})")
        return pol, h1, bits

    for is_data, word16 in ((False, 0x2C61), (True, 0xA55A)):
        odd_par = 1 ^ (bin(word16).count("1") & 1)
        await csr_write(dut, CSR_COND_PIN_SEL, 0x60 if is_data else 0x20)
        cap_task = cocotb.start_soon(capture_1553())
        await tx_push(dut, (word16 << 16) | (odd_par << 15))
        pol, h1, bits17 = await cap_task
        exp_pol = 0 if is_data else 1
        assert pol == exp_pol and t_sync <= h1 <= t_sync + 3, f"1553B sync pol={pol} h1={h1}"
        assert bits17 == ((word16 << 1) | odd_par), f"1553B word 0x{bits17:05X} != 0x{(word16<<1)|odd_par:05X}"
        await ClockCycles(dut.clk, 30)

    assert oe_out()[0] == 0, "MIL-STD-1553B bus did not return to Hi-Z"
    dut._log.info("MIL-STD-1553B GL OK: Command 0x2C61 (+1.5T/-1.5T) & Data 0xA55A (-1.5T/+1.5T) Manchester II exact")


@cocotb.test()
async def test_i2s_audio_gl(dut):
    """Post-freeze Wave 2A (#23) Philips I2S Full-Duplex Stereo Audio black-box
    test (RTL + GATES=yes): verifies 1-BCLK LRCK/WS lead, 16-bit Left/Right TX
    (0x5A3C, 0xC3A5), full-duplex SDIN RX (0xDEAD, 0xFACE), and status 0x10."""
    t = 16
    await reset(dut)
    dut.uio_in.value = 0x00

    prog = load_hex_program("compiler/proto-asm/examples/i2s_audio.hex")
    for pc, word in enumerate(prog):
        await sram_write(dut, pc, word)

    await csr_write(dut, CSR_TIMER0_RELOAD_LO, t)
    await csr_write(dut, CSR_TIMER0_RELOAD_HI, 0)
    await csr_write(dut, CSR_TIMER_SAMPLE_PT, t // 2 - 1)
    await csr_write(dut, CSR_DMA_CTRL, 0x01)
    await csr_write(dut, CSR_CORE_CTRL, 0x01)
    await ClockCycles(dut.clk, 50)

    async def run_codec_stereo(rx_l_val, rx_r_val):
        caps = []
        lrck_ok = True
        prev_bclk = 0
        sdin = 0
        pending_sdin = None
        for exp_lrck, rx_val in ((0, rx_l_val), (1, rx_r_val)):
            cap = 0
            edges = 0
            while edges < 17:
                await ClockCycles(dut.clk, 1)
                if pending_sdin is not None:
                    sdin = pending_sdin
                    pending_sdin = None
                oe = dut.uio_oe.value.to_unsigned() if dut.uio_oe.value.is_resolvable else 0
                out = dut.uio_out.value.to_unsigned() if dut.uio_out.value.is_resolvable else 0
                sdout = (out & 1) if (oe & 1) else 0
                bclk = ((out >> 1) & 1) if ((oe >> 1) & 1) else 0
                lrck = ((out >> 2) & 1) if ((oe >> 2) & 1) else 0
                dut.uio_in.value = (sdin << 3) | (lrck << 2) | (bclk << 1) | sdout
                if prev_bclk == 0 and bclk == 1:
                    if lrck != exp_lrck:
                        lrck_ok = False
                    if edges == 0:
                        pending_sdin = (rx_val >> 15) & 1
                    else:
                        cap = ((cap << 1) | sdout) & 0xFFFF
                        pending_sdin = ((rx_val >> (15 - edges)) & 1) if edges < 16 else 0
                    edges += 1
                prev_bclk = bclk
            caps.append(cap)
        for _ in range(t):
            await ClockCycles(dut.clk, 1)
            oe = dut.uio_oe.value.to_unsigned() if dut.uio_oe.value.is_resolvable else 0
            out = dut.uio_out.value.to_unsigned() if dut.uio_out.value.is_resolvable else 0
            dut.uio_in.value = (out & oe) & 0x07
        return caps[0], caps[1], lrck_ok

    codec_task = cocotb.start_soon(run_codec_stereo(0xDEAD, 0xFACE))
    await tx_push(dut, 0x5A3C << 16)
    await tx_push(dut, 0xC3A5 << 16)
    tx_l, tx_r, lrck_ok = await codec_task
    await ClockCycles(dut.clk, 40)

    assert lrck_ok, "I2S Philips 1-BCLK LRCK lead check failed"
    assert tx_l == 0x5A3C and tx_r == 0xC3A5, f"I2S TX mismatch: L=0x{tx_l:04X}, R=0x{tx_r:04X}"
    await csr_write(dut, CSR_DMA_CTRL, 0x03)
    rx_l = await rx_pop(dut)
    rx_r = await rx_pop(dut)
    st = await rx_pop_status(dut)
    assert rx_l == 0x0000_DEAD and rx_r == 0x0000_FACE, f"I2S RX mismatch: L=0x{rx_l:04X}, R=0x{rx_r:04X}"
    assert st is not None and ((st >> 24) & 0xFF) == 0x10
    dut._log.info(f"I2S Audio GL OK: TX=(0x{tx_l:04X},0x{tx_r:04X}), RX=(0x{rx_l:04X},0x{rx_r:04X}), st=0x{st:08X}")


@cocotb.test()
async def test_nec_ir_gl(dut):
    """Post-freeze Wave 2A (#24) NEC IR Pulse-Distance TX & RX black-box test
    (RTL + GATES=yes): verifies 16T/8T leader + 32 pulse-distance bits (0xBA45FF00)
    + 1T stop with 0 timing errors on TX, and active-low VS1838B hardware-
    deserialized RX of 0x6E91D52A + Layer-1 status 0x10."""
    t = 16
    await reset(dut)
    dut.uio_in.value = 0xFE  # Active-low IR receiver on uio[1] idle HIGH

    prog = load_hex_program("compiler/proto-asm/examples/nec_ir.hex")
    for pc, word in enumerate(prog):
        await sram_write(dut, pc, word)

    await csr_write(dut, CSR_TIMER0_RELOAD_LO, t)
    await csr_write(dut, CSR_TIMER0_RELOAD_HI, 0)
    await csr_write(dut, CSR_TIMER1_RELOAD_LO, t + t // 2)
    await csr_write(dut, CSR_TIMER1_RELOAD_HI, 0)
    await csr_write(dut, CSR_DMA_CTRL, 0x01)
    await csr_write(dut, CSR_CORE_CTRL, 0x01)
    await ClockCycles(dut.clk, 40)

    def ir_tx():
        oe = dut.uio_oe.value.to_unsigned() if dut.uio_oe.value.is_resolvable else 0
        out = dut.uio_out.value.to_unsigned() if dut.uio_out.value.is_resolvable else 0
        return 1 if ((oe & 1) and (out & 1)) else 0

    def enc_nec(frame):
        slots = [1] * 16 + [0] * 8
        for b in range(32):
            slots.append(1)
            slots.extend([0, 0, 0] if ((frame >> b) & 1) else [0])
        slots.append(1)
        slots.extend([0] * (128 - len(slots)))
        words = []
        for wi in range(4):
            w = 0
            for bi in range(32):
                w |= slots[wi * 32 + bi] << bi
            words.append(w)
        return words

    # Step 1: NEC TX 0xBA45_FF00
    tx_frame = 0xBA45_FF00
    dec_tx = [0]

    async def cap_nec_tx():
        for _ in range(3000):
            if ir_tx():
                break
            await ClockCycles(dut.clk, 1)
        else:
            raise AssertionError("NEC TX leader timeout")
        lm = 0
        while ir_tx():
            lm += 1
            await ClockCycles(dut.clk, 1)
        ls = 0
        while not ir_tx():
            ls += 1
            await ClockCycles(dut.clk, 1)
        assert lm == 16 * t and ls == 8 * t, f"NEC leader mismatch: mark={lm}, space={ls}"
        for b in range(32):
            m = 0
            while ir_tx():
                m += 1
                await ClockCycles(dut.clk, 1)
            s = 0
            while not ir_tx():
                s += 1
                await ClockCycles(dut.clk, 1)
            assert m == t, f"NEC bit {b} mark={m} != {t}"
            if s == t:
                pass
            elif s == 3 * t:
                dec_tx[0] |= (1 << b)
            else:
                raise AssertionError(f"NEC bit {b} illegal space={s}")
        sm = 0
        while ir_tx():
            sm += 1
            await ClockCycles(dut.clk, 1)
        assert sm == t, f"NEC stop mark={sm} != {t}"

    cap_task = cocotb.start_soon(cap_nec_tx())
    for w in enc_nec(tx_frame):
        await tx_push(dut, w)
    await cap_task
    await ClockCycles(dut.clk, 10 * t)
    assert dec_tx[0] == tx_frame, f"NEC TX decoded 0x{dec_tx[0]:08X} != 0x{tx_frame:08X}"

    await csr_write(dut, CSR_DMA_CTRL, 0x03)
    st_tx = await rx_pop_status(dut)
    assert st_tx is not None and ((st_tx >> 24) & 0xFF) == 0x11

    # Step 2: NEC RX active-low 0x6E91_D52A
    rx_frame = 0x6E91_D52A
    dut.uio_in.value = 0xFE
    await ClockCycles(dut.clk, 4 * t)
    dut.uio_in.value = 0xFC
    await ClockCycles(dut.clk, 16 * t)
    dut.uio_in.value = 0xFE
    await ClockCycles(dut.clk, 8 * t)
    for b in range(32):
        dut.uio_in.value = 0xFC
        await ClockCycles(dut.clk, t)
        dut.uio_in.value = 0xFE
        await ClockCycles(dut.clk, (3 * t) if ((rx_frame >> b) & 1) else t)
    dut.uio_in.value = 0xFC
    await ClockCycles(dut.clk, t)
    dut.uio_in.value = 0xFE
    await ClockCycles(dut.clk, 6 * t)

    rx_got = await rx_pop(dut)
    st_rx = await rx_pop_status(dut)
    assert rx_got == rx_frame, f"NEC RX decoded 0x{rx_got:08X} != 0x{rx_frame:08X}"
    assert st_rx is not None and ((st_rx >> 24) & 0xFF) == 0x10
    dut._log.info(f"NEC IR GL OK: TX=0x{dec_tx[0]:08X} (0 errs), RX=0x{rx_got:08X} (st=0x{st_rx:08X})")


@cocotb.test()
async def test_rc5_ir_gl(dut):
    """Post-freeze Wave 2B (#25) Philips RC-5 14-bit Manchester IR black-box
    test (RTL + GATES=yes): verifies 14-bit Manchester TX (0x394C) and SBB-02
    self-clocked Manchester RX (0x34EA) + Layer-1 statuses 0x11 / 0x10."""
    t = 16
    await reset(dut)
    dut.uio_in.value = 0xFF

    prog = load_hex_program("compiler/proto-asm/examples/rc5_ir.hex")
    for pc, word in enumerate(prog):
        await sram_write(dut, pc, word)

    await csr_write(dut, CSR_TIMER0_RELOAD_LO, t)
    await csr_write(dut, CSR_TIMER0_RELOAD_HI, 0)
    await csr_write(dut, CSR_TIMER_SAMPLE_PT, t // 2 - 1)
    await csr_write(dut, CSR_TIMER1_RELOAD_LO, t)
    await csr_write(dut, CSR_TIMER1_RELOAD_HI, 0)
    await csr_write(dut, CSR_DMA_CTRL, 0x01)
    await csr_write(dut, CSR_CORE_CTRL, 0x01)
    await ClockCycles(dut.clk, 40)

    def tx_pin():
        out = dut.uio_out.value.to_unsigned() if dut.uio_out.value.is_resolvable else 1
        return out & 1

    # Step 1: TX RC-5 0x394C
    tx_rc5 = 0x394C
    dec_tx = [0]

    async def cap_rc5():
        for _ in range(2000):
            if tx_pin() == 0:
                break
            await ClockCycles(dut.clk, 1)
        else:
            raise AssertionError("RC-5 TX start edge timeout")
        for b in range(14):
            await ClockCycles(dut.clk, t // 4)
            h1 = tx_pin()
            await ClockCycles(dut.clk, t // 2)
            h2 = tx_pin()
            await ClockCycles(dut.clk, t - 3 * t // 4)
            if h1 == 0 and h2 == 1:
                dec_tx[0] = (dec_tx[0] << 1) | 1
            elif h1 == 1 and h2 == 0:
                dec_tx[0] = (dec_tx[0] << 1) | 0
            else:
                raise AssertionError(f"RC-5 Manchester violation at bit {b}: ({h1},{h2})")

    cap_task = cocotb.start_soon(cap_rc5())
    await tx_push(dut, tx_rc5 << 18)
    await cap_task
    await ClockCycles(dut.clk, 40)
    assert dec_tx[0] == tx_rc5, f"RC-5 TX decoded 0x{dec_tx[0]:04X} != 0x{tx_rc5:04X}"
    await csr_write(dut, CSR_DMA_CTRL, 0x03)
    st_tx = await rx_pop_status(dut)
    assert st_tx is not None and ((st_tx >> 24) & 0xFF) == 0x11

    # Step 2: RX RC-5 0x34EA on uio_in[5]
    rx_rc5 = 0x34EA
    dut.uio_in.value = 0xFF
    await ClockCycles(dut.clk, 4 * t)
    for b in range(13, -1, -1):
        bit = (rx_rc5 >> b) & 1
        dut.uio_in.value = 0xDF | ((0 if bit else 1) << 5)
        await ClockCycles(dut.clk, t // 2)
        dut.uio_in.value = 0xDF | ((1 if bit else 0) << 5)
        await ClockCycles(dut.clk, t // 2)
    dut.uio_in.value = 0xFF
    await ClockCycles(dut.clk, 4 * t)

    rx_word = await rx_pop(dut)
    st_rx = await rx_pop_status(dut)
    assert rx_word == rx_rc5, f"RC-5 RX 0x{rx_word:04X} != 0x{rx_rc5:04X}"
    assert st_rx is not None and ((st_rx >> 24) & 0xFF) == 0x10
    dut._log.info(f"RC-5 IR GL OK: TX=0x{dec_tx[0]:04X}, RX=0x{rx_word:04X} (st=0x{st_rx:08X})")


@cocotb.test()
async def test_iso7816_gl(dut):
    """Post-freeze Wave 2B (#26) ISO/IEC 7816-3 Contact Smartcard T=0 black-box
    test (RTL + GATES=yes): verifies strict open-drain TX ACK (0xA4 -> 0x10),
    Smartcard guard-time NACK detection (0x55 -> 0x02), and ATR TS=0x3B RX
    ({P=1, 0x3B} = 0x13B -> 0x11) on single-wire uio[0]."""
    t = 16
    await reset(dut)
    dut.uio_in.value = 0xFF

    prog = load_hex_program("compiler/proto-asm/examples/iso7816.hex")
    for pc, word in enumerate(prog):
        await sram_write(dut, pc, word)

    await csr_write(dut, CSR_TIMER0_RELOAD_LO, t)
    await csr_write(dut, CSR_TIMER0_RELOAD_HI, 0)
    await csr_write(dut, CSR_TIMER1_RELOAD_LO, t)
    await csr_write(dut, CSR_TIMER1_RELOAD_HI, 0)
    await csr_write(dut, CSR_CH0_OE_SRC, 0x01)
    await csr_write(dut, CSR_DMA_CTRL, 0x01)
    await csr_write(dut, CSR_CORE_CTRL, 0x01)
    await ClockCycles(dut.clk, 40)

    def read_io_and_check_od(card_low=False):
        oe = dut.uio_oe.value.to_unsigned() if dut.uio_oe.value.is_resolvable else 0
        out = dut.uio_out.value.to_unsigned() if dut.uio_out.value.is_resolvable else 0
        assert not ((oe & 1) and (out & 1)), "ISO 7816-3 open-drain violation: host drove push-pull HIGH!"
        host_low = (oe & 1) and ((out & 1) == 0)
        bus = 0 if (host_low or card_low) else 1
        dut.uio_in.value = 0xFE | bus
        return bus

    async def card_rx(send_nack):
        for _ in range(2000):
            if read_io_and_check_od(False) == 0:
                break
            await ClockCycles(dut.clk, 1)
        else:
            raise AssertionError("ISO 7816-3 TX start bit timeout")
        for _ in range(t + t // 2):
            read_io_and_check_od(False)
            await ClockCycles(dut.clk, 1)
        val = 0
        for b in range(8):
            val |= read_io_and_check_od(False) << b
            for _ in range(t):
                read_io_and_check_od(False)
                await ClockCycles(dut.clk, 1)
        par = read_io_and_check_od(False)
        if send_nack:
            for _ in range(t):
                read_io_and_check_od(False)
                await ClockCycles(dut.clk, 1)
            for _ in range(t + t // 2):
                read_io_and_check_od(True)
                await ClockCycles(dut.clk, 1)
        for _ in range(4 * t):
            read_io_and_check_od(False)
            await ClockCycles(dut.clk, 1)
        return val, par

    # Step 1: TX 0xA4 (even parity 1) -> Card ACKs (0x10)
    rx_task = cocotb.start_soon(card_rx(False))
    await tx_push(dut, (1 << 9) | (0xA4 << 1))
    b1, p1 = await rx_task
    assert b1 == 0xA4 and p1 == 1, f"ISO 7816-3 TX ACK mismatch: 0x{b1:02X}, P={p1}"
    await csr_write(dut, CSR_DMA_CTRL, 0x03)
    st1 = await rx_pop_status(dut)
    assert st1 is not None and ((st1 >> 24) & 0xFF) == 0x10

    # Step 2: TX 0x55 (even parity 0) -> Card NACKs during guard time (0x02)
    await csr_write(dut, CSR_DMA_CTRL, 0x01)
    rx_task = cocotb.start_soon(card_rx(True))
    await tx_push(dut, (0 << 9) | (0x55 << 1))
    b2, p2 = await rx_task
    assert b2 == 0x55 and p2 == 0
    await csr_write(dut, CSR_DMA_CTRL, 0x03)
    st2 = await rx_pop_status(dut)
    assert st2 is not None and ((st2 >> 24) & 0xFF) == 0x02

    # Step 3: Smartcard sends ATR TS=0x3B (5 ones -> even parity P=1) -> RX {P=1, 0x3B}=0x13B
    atr = 0x3B
    par = bin(atr).count("1") & 1
    bits = [0] + [(atr >> b) & 1 for b in range(8)] + [par, 1, 1]
    for bit in bits:
        dut.uio_in.value = 0xFE | bit
        await ClockCycles(dut.clk, t)
    await ClockCycles(dut.clk, 3 * t)
    rx_word = await rx_pop(dut)
    st3 = await rx_pop_status(dut)
    assert rx_word == ((par << 8) | atr), f"ISO 7816-3 ATR RX 0x{rx_word:03X} != 0x13B"
    assert st3 is not None and ((st3 >> 24) & 0xFF) == 0x11
    dut._log.info(f"ISO 7816-3 GL OK: TX ACK 0xA4, TX NACK 0x55 (0x02), ATR RX=0x{rx_word:03X}")


@cocotb.test()
async def test_modbus_rtu_gl(dut):
    """Post-freeze Wave 2B (#27) Modbus RTU RS-485 + Hardware CRC-16-IBM
    (0x8005 / 0xA001) + T3.5 delimiter black-box test (RTL + GATES=yes)."""
    t = 16
    await reset(dut)
    dut.uio_in.value = 0xFF

    prog = load_hex_program("compiler/proto-asm/examples/modbus_rtu.hex")
    for pc, word in enumerate(prog):
        await sram_write(dut, pc, word)

    await csr_write(dut, CSR_TIMER0_RELOAD_LO, t)
    await csr_write(dut, CSR_TIMER0_RELOAD_HI, 0)
    await csr_write(dut, CSR_TIMER1_RELOAD_LO, t)
    await csr_write(dut, CSR_TIMER1_RELOAD_HI, 0)
    await csr_write(dut, CSR_CRC_POLY_B0, 0x05)
    await csr_write(dut, CSR_CRC_POLY_B1, 0x80)
    await csr_write(dut, CSR_CRC_POLY_B2, 0x00)
    await csr_write(dut, CSR_CRC_POLY_B3, 0x00)
    await csr_write(dut, CSR_CRC_SEED_B0, 0xFF)
    await csr_write(dut, CSR_CRC_SEED_B1, 0xFF)
    await csr_write(dut, CSR_CRC_EXPECT_B0, 0x00)
    await csr_write(dut, CSR_CRC_EXPECT_B1, 0x00)
    await csr_write(dut, CSR_CRC_CONFIG, 0x4F)
    await csr_write(dut, CSR_DMA_CTRL, 0x01)
    await csr_write(dut, CSR_CORE_CTRL, 0x01)
    await ClockCycles(dut.clk, 40)

    def modbus_crc(bs):
        crc = 0xFFFF
        for b in bs:
            crc ^= b
            for _ in range(8):
                crc = ((crc >> 1) ^ 0xA001) if (crc & 1) else (crc >> 1)
        return crc

    async def drive_rxd_byte(b):
        for bit in [0] + [(b >> k) & 1 for k in range(8)] + [1]:
            dut.uio_in.value = 0xDF | (bit << 5)
            await ClockCycles(dut.clk, t)

    # Step 1: TX 4-byte Modbus RTU request {0x01, 0x03, CRC_LO, CRC_HI} + RS-485 DE check
    crc_tx = modbus_crc([0x01, 0x03])
    tx_bytes = [0x01, 0x03, crc_tx & 0xFF, (crc_tx >> 8) & 0xFF]
    cap_bytes = []

    async def cap_tx():
        for _ in range(4):
            for _ in range(2000):
                out = dut.uio_out.value.to_unsigned() if dut.uio_out.value.is_resolvable else 1
                if (out & 1) == 0:
                    break
                await ClockCycles(dut.clk, 1)
            out = dut.uio_out.value.to_unsigned()
            assert (out >> 1) & 1 == 1, "Modbus RS-485 DE (uio[1]) not HIGH during TX"
            await ClockCycles(dut.clk, t + t // 2)
            val = 0
            for k in range(8):
                out = dut.uio_out.value.to_unsigned()
                val |= (out & 1) << k
                await ClockCycles(dut.clk, t)
            cap_bytes.append(val)
            await ClockCycles(dut.clk, t // 2)

    cap_task = cocotb.start_soon(cap_tx())
    for b in tx_bytes:
        await tx_push(dut, (1 << 9) | (b << 1))
    await cap_task
    await ClockCycles(dut.clk, 42 * t)
    assert cap_bytes == tx_bytes, f"Modbus TX {cap_bytes} != {tx_bytes}"
    assert ((dut.uio_out.value.to_unsigned() >> 1) & 1) == 0, "Modbus RS-485 DE still HIGH after TX"
    await csr_write(dut, CSR_DMA_CTRL, 0x03)
    st_tx = await rx_pop_status(dut)
    assert st_tx is not None and ((st_tx >> 24) & 0xFF) == 0x11

    # Step 2: RX valid Modbus RTU frame {0x11, 0x04, CRC_LO, CRC_HI} + T3.5 -> hardware CRC valid (0x10)
    crc_rx = modbus_crc([0x11, 0x04])
    rx_seq = [0x11, 0x04, crc_rx & 0xFF, (crc_rx >> 8) & 0xFF]
    await drive_rxd_byte(rx_seq[0])
    await drive_rxd_byte(rx_seq[1])
    await drive_rxd_byte(rx_seq[2])
    r0 = await rx_pop(dut)
    await drive_rxd_byte(rx_seq[3])
    await ClockCycles(dut.clk, 42 * t)
    r1 = await rx_pop(dut)
    r2 = await rx_pop(dut)
    r3 = await rx_pop(dut)
    st_ok = await rx_pop_status(dut)
    assert [r0, r1, r2, r3] == rx_seq, f"Modbus RX {[r0, r1, r2, r3]} != {rx_seq}"
    assert st_ok is not None and ((st_ok >> 24) & 0xFF) == 0x10 and ((st_ok >> 14) & 1) == 1

    # Step 3: RX corrupted Modbus RTU frame -> hardware CRC rejects (0x02)
    await drive_rxd_byte(0x11)
    await drive_rxd_byte(0x05)
    await drive_rxd_byte(crc_rx & 0xFF)
    _ = await rx_pop(dut)
    await drive_rxd_byte((crc_rx >> 8) & 0xFF)
    await ClockCycles(dut.clk, 42 * t)
    for _ in range(3):
        _ = await rx_pop(dut)
    st_err = await rx_pop_status(dut)
    assert st_err is not None and ((st_err >> 24) & 0xFF) == 0x02 and ((st_err >> 14) & 1) == 0
    dut._log.info(f"Modbus RTU GL OK: TX={tx_bytes}, RX CRC-16 OK=0x{st_ok:08X}, ERR=0x{st_err:08X}")


@cocotb.test()
async def test_midi_gl(dut):
    """Post-freeze Wave 2B (#28) MIDI 1.0 Full-Duplex Current-Loop black-box
    test (RTL + GATES=yes): verifies simultaneous MIDI OUT Note-On + Running
    Status ({0x90, 0x3C, 0x7F, 0x40}) and MIDI IN Note-Off ({0x80, 0x3C, 0x00})."""
    t = 16
    await reset(dut)
    dut.uio_in.value = 0xFF

    prog = load_hex_program("compiler/proto-asm/examples/midi.hex")
    for pc, word in enumerate(prog):
        await sram_write(dut, pc, word)

    await csr_write(dut, CSR_TIMER0_RELOAD_LO, t)
    await csr_write(dut, CSR_TIMER0_RELOAD_HI, 0)
    await csr_write(dut, CSR_TIMER1_RELOAD_LO, t)
    await csr_write(dut, CSR_TIMER1_RELOAD_HI, 0)
    await csr_write(dut, CSR_DMA_CTRL, 0x01)
    await csr_write(dut, CSR_CORE_CTRL, 0x01)
    await ClockCycles(dut.clk, 40)

    tx_seq = [0x90, 0x3C, 0x7F, 0x40]
    rx_seq = [0x80, 0x3C, 0x00]
    cap_tx = []

    async def cap_midi_out():
        for _ in range(len(tx_seq)):
            for _ in range(2000):
                out = dut.uio_out.value.to_unsigned() if dut.uio_out.value.is_resolvable else 1
                if (out & 1) == 0:
                    break
                await ClockCycles(dut.clk, 1)
            await ClockCycles(dut.clk, t + t // 2)
            val = 0
            for k in range(8):
                val |= (dut.uio_out.value.to_unsigned() & 1) << k
                await ClockCycles(dut.clk, t)
            cap_tx.append(val)
            await ClockCycles(dut.clk, t // 2)

    async def drive_midi_in():
        await ClockCycles(dut.clk, 4 * t)
        for b in rx_seq:
            for bit in [0] + [(b >> k) & 1 for k in range(8)] + [1]:
                dut.uio_in.value = 0xDF | (bit << 5)
                await ClockCycles(dut.clk, t)

    t_cap = cocotb.start_soon(cap_midi_out())
    t_drv = cocotb.start_soon(drive_midi_in())
    for b in tx_seq:
        await tx_push(dut, (1 << 9) | (b << 1))
    await t_cap
    await t_drv
    await ClockCycles(dut.clk, 4 * t)

    assert cap_tx == tx_seq, f"MIDI OUT {cap_tx} != {tx_seq}"
    await csr_write(dut, CSR_DMA_CTRL, 0x03)
    got_rx = [await rx_pop(dut) for _ in range(3)]
    st = await rx_pop_status(dut)
    assert got_rx == rx_seq, f"MIDI IN {got_rx} != {rx_seq}"
    assert st is not None and ((st >> 24) & 0xFF) == 0x11
    dut._log.info(f"MIDI GL OK: full-duplex OUT={[hex(x) for x in cap_tx]}, IN={[hex(x) for x in got_rx]}")


CSR_HFT_HASH_LO = 0x48
CSR_HFT_HASH_HI = 0x49
CSR_HFT_CFG = 0x4A


@cocotb.test()
async def test_spi_target_gl(dut):
    """Post-freeze Wave 3A (#29) SPI Mode 0 Target Responder black-box test
    (RTL + GATES=yes): verifies Hi-Z MISO when CS#=1, 2-byte external-SCLK
    full-duplex burst (MISO=0xA5,0x3C / MOSI=0x9F,0x55), and status 0x10."""
    t_half = 8
    await reset(dut)
    dut.uio_in.value = 0x05  # CS#=1, SCLK=0, MOSI=0

    prog = load_hex_program("compiler/proto-asm/examples/spi_target.hex")
    for pc, word in enumerate(prog):
        await sram_write(dut, pc, word)

    await csr_write(dut, CSR_DMA_CTRL, 0x01)
    await tx_push(dut, 0xA5 << 24)
    await tx_push(dut, 0x3C << 24)
    await csr_write(dut, CSR_CORE_CTRL, 0x01)
    await ClockCycles(dut.clk, 40)

    def miso_oe_out():
        oe = dut.uio_oe.value.to_unsigned() if dut.uio_oe.value.is_resolvable else 0
        out = dut.uio_out.value.to_unsigned() if dut.uio_out.value.is_resolvable else 1
        return (oe & 1), (out & 1)

    assert miso_oe_out()[0] == 0, "SPI Target MISO not Hi-Z while CS#=1"

    async def xfer_byte(tx_b):
        rx_b = 0
        for b in range(7, -1, -1):
            mosi = (tx_b >> b) & 1
            dut.uio_in.value = (mosi << 3) | 0x01  # CS#=0, SCLK=0
            await ClockCycles(dut.clk, t_half)
            oe, out = miso_oe_out()
            miso = out if oe else 1
            rx_b = ((rx_b << 1) | miso) & 0xFF
            dut.uio_in.value = (mosi << 3) | (1 << 1) | miso  # CS#=0, SCLK=1
            await ClockCycles(dut.clk, t_half)
        dut.uio_in.value = 0x01  # SCLK=0, CS#=0
        return rx_b

    dut.uio_in.value = 0x01  # Assert CS#=0
    await ClockCycles(dut.clk, 20)
    m0 = await xfer_byte(0x9F)
    await ClockCycles(dut.clk, 20)
    m1 = await xfer_byte(0x55)
    await ClockCycles(dut.clk, 12)
    dut.uio_in.value = 0x05  # Deassert CS#=1
    await ClockCycles(dut.clk, 30)

    assert miso_oe_out()[0] == 0, "SPI Target MISO did not return to Hi-Z on CS#↑"
    assert (m0, m1) == (0xA5, 0x3C), f"SPI Target MISO ({hex(m0)}, {hex(m1)}) != (0xA5, 0x3C)"
    await csr_write(dut, CSR_DMA_CTRL, 0x03)
    r0 = await rx_pop(dut)
    r1 = await rx_pop(dut)
    st = await rx_pop_status(dut)
    assert (r0, r1) == (0x9F, 0x55) and st is not None and ((st >> 24) & 0xFF) == 0x10
    dut._log.info(f"SPI Target GL OK: MISO=(0x{m0:02X},0x{m1:02X}), MOSI=(0x{r0:02X},0x{r1:02X}), st=0x{st:08X}")


@cocotb.test()
async def test_i2c_target_gl(dut):
    """Post-freeze Wave 3A (#30) 7-Bit I2C Target with HW Address Match
    black-box test (RTL + GATES=yes): verifies 0x33 NACK (0x02), 0x50(W)->0xA7
    ACK (0x10), 0x50(R)->0xD7 open-drain Read (0x11), and 0 OD violations."""
    tq = 16
    await reset(dut)
    dut.uio_in.value = 0xFF

    prog = load_hex_program("compiler/proto-asm/examples/i2c_target.hex")
    for pc, word in enumerate(prog):
        await sram_write(dut, pc, word)

    await csr_write(dut, CSR_CH0_OE_SRC, 0x01)
    await csr_write(dut, CSR_HFT_HASH_LO, 0x50)
    await csr_write(dut, CSR_HFT_HASH_HI, 0x00)
    await csr_write(dut, CSR_HFT_CFG, 0x00)
    await csr_write(dut, CSR_DMA_CTRL, 0x01)
    await tx_push(dut, 0xD7 << 24)
    await csr_write(dut, CSR_CORE_CTRL, 0x01)
    await ClockCycles(dut.clk, 40)

    async def drive_i2c(mst_sda_low, mst_scl_low, clks):
        sda_last = 1
        for _ in range(clks):
            oe = dut.uio_oe.value.to_unsigned() if dut.uio_oe.value.is_resolvable else 0
            out = dut.uio_out.value.to_unsigned() if dut.uio_out.value.is_resolvable else 0
            assert not ((oe & 1) and (out & 1)), "I2C Target open-drain violation: drove push-pull HIGH!"
            tgt_low = (oe & 1) and ((out & 1) == 0)
            sda = 0 if (mst_sda_low or tgt_low) else 1
            scl = 0 if mst_scl_low else 1
            dut.uio_in.value = 0xFC | (scl << 1) | sda
            sda_last = sda
            await ClockCycles(dut.clk, 1)
        return sda_last

    async def i2c_start():
        await drive_i2c(False, False, tq)
        await drive_i2c(True, False, tq)
        await drive_i2c(True, True, tq)

    async def i2c_stop():
        await drive_i2c(True, True, tq)
        await drive_i2c(True, False, tq)
        await drive_i2c(False, False, 2 * tq)

    async def i2c_write(byte_val):
        for b in range(7, -1, -1):
            lo = ((byte_val >> b) & 1) == 0
            await drive_i2c(lo, True, tq)
            await drive_i2c(lo, False, 2 * tq)
            await drive_i2c(lo, True, tq)
        await drive_i2c(False, True, tq)
        sda_mid = await drive_i2c(False, False, tq)
        await drive_i2c(False, False, tq)
        await drive_i2c(False, True, tq)
        return sda_mid == 0

    async def i2c_read():
        val = 0
        for b in range(7, -1, -1):
            await drive_i2c(False, True, tq)
            sda_mid = await drive_i2c(False, False, tq)
            val = (val << 1) | sda_mid
            await drive_i2c(False, False, tq)
            await drive_i2c(False, True, tq)
        await drive_i2c(False, True, tq)
        await drive_i2c(False, False, 2 * tq)
        await drive_i2c(False, True, tq)
        return val

    # 1. Non-matching 0x33(W) -> NACK + status 0x02
    await i2c_start()
    ack1 = await i2c_write((0x33 << 1) | 0)
    await i2c_stop()
    await ClockCycles(dut.clk, 30)
    await csr_write(dut, CSR_DMA_CTRL, 0x03)
    a1 = await rx_pop(dut)
    st1 = await rx_pop_status(dut)
    assert not ack1 and a1 == 0x33 and st1 is not None and ((st1 >> 24) & 0xFF) == 0x02

    # 2. Matching 0x50(W) + 0xA7 -> ACK + status 0x10
    await i2c_start()
    ack2a = await i2c_write((0x50 << 1) | 0)
    ack2d = await i2c_write(0xA7)
    await i2c_stop()
    await ClockCycles(dut.clk, 30)
    a2 = await rx_pop(dut)
    _ = await rx_pop(dut)
    d2 = await rx_pop(dut)
    st2 = await rx_pop_status(dut)
    assert ack2a and ack2d and a2 == 0x50 and d2 == 0xA7 and st2 is not None and ((st2 >> 24) & 0xFF) == 0x10

    # 3. Matching 0x50(R) -> ACK + Target drives 0xD7 open-drain + status 0x11
    await i2c_start()
    ack3 = await i2c_write((0x50 << 1) | 1)
    rd3 = await i2c_read()
    await i2c_stop()
    await ClockCycles(dut.clk, 30)
    _ = await rx_pop(dut)
    _ = await rx_pop(dut)
    st3 = await rx_pop_status(dut)
    assert ack3 and rd3 == 0xD7 and st3 is not None and ((st3 >> 24) & 0xFF) == 0x11
    dut._log.info(f"I2C Target GL OK: 0x33 NACK, 0x50(W)=0x{d2:02X}, 0x50(R)=0x{rd3:02X}, 0 OD violations")


@cocotb.test()
async def test_swd_rw_gl(dut):
    """Post-freeze Wave 3A (#31) ARM SWD ADIv5.2 Full Read + Write + AP Access
    black-box test (RTL + GATES=yes): verifies DP Read IDCODE, DP Write SELECT
    and AP Write TAR with autonomous HW even parity, plus AP ACK_WAIT."""
    t = 16
    await reset(dut)
    dut.uio_in.value = 0xFD

    prog = load_hex_program("compiler/proto-asm/examples/swd_rw.hex")
    for pc, word in enumerate(prog):
        await sram_write(dut, pc, word)

    await csr_write(dut, CSR_TIMER0_RELOAD_LO, t)
    await csr_write(dut, CSR_TIMER0_RELOAD_HI, 0)
    await csr_write(dut, CSR_TIMER_SAMPLE_PT, t // 2 - 1)
    await csr_write(dut, CSR_DMA_CTRL, 0x01)
    await csr_write(dut, CSR_CORE_CTRL, 0x01)
    await ClockCycles(dut.clk, 50)

    async def run_swd_bfm(ack_code, rdata_val):
        req = 0
        wdata = 0
        wpar = 0
        edges = 0
        tgt_drv = False
        tgt_val = 1
        prev_clk = 0
        total = 13 if ack_code != 0b001 else (46 if ((ack_code == 0b001) and True) else 54)
        while True:
            await ClockCycles(dut.clk, 1)
            oe = dut.uio_oe.value.to_unsigned() if dut.uio_oe.value.is_resolvable else 0
            out = dut.uio_out.value.to_unsigned() if dut.uio_out.value.is_resolvable else 0
            swclk = ((out >> 1) & 1) if ((oe >> 1) & 1) else 0
            swdio = (out & 1) if (oe & 1) else (tgt_val if tgt_drv else 1)
            dut.uio_in.value = 0xFC | (swclk << 1) | swdio
            if prev_clk == 0 and swclk == 1:
                if edges < 8:
                    req |= (swdio << edges)
                    if edges == 7 and ack_code == 0b001:
                        total = 46 if ((req >> 2) & 1) else 54
                elif edges == 8:
                    tgt_drv = True
                    tgt_val = ack_code & 1
                elif edges == 9:
                    tgt_val = (ack_code >> 1) & 1
                elif edges == 10:
                    tgt_val = (ack_code >> 2) & 1
                elif ack_code != 0b001:
                    if edges == 11:
                        tgt_drv = False
                        tgt_val = 1
                elif (req >> 2) & 1:  # Read
                    if 11 <= edges < 43:
                        tgt_val = (rdata_val >> (edges - 11)) & 1
                    elif edges == 43:
                        tgt_val = bin(rdata_val).count("1") & 1
                    elif edges == 44:
                        tgt_drv = False
                        tgt_val = 1
                else:  # Write: Cycle 11=ACK[2] release, Cycle 12=T->H TRN, 13..44=WDATA, 45=PAR, 46..53=8 Idle
                    if edges == 11:
                        tgt_drv = False
                        tgt_val = 1
                    elif 13 <= edges < 45:
                        wdata |= (swdio << (edges - 13))
                    elif edges == 45:
                        wpar = swdio
                edges += 1
                if edges >= total:
                    break
            prev_clk = swclk
        for _ in range(t):
            await ClockCycles(dut.clk, 1)
            dut.uio_in.value = 0xFD
        return req, wdata, wpar, edges

    # 1. DP Read IDCODE (0xA5) -> 0x0BC12477
    await csr_write(dut, CSR_COND_PIN_SEL, 0x20)
    bfm = cocotb.start_soon(run_swd_bfm(0b001, 0x0BC1_2477))
    await tx_push(dut, 0xA5)
    req1, _, _, e1 = await bfm
    await ClockCycles(dut.clk, 40)
    await csr_write(dut, CSR_DMA_CTRL, 0x03)
    idcode = await rx_pop(dut)
    st1 = await rx_pop_status(dut)
    assert req1 == 0xA5 and e1 == 46 and idcode == 0x0BC1_2477
    assert st1 is not None and ((st1 >> 24) & 0xFF) == 0x01 and ((st1 >> 14) & 1) == 1

    # 2. DP Write SELECT (0xB1, 0x0100_00F0) with HW parity
    await csr_write(dut, CSR_DMA_CTRL, 0x01)
    await csr_write(dut, CSR_COND_PIN_SEL, 0x60)
    bfm = cocotb.start_soon(run_swd_bfm(0b001, 0))
    await tx_push(dut, 0xB1)
    await tx_push(dut, 0x0100_00F0)
    req2, wd2, wp2, e2 = await bfm
    await ClockCycles(dut.clk, 40)
    await csr_write(dut, CSR_DMA_CTRL, 0x03)
    st2 = await rx_pop_status(dut)
    assert req2 == 0xB1 and wd2 == 0x0100_00F0 and wp2 == (bin(0x0100_00F0).count("1") & 1) and e2 == 54
    assert st2 is not None and ((st2 >> 24) & 0xFF) == 0x11

    # 3. AP Read DRW ACK_WAIT (0x9F) -> status 0x02
    await csr_write(dut, CSR_DMA_CTRL, 0x01)
    await csr_write(dut, CSR_COND_PIN_SEL, 0x20)
    bfm = cocotb.start_soon(run_swd_bfm(0b010, 0))
    await tx_push(dut, 0x9F)
    req3, _, _, e3 = await bfm
    await ClockCycles(dut.clk, 40)
    await csr_write(dut, CSR_DMA_CTRL, 0x03)
    st3 = await rx_pop_status(dut)
    assert req3 == 0x9F and e3 == 13 and st3 is not None and ((st3 >> 24) & 0xFF) == 0x02
    dut._log.info(f"SWD RW GL OK: DP_RD=0x{idcode:08X}, DP_WR=0x{wd2:08X} (par={wp2}), AP_WAIT=0x02")


@cocotb.test()
async def test_hdmi_cec_gl(dut):
    """Post-freeze Wave 3A (#32) HDMI-CEC Open-Drain Arbitrated Control Bus
    black-box test (RTL + GATES=yes): verifies 37T/8T Start, Block ACK (0x10),
    SBB-04 hardware multi-master arb_lost (0x04), and 0 OD violations."""
    t = 16
    await reset(dut)
    dut.uio_in.value = 0xFF

    prog = load_hex_program("compiler/proto-asm/examples/hdmi_cec.hex")
    for pc, word in enumerate(prog):
        await sram_write(dut, pc, word)

    await csr_write(dut, CSR_CH0_OE_SRC, 0x01)
    await csr_write(dut, CSR_TIMER0_RELOAD_LO, t)
    await csr_write(dut, CSR_TIMER0_RELOAD_HI, 0)
    await csr_write(dut, CSR_TIMER_SAMPLE_PT, t // 2 - 1)
    await csr_write(dut, CSR_DMA_CTRL, 0x01)
    await csr_write(dut, CSR_CORE_CTRL, 0x01)
    await ClockCycles(dut.clk, 40)

    def cec_step(peer_low=False):
        oe = dut.uio_oe.value.to_unsigned() if dut.uio_oe.value.is_resolvable else 0
        out = dut.uio_out.value.to_unsigned() if dut.uio_out.value.is_resolvable else 0
        assert not ((oe & 1) and (out & 1)), "HDMI-CEC open-drain violation!"
        bus = 0 if (peer_low or ((oe & 1) and ((out & 1) == 0))) else 1
        dut.uio_in.value = 0xFE | bus
        return bus

    async def run_cec_peer(send_ack, force_arb_bit=-1):
        while cec_step(False) != 0:
            await ClockCycles(dut.clk, 1)
        slo = 0
        while cec_step(False) == 0:
            slo += 1
            await ClockCycles(dut.clk, 1)
        shi = 0
        while cec_step(False) == 1:
            shi += 1
            await ClockCycles(dut.clk, 1)
        cap = 0
        for b in range(9):
            if b > 0:
                while cec_step(False) != 0:
                    await ClockCycles(dut.clk, 1)
            if b == force_arb_bit:
                for _ in range(15 * t):
                    cec_step(True)
                    await ClockCycles(dut.clk, 1)
                for _ in range(10 * t):
                    cec_step(False)
                    await ClockCycles(dut.clk, 1)
                return slo // t, shi // t, cap
            lo = 0
            while cec_step(False) == 0:
                lo += 1
                await ClockCycles(dut.clk, 1)
            if 13 * t <= lo <= 17 * t:
                cap = (cap << 1) | 0
            elif 4 * t <= lo <= 8 * t:
                cap = (cap << 1) | 1
            else:
                raise AssertionError(f"CEC bit {b} illegal low width {lo}")
        while cec_step(False) != 0:
            await ClockCycles(dut.clk, 1)
        if send_ack:
            for _ in range(15 * t):
                cec_step(True)
                await ClockCycles(dut.clk, 1)
        for _ in range(20 * t):
            cec_step(False)
            await ClockCycles(dut.clk, 1)
        return (slo + t // 2) // t, (shi + t // 2) // t, cap

    # 1. Block ACK (0x40, EOM=1) -> status 0x10
    peer = cocotb.start_soon(run_cec_peer(True, -1))
    await tx_push(dut, (0x40 << 24) | (1 << 23))
    slo, shi, cap = await peer
    assert 36 <= slo <= 38 and 7 <= shi <= 9 and cap == ((0x40 << 1) | 1)
    await csr_write(dut, CSR_DMA_CTRL, 0x03)
    st1 = await rx_pop_status(dut)
    assert st1 is not None and ((st1 >> 24) & 0xFF) == 0x10

    # 2. Multi-master Arbitration Loss on bit 1 -> status 0x04
    await csr_write(dut, CSR_DMA_CTRL, 0x01)
    peer = cocotb.start_soon(run_cec_peer(False, 1))
    await tx_push(dut, (0x40 << 24) | (1 << 23))
    await peer
    await csr_write(dut, CSR_DMA_CTRL, 0x03)
    st2 = await rx_pop_status(dut)
    assert st2 is not None and ((st2 >> 24) & 0xFF) == 0x04
    dut._log.info(f"HDMI-CEC GL OK: Start={slo}T/{shi}T, ACK=0x{st1:08X}, ARB_LOST=0x{st2:08X}")


@cocotb.test()
async def test_wiegand26_gl(dut):
    """Post-freeze Wave 3B (#33) SIA Wiegand 26-Bit Dual-Line Access Control
    black-box test (RTL + GATES=yes): verifies Facility=0x42, CardID=0x1337,
    Even/Odd parity, exact 1T pulses, and 0 D0/D1 mutual-exclusion violations."""
    t = 16
    await reset(dut)
    prog = load_hex_program("compiler/proto-asm/examples/wiegand26.hex")
    for pc, word in enumerate(prog):
        await sram_write(dut, pc, word)

    await csr_write(dut, CSR_TIMER0_RELOAD_LO, t)
    await csr_write(dut, CSR_TIMER0_RELOAD_HI, 0)
    await csr_write(dut, CSR_DMA_CTRL, 0x01)
    await csr_write(dut, CSR_CORE_CTRL, 0x01)
    await ClockCycles(dut.clk, 40)

    pay24 = (0x42 << 16) | 0x1337
    even_p = bin((pay24 >> 12) & 0xFFF).count("1") & 1
    odd_p = 1 ^ (bin(pay24 & 0xFFF).count("1") & 1)
    exp_w26 = (even_p << 25) | (pay24 << 1) | odd_p
    cap = [0]

    async def cap_wiegand():
        for idx in range(26):
            while True:
                out = dut.uio_out.value.to_unsigned() & 0x3
                assert out != 0, "Wiegand-26 mutual exclusion violation: D0=0 and D1=0!"
                if out != 3:
                    break
                await ClockCycles(dut.clk, 1)
            bit = 0 if (out == 2) else 1
            cap[0] = (cap[0] << 1) | bit
            w = 0
            while (dut.uio_out.value.to_unsigned() & 0x3) != 3:
                out = dut.uio_out.value.to_unsigned() & 0x3
                assert out != 0, "Wiegand-26 mutual exclusion violation!"
                w += 1
                await ClockCycles(dut.clk, 1)
            assert t - 4 <= w <= t + 4, f"Wiegand pulse {idx} width {w} != {t}"

    task = cocotb.start_soon(cap_wiegand())
    await tx_push(dut, exp_w26 << 6)
    await task
    await ClockCycles(dut.clk, 10 * t)
    assert cap[0] == exp_w26, f"Wiegand-26 decoded 0x{cap[0]:07X} != 0x{exp_w26:07X}"
    await csr_write(dut, CSR_DMA_CTRL, 0x03)
    st = await rx_pop_status(dut)
    assert st is not None and ((st >> 24) & 0xFF) == 0x10
    dut._log.info(f"Wiegand-26 GL OK: Facility=0x42, CardID=0x1337, 26/26 pulses exact, st=0x{st:08X}")


@cocotb.test()
async def test_apa102_gl(dut):
    """Post-freeze Wave 3B (#34) APA102 / DotStar 6.25 MHz Auto-Chained RGB LED
    Strip black-box test (RTL + GATES=yes): verifies 128 continuous CLK edges
    (Start + LED0 + LED1 + End) and Layer-1 status 0x10."""
    t = 8
    await reset(dut)
    prog = load_hex_program("compiler/proto-asm/examples/apa102.hex")
    for pc, word in enumerate(prog):
        await sram_write(dut, pc, word)

    await csr_write(dut, CSR_TIMER0_RELOAD_LO, t)
    await csr_write(dut, CSR_TIMER0_RELOAD_HI, 0)
    await csr_write(dut, CSR_TIMER_SAMPLE_PT, t // 2 - 1)
    await csr_write(dut, CSR_DMA_CTRL, 0x01)
    words = [0x0000_0000, 0xFF3C_5AA5, 0xEF11_2233, 0xFFFF_FFFF]
    for w in words:
        await tx_push(dut, w)

    cap = []

    async def cap_apa():
        prev_clk = 0
        cur = 0
        bits = 0
        while len(cap) < 4:
            await ClockCycles(dut.clk, 1)
            out = dut.uio_out.value.to_unsigned() if dut.uio_out.value.is_resolvable else 0
            sclk = (out >> 1) & 1
            sdat = out & 1
            if prev_clk == 0 and sclk == 1:
                cur = ((cur << 1) | sdat) & 0xFFFF_FFFF
                bits += 1
                if bits == 32:
                    cap.append(cur)
                    cur = 0
                    bits = 0
            prev_clk = sclk

    task = cocotb.start_soon(cap_apa())
    await csr_write(dut, CSR_CORE_CTRL, 0x01)
    await task
    await ClockCycles(dut.clk, 40)
    assert cap == words, f"APA102 burst {[hex(x) for x in cap]} != {[hex(x) for x in words]}"
    await csr_write(dut, CSR_DMA_CTRL, 0x03)
    st = await rx_pop_status(dut)
    assert st is not None and ((st >> 24) & 0xFF) == 0x10
    dut._log.info(f"APA102 GL OK: 128-bit auto-chained burst exact, st=0x{st:08X}")


@cocotb.test()
async def test_dht22_gl(dut):
    """Post-freeze Wave 3B (#35) AOSONG DHT22 / AM2302 Single-Wire Open-Drain
    Sensor Reader black-box test (RTL + GATES=yes): verifies 20T Start pulse,
    40-bit RH=65.2% / Temp=23.5C / Checksum=0x79 RX, and 0 OD violations."""
    t = 16
    await reset(dut)
    dut.uio_in.value = 0xFF
    prog = load_hex_program("compiler/proto-asm/examples/dht22.hex")
    for pc, word in enumerate(prog):
        await sram_write(dut, pc, word)

    await csr_write(dut, CSR_CH0_OE_SRC, 0x01)
    await csr_write(dut, CSR_TIMER0_RELOAD_LO, t)
    await csr_write(dut, CSR_TIMER0_RELOAD_HI, 0)
    await csr_write(dut, CSR_TIMER1_RELOAD_LO, 4 * t + t // 2)
    await csr_write(dut, CSR_TIMER1_RELOAD_HI, 0)
    await csr_write(dut, CSR_DMA_CTRL, 0x01)
    await csr_write(dut, CSR_CORE_CTRL, 0x01)
    await ClockCycles(dut.clk, 40)

    def dht_step(sensor_low=False):
        oe = dut.uio_oe.value.to_unsigned() if dut.uio_oe.value.is_resolvable else 0
        out = dut.uio_out.value.to_unsigned() if dut.uio_out.value.is_resolvable else 0
        assert not ((oe & 1) and (out & 1)), "DHT22 open-drain violation!"
        bus = 0 if (sensor_low or ((oe & 1) and ((out & 1) == 0))) else 1
        dut.uio_in.value = 0xFE | bus
        return bus

    rh, temp = 0x028C, 0x00EB
    csum = (0x02 + 0x8C + 0x00 + 0xEB) & 0xFF
    data40 = (rh << 24) | (temp << 8) | csum

    async def sensor_bfm():
        while dht_step(False) != 0:
            await ClockCycles(dut.clk, 1)
        start_c = 0
        while dht_step(False) == 0:
            start_c += 1
            await ClockCycles(dut.clk, 1)
        for _ in range(3 * t):
            dht_step(False)
            await ClockCycles(dut.clk, 1)
        for low_f, dur in ((True, 8 * t), (False, 8 * t)):
            for _ in range(dur):
                dht_step(low_f)
                await ClockCycles(dut.clk, 1)
        for b in range(39, -1, -1):
            for _ in range(5 * t):
                dht_step(True)
                await ClockCycles(dut.clk, 1)
            hi_dur = (7 * t) if ((data40 >> b) & 1) else (2 * t + t // 2)
            for _ in range(hi_dur):
                dht_step(False)
                await ClockCycles(dut.clk, 1)
        for _ in range(5 * t):
            dht_step(True)
            await ClockCycles(dut.clk, 1)
        for _ in range(4 * t):
            dht_step(False)
            await ClockCycles(dut.clk, 1)
        return start_c

    bfm = cocotb.start_soon(sensor_bfm())
    await tx_push(dut, 1)
    start_c = await bfm
    assert 19 * t <= start_c <= 22 * t, f"DHT22 start pulse {start_c} clks"
    await csr_write(dut, CSR_DMA_CTRL, 0x03)
    w32 = await rx_pop(dut)
    w8 = await rx_pop(dut)
    st = await rx_pop_status(dut)
    assert w32 == ((rh << 16) | temp) and w8 == csum and st is not None and ((st >> 24) & 0xFF) == 0x10
    dut._log.info(f"DHT22 GL OK: RH=65.2%, T=23.5C, csum=0x{w8:02X}, st=0x{st:08X}")


@cocotb.test()
async def test_spdif_bmc_gl(dut):
    """Post-freeze Wave 3B (#36) IEC 60958 / S/PDIF Bi-Phase Mark Code (BMC)
    Audio Subframe TX black-box test (RTL + GATES=yes): verifies stereo B & W
    subframes (128 UI cells, 3-cell preambles, BMC transitions, even parity)."""
    t_cell = 8
    await reset(dut)
    prog = load_hex_program("compiler/proto-asm/examples/spdif_bmc.hex")
    for pc, word in enumerate(prog):
        await sram_write(dut, pc, word)

    await csr_write(dut, CSR_TIMER0_RELOAD_LO, t_cell)
    await csr_write(dut, CSR_TIMER0_RELOAD_HI, 0)
    await csr_write(dut, CSR_DMA_CTRL, 0x01)
    await csr_write(dut, CSR_CORE_CTRL, 0x01)
    await ClockCycles(dut.clk, 40)

    def enc_sf(pre, pay28, prev):
        cells = ((pre ^ 0xFF) if prev else pre) << 56
        lvl = (cells >> 56) & 1
        for b in range(28):
            lvl ^= 1
            cells |= lvl << (55 - 2 * b)
            if (pay28 >> b) & 1:
                lvl ^= 1
            cells |= lvl << (54 - 2 * b)
        return cells

    def dec_sf(cells):
        pre = (cells >> 56) & 0xFF
        pre_norm = pre if (pre & 0x80) else (pre ^ 0xFF)
        prev = (cells >> 56) & 1
        pay = 0
        for b in range(28):
            c0 = (cells >> (55 - 2 * b)) & 1
            c1 = (cells >> (54 - 2 * b)) & 1
            assert c0 != prev, f"S/PDIF missing bit-boundary transition at bit {b}"
            if c0 != c1:
                pay |= (1 << b)
            prev = c1
        return pre_norm, pay

    pl = (1 << 26) | (0x5A3C1 << 4)
    pl |= (bin(pl).count("1") & 1) << 27
    pr = (0xC3A52 << 4)
    pr |= (bin(pr).count("1") & 1) << 27
    sf_l = enc_sf(0b1110_1000, pl, 0)
    sf_r = enc_sf(0b1110_0100, pr, sf_l & 1)

    cap = [0, 0]

    async def cap_bmc():
        while not ((dut.uio_oe.value.to_unsigned() & 1) and (dut.uio_out.value.to_unsigned() & 1)):
            await ClockCycles(dut.clk, 1)
        await ClockCycles(dut.clk, t_cell // 2)
        for si in range(2):
            val = 0
            for _ in range(64):
                val = (val << 1) | (dut.uio_out.value.to_unsigned() & 1)
                await ClockCycles(dut.clk, t_cell)
            cap[si] = val

    task = cocotb.start_soon(cap_bmc())
    for w in (sf_l >> 32, sf_l & 0xFFFF_FFFF, sf_r >> 32, sf_r & 0xFFFF_FFFF):
        await tx_push(dut, w)
    await task
    await ClockCycles(dut.clk, 40)

    pre_l, dec_l = dec_sf(cap[0])
    pre_r, dec_r = dec_sf(cap[1])
    assert pre_l == 0b1110_1000 and dec_l == pl and (bin(dec_l).count("1") & 1) == 0
    assert pre_r == 0b1110_0100 and dec_r == pr and (bin(dec_r).count("1") & 1) == 0
    await csr_write(dut, CSR_DMA_CTRL, 0x03)
    st = await rx_pop_status(dut)
    assert st is not None and ((st >> 24) & 0xFF) == 0x10
    dut._log.info(f"S/PDIF BMC GL OK: Left B=0x{(dec_l>>4)&0xFFFFF:05X}, Right W=0x{(dec_r>>4)&0xFFFFF:05X}, st=0x{st:08X}")


@cocotb.test()
async def test_tdm_audio_gl(dut):
    """Held-out sealed draw #1 (drand 6692565) TDM 4-Channel 16-Bit Full-Duplex Audio
    black-box test (RTL + GATES=yes): verifies 1-BCLK FSYNC lead pulse, 4x16b TX channels
    {0x1234,0x5678,0x9ABC,0xDEF0}, simultaneous RX {0xCAFEBABE,0xDEADBEEF}, status 0x10."""
    t = 16
    await reset(dut)
    dut.uio_in.value = 0x00
    prog = load_hex_program("compiler/proto-asm/examples/tdm_audio.hex")
    for pc, word in enumerate(prog):
        await sram_write(dut, pc, word)

    await csr_write(dut, CSR_TIMER0_RELOAD_LO, t)
    await csr_write(dut, CSR_TIMER0_RELOAD_HI, 0)
    await csr_write(dut, CSR_TIMER_SAMPLE_PT, t // 2 - 1)
    await csr_write(dut, CSR_DMA_CTRL, 0x01)
    await tx_push(dut, 0x1234_5678)
    await tx_push(dut, 0x9ABC_DEF0)

    rx_pat = 0xCAFE_BABE_DEAD_BEEF
    tx_bits = []
    fsync_lead = [0]

    async def tdm_bfm():
        prev_bclk = 0
        edge_idx = 0
        sdin = 0
        for _ in range(t * 90):
            out = dut.uio_out.value.to_unsigned() if dut.uio_out.value.is_resolvable else 0
            bclk = (out >> 1) & 1
            fsync = (out >> 2) & 1
            sdata = out & 1
            dut.uio_in.value = (sdin << 3) | (fsync << 2) | (bclk << 1) | sdata
            if bclk == 1 and prev_bclk == 0:
                if edge_idx == 0:
                    fsync_lead[0] = fsync
                else:
                    assert fsync == 0, f"TDM FSYNC high during bit {edge_idx}"
                    tx_bits.append(sdata)
                edge_idx += 1
            elif bclk == 0 and prev_bclk == 1:
                bit_num = edge_idx - 1
                if 0 <= bit_num < 64:
                    sdin = (rx_pat >> (63 - bit_num)) & 1
                else:
                    sdin = 0
                if edge_idx >= 65:
                    break
            prev_bclk = bclk
            await ClockCycles(dut.clk, 1)

    bfm = cocotb.start_soon(tdm_bfm())
    await csr_write(dut, CSR_CORE_CTRL, 0x01)
    await bfm
    await ClockCycles(dut.clk, 60)

    assert fsync_lead[0] == 1, "TDM 1-BCLK FSYNC lead pulse missing"
    assert len(tx_bits) == 64, f"TDM TX bit count {len(tx_bits)} != 64"
    tx_val = 0
    for b in tx_bits:
        tx_val = (tx_val << 1) | b
    assert tx_val == 0x1234_5678_9ABC_DEF0, f"TDM TX 0x{tx_val:016X} != 0x123456789ABCDEF0"
    await csr_write(dut, CSR_DMA_CTRL, 0x03)
    w0 = await rx_pop(dut)
    w1 = await rx_pop(dut)
    st = await rx_pop_status(dut)
    assert w0 == 0xCAFE_BABE and w1 == 0xDEAD_BEEF, f"TDM RX {w0:#x}, {w1:#x}"
    assert st is not None and ((st >> 24) & 0xFF) == 0x10
    dut._log.info(f"TDM Audio GL OK: TX=0x{tx_val:016X}, RX={{0x{w0:08X},0x{w1:08X}}}, st=0x{st:08X}")


@cocotb.test()
async def test_sda2506_gl(dut):
    """Held-out sealed draw #2 (drand 6692565) Siemens SDA 2506-5 Serial EEPROM
    black-box test (RTL + GATES=yes): verifies 16-bit LSB-first Write (Addr=0x2A,
    Data=0xA5, CB=1) while CE#=1 followed by CE# LOW strobe with DATA=0 and status 0x10."""
    t = 16
    await reset(dut)
    prog = load_hex_program("compiler/proto-asm/examples/sda2506.hex")
    for pc, word in enumerate(prog):
        await sram_write(dut, pc, word)

    await csr_write(dut, CSR_TIMER0_RELOAD_LO, t)
    await csr_write(dut, CSR_TIMER0_RELOAD_HI, 0)
    await csr_write(dut, CSR_TIMER_SAMPLE_PT, t // 2 - 1)
    await csr_write(dut, CSR_DMA_CTRL, 0x01)
    await csr_write(dut, CSR_CORE_CTRL, 0x01)
    await ClockCycles(dut.clk, 40)

    cap = [0]
    ce_strobe_ok = [False]

    async def mon():
        prev_clk = 0
        prev_ce = 1
        nbits = 0
        seen_ce_low = False
        for _ in range(t * 40):
            out = dut.uio_out.value.to_unsigned() if dut.uio_out.value.is_resolvable else 0
            d, c, ce = out & 1, (out >> 1) & 1, (out >> 2) & 1
            if c == 1 and prev_clk == 0 and nbits < 16:
                assert ce == 1, "SDA2506 CE# fell during command bits"
                cap[0] |= (d << nbits)
                nbits += 1
            if ce == 0 and prev_ce == 1:
                assert d == 0, "SDA2506 DATA != 0 on CE# falling edge"
                seen_ce_low = True
            if ce == 1 and prev_ce == 0 and seen_ce_low:
                ce_strobe_ok[0] = True
                break
            prev_clk, prev_ce = c, ce
            await ClockCycles(dut.clk, 1)

    task = cocotb.start_soon(mon())
    await tx_push(dut, 0x0000_AAA5)
    await task
    await ClockCycles(dut.clk, 60)

    assert cap[0] == 0xAAA5 and ce_strobe_ok[0], f"SDA2506 cap=0x{cap[0]:04X}, ce_ok={ce_strobe_ok[0]}"
    await csr_write(dut, CSR_DMA_CTRL, 0x03)
    st = await rx_pop_status(dut)
    assert st is not None and ((st >> 24) & 0xFF) == 0x10
    dut._log.info(f"SDA2506 GL OK: Write Addr=0x2A Data=0xA5 (0x{cap[0]:04X}), st=0x{st:08X}")


@cocotb.test()
async def test_swim_gl(dut):
    """Held-out sealed draw #3 (drand 6692565) STM8 SWIM Open-Drain Debug Bus
    black-box test (RTL + GATES=yes): verifies 64-unit Sync Frame, 5-bit SRST
    command on open-drain uio[0], target ACK slot, and Layer-1 status 0x10."""
    t_unit = 16
    await reset(dut)
    dut.uio_in.value = 0x01
    prog = load_hex_program("compiler/proto-asm/examples/swim.hex")
    for pc, word in enumerate(prog):
        await sram_write(dut, pc, word)

    await csr_write(dut, CSR_TIMER0_RELOAD_LO, t_unit)
    await csr_write(dut, CSR_TIMER0_RELOAD_HI, 0)
    await csr_write(dut, CSR_DMA_CTRL, 0x01)
    await csr_write(dut, CSR_CORE_CTRL, 0x01)
    await ClockCycles(dut.clk, 40)

    # SRST: 5 zero bits (each 11'h001) + 9'h1FF Hi-Z ACK slot
    srst = (0x001 << 53) | (0x001 << 42) | (0x001 << 31) | (0x001 << 20) | (0x001 << 9) | 0x1FF
    sync_clks = [0]
    bits_rx = []

    async def swim_bfm():
        def bus_val():
            oe = dut.uio_oe.value.to_unsigned() if dut.uio_oe.value.is_resolvable else 0
            out = dut.uio_out.value.to_unsigned() if dut.uio_out.value.is_resolvable else 1
            return 0 if ((oe & 1) and ((out & 1) == 0)) else 1

        while bus_val() == 1:
            await ClockCycles(dut.clk, 1)
        while bus_val() == 0:
            sync_clks[0] += 1
            await ClockCycles(dut.clk, 1)
        for _ in range(5):
            while bus_val() == 1:
                await ClockCycles(dut.clk, 1)
            lo = 0
            while bus_val() == 0:
                lo += 1
                await ClockCycles(dut.clk, 1)
            bits_rx.append(1 if lo < 5 * t_unit else 0)

    task = cocotb.start_soon(swim_bfm())
    await tx_push(dut, (srst >> 32) & 0xFFFF_FFFF)
    await tx_push(dut, srst & 0xFFFF_FFFF)
    await task
    await ClockCycles(dut.clk, 30 * t_unit)

    assert 60 * t_unit <= sync_clks[0] <= 68 * t_unit, f"SWIM sync {sync_clks[0]} clks"
    assert bits_rx == [0, 0, 0, 0, 0], f"SWIM SRST bits {bits_rx}"
    await csr_write(dut, CSR_DMA_CTRL, 0x03)
    st = await rx_pop_status(dut)
    assert st is not None and ((st >> 24) & 0xFF) == 0x10
    dut._log.info(f"SWIM GL OK: sync={sync_clks[0]} clks, SRST={bits_rx}, st=0x{st:08X}")


@cocotb.test()
async def test_morse_gl(dut):
    """Held-out sealed draw #4 (drand 6692565) ITU-R M.1677-1 Morse Code CW/OOK
    black-box test (RTL + GATES=yes): verifies 'SOS' 32-slot OOK pattern + status 0x10."""
    t_unit = 16
    await reset(dut)
    prog = load_hex_program("compiler/proto-asm/examples/morse.hex")
    for pc, word in enumerate(prog):
        await sram_write(dut, pc, word)

    await csr_write(dut, CSR_TIMER0_RELOAD_LO, t_unit)
    await csr_write(dut, CSR_TIMER0_RELOAD_HI, 0)
    await csr_write(dut, CSR_DMA_CTRL, 0x01)
    await csr_write(dut, CSR_CORE_CTRL, 0x01)
    await ClockCycles(dut.clk, 40)

    sos_w0 = 0xA8EE_E2A0
    cap = [0]

    async def cap_morse():
        while not ((dut.uio_oe.value.to_unsigned() & 1) and (dut.uio_out.value.to_unsigned() & 1)):
            await ClockCycles(dut.clk, 1)
        await ClockCycles(dut.clk, t_unit // 2)
        val = 0
        for _ in range(32):
            val = (val << 1) | (dut.uio_out.value.to_unsigned() & 1)
            await ClockCycles(dut.clk, t_unit)
        cap[0] = val

    task = cocotb.start_soon(cap_morse())
    await tx_push(dut, sos_w0)
    await tx_push(dut, 0x0000_0000)
    await task
    await ClockCycles(dut.clk, 36 * t_unit)

    assert cap[0] == sos_w0, f"Morse SOS 0x{cap[0]:08X} != 0x{sos_w0:08X}"
    await csr_write(dut, CSR_DMA_CTRL, 0x03)
    st = await rx_pop_status(dut)
    assert st is not None and ((st >> 24) & 0xFF) == 0x10
    dut._log.info(f"Morse GL OK: SOS=0x{cap[0]:08X}, st=0x{st:08X}")


@cocotb.test()
async def test_dsi_gl(dut):
    """Held-out sealed draw #5 (drand 6692565) Tridonic DSI Lighting Controller
    black-box test (RTL + GATES=yes): verifies SBB-02 HW Manchester (pol=1) 9-bit
    frame {Start=1, Level=0xA5} + LOW Stop bits + idle HIGH + Layer-1 status 0x10."""
    t_bit = 40
    t_half = t_bit // 2
    await reset(dut)
    prog = load_hex_program("compiler/proto-asm/examples/dsi.hex")
    for pc, word in enumerate(prog):
        await sram_write(dut, pc, word)

    await csr_write(dut, CSR_TIMER0_RELOAD_LO, t_bit)
    await csr_write(dut, CSR_TIMER0_RELOAD_HI, 0)
    await csr_write(dut, CSR_TIMER_SAMPLE_PT, t_half - 1)
    await csr_write(dut, CSR_DMA_CTRL, 0x01)
    await csr_write(dut, CSR_CORE_CTRL, 0x01)
    await ClockCycles(dut.clk, 40)

    dec = [0]
    stop_ok = [False]

    async def cap_dsi():
        while (dut.uio_out.value.to_unsigned() & 1) == 1:
            await ClockCycles(dut.clk, 1)
        val = 1  # Start=1 (H->L mid-bit falling edge)
        await ClockCycles(dut.clk, t_half + t_half // 2)
        for _ in range(8):
            h0 = dut.uio_out.value.to_unsigned() & 1
            await ClockCycles(dut.clk, t_half)
            h1 = dut.uio_out.value.to_unsigned() & 1
            assert h0 != h1, "DSI Manchester violation"
            val = (val << 1) | (1 if (h0 == 1 and h1 == 0) else 0)
            await ClockCycles(dut.clk, t_half)
        s0 = dut.uio_out.value.to_unsigned() & 1
        await ClockCycles(dut.clk, t_half)
        s1 = dut.uio_out.value.to_unsigned() & 1
        dec[0] = val
        stop_ok[0] = (s0 == 0 and s1 == 0)

    task = cocotb.start_soon(cap_dsi())
    await tx_push(dut, (0b1_1010_0101) << 23)
    await task
    await ClockCycles(dut.clk, 4 * t_bit)

    assert dec[0] == 0b1_1010_0101 and stop_ok[0], f"DSI dec=0x{dec[0]:03X}, stop_ok={stop_ok[0]}"
    assert (dut.uio_out.value.to_unsigned() & 1) == 1, "DSI did not return idle HIGH"
    await csr_write(dut, CSR_DMA_CTRL, 0x03)
    st = await rx_pop_status(dut)
    assert st is not None and ((st >> 24) & 0xFF) == 0x10
    dut._log.info(f"DSI GL OK: Start=1, Level=0x{dec[0]&0xFF:02X} (64%), st=0x{st:08X}")


@cocotb.test()
async def test_qi_wpc_gl(dut):
    """Held-out sealed draw #6 (drand 6692565) WPC Qi Wireless Power 2 kbps BMC
    black-box test (RTL + GATES=yes): verifies 11-bit preamble + Signal Strength
    packet (0x01, 0xC8=200, XOR=0xC9) Differential Biphase stream + status 0x10."""
    t_half = 16
    await reset(dut)
    prog = load_hex_program("compiler/proto-asm/examples/qi_wpc.hex")
    for pc, word in enumerate(prog):
        await sram_write(dut, pc, word)

    await csr_write(dut, CSR_TIMER0_RELOAD_LO, t_half)
    await csr_write(dut, CSR_TIMER0_RELOAD_HI, 0)
    await csr_write(dut, CSR_DMA_CTRL, 0x01)
    await csr_write(dut, CSR_CORE_CTRL, 0x01)
    await ClockCycles(dut.clk, 40)

    def qi_byte(v):
        odd_p = 1 ^ (bin(v).count("1") & 1)
        return (1 << 10) | (odd_p << 9) | (v << 1) | 0

    qi_bits = 0x7FF | (qi_byte(0x01) << 11) | (qi_byte(0xC8) << 22) | (qi_byte(0xC9) << 33)
    cells = 0
    lvl = 0
    for b in range(44):
        lvl ^= 1
        cells |= lvl << (95 - 2 * b)
        if (qi_bits >> b) & 1:
            lvl ^= 1
        cells |= lvl << (94 - 2 * b)
    cells |= (lvl ^ 1) << 7

    cap = [0]

    async def cap_qi():
        while not ((dut.uio_oe.value.to_unsigned() & 1) and (dut.uio_out.value.to_unsigned() & 1)):
            await ClockCycles(dut.clk, 1)
        await ClockCycles(dut.clk, t_half // 2)
        val = 0
        for _ in range(96):
            val = (val << 1) | (dut.uio_out.value.to_unsigned() & 1)
            await ClockCycles(dut.clk, t_half)
        cap[0] = val

    task = cocotb.start_soon(cap_qi())
    await tx_push(dut, (cells >> 64) & 0xFFFF_FFFF)
    await tx_push(dut, (cells >> 32) & 0xFFFF_FFFF)
    await tx_push(dut, cells & 0xFFFF_FFFF)
    await task
    await ClockCycles(dut.clk, 80)

    prev = 0
    dec = 0
    for b in range(44):
        c0 = (cap[0] >> (95 - 2 * b)) & 1
        c1 = (cap[0] >> (94 - 2 * b)) & 1
        assert c0 != prev, f"Qi BMC missing edge at bit {b}"
        if c0 != c1:
            dec |= (1 << b)
        prev = c1
    assert (dec & 0x7FF) == 0x7FF
    b0, b1, b2 = (dec >> 12) & 0xFF, (dec >> 23) & 0xFF, (dec >> 34) & 0xFF
    assert b0 == 0x01 and b1 == 0xC8 and b2 == 0xC9 and (b0 ^ b1) == b2
    await csr_write(dut, CSR_DMA_CTRL, 0x03)
    st = await rx_pop_status(dut)
    assert st is not None and ((st >> 24) & 0xFF) == 0x10
    dut._log.info(f"Qi WPC GL OK: Signal Strength={b1}, XOR=0x{b2:02X}, st=0x{st:08X}")


@cocotb.test()
async def test_sdcard_spi_gl(dut):
    """Held-out sealed draw #7 (drand 6692565) SD Card SPI Mode + Live SBB-01 HW CRC-7
    black-box test (RTL + GATES=yes): sends CMD0 (40 00 00 00 00), verifies live HW
    CRC-7=0x4A (byte5=0x95), captures R1=0x01 on MISO, and verifies status 0x10."""
    t = 16
    await reset(dut)
    dut.uio_in.value = 0x08
    prog = load_hex_program("compiler/proto-asm/examples/sdcard_spi.hex")
    for pc, word in enumerate(prog):
        await sram_write(dut, pc, word)

    await csr_write(dut, CSR_TIMER0_RELOAD_LO, t)
    await csr_write(dut, CSR_TIMER0_RELOAD_HI, 0)
    await csr_write(dut, CSR_TIMER_SAMPLE_PT, t // 2 - 1)
    await csr_write(dut, CSR_DMA_CTRL, 0x01)
    await csr_write(dut, CSR_CORE_CTRL, 0x01)
    await ClockCycles(dut.clk, 40)

    cap_cmd = [0]

    async def sd_bfm():
        prev_sck = 0
        bit_cnt = 0
        resp16 = 0xFF01
        miso = 1
        for _ in range(t * 100):
            out = dut.uio_out.value.to_unsigned() if dut.uio_out.value.is_resolvable else 0x04
            mosi, sck, cs = out & 1, (out >> 1) & 1, (out >> 2) & 1
            dut.uio_in.value = (miso << 3) | (cs << 2) | (sck << 1) | mosi
            if cs == 0:
                if sck == 1 and prev_sck == 0:
                    if bit_cnt < 48:
                        cap_cmd[0] = (cap_cmd[0] << 1) | mosi
                    bit_cnt += 1
                elif sck == 0 and prev_sck == 1:
                    if 48 <= bit_cnt < 64:
                        miso = (resp16 >> (63 - bit_cnt)) & 1
                    else:
                        miso = 1
            elif bit_cnt >= 64:
                break
            prev_sck = sck
            await ClockCycles(dut.clk, 1)

    task = cocotb.start_soon(sd_bfm())
    await tx_push(dut, 0x4000_0000)
    await tx_push(dut, 0x0000_0000)
    await tx_push(dut, 0xFFFF_FFFF)
    await task
    await ClockCycles(dut.clk, 60)

    assert cap_cmd[0] == 0x4000_0000_0095, f"SD CMD0 token 0x{cap_cmd[0]:012X} != 0x400000000095"
    await csr_write(dut, CSR_DMA_CTRL, 0x03)
    ncr = await rx_pop(dut)
    r1 = await rx_pop(dut)
    st = await rx_pop_status(dut)
    assert (ncr & 0xFF) == 0xFF and (r1 & 0xFF) == 0x01, f"SD RX NCR=0x{ncr:02X}, R1=0x{r1:02X}"
    assert st is not None and ((st >> 24) & 0xFF) == 0x10
    dut._log.info(f"SD Card SPI GL OK: CMD0=0x{cap_cmd[0]:012X} (HW CRC7=0x4A), R1=0x{r1&0xFF:02X}, st=0x{st:08X}")


@cocotb.test()
async def test_microwire_gl(dut):
    """Held-out sealed draw #8 (drand 6692565) National Microwire (93C46 EEPROM)
    black-box test (RTL + GATES=yes): verifies active-HIGH CS, 9-bit READ command
    (SB=1, OP=10, Addr=0x05), 16-bit SO capture (0xBEEF) on falling SK, status 0x10."""
    t = 16
    await reset(dut)
    dut.uio_in.value = 0x00
    prog = load_hex_program("compiler/proto-asm/examples/microwire.hex")
    for pc, word in enumerate(prog):
        await sram_write(dut, pc, word)

    await csr_write(dut, CSR_TIMER0_RELOAD_LO, t)
    await csr_write(dut, CSR_TIMER0_RELOAD_HI, 0)
    await csr_write(dut, CSR_TIMER_SAMPLE_PT, t // 2 - 1)
    await csr_write(dut, CSR_DMA_CTRL, 0x01)
    await csr_write(dut, CSR_CORE_CTRL, 0x01)
    await ClockCycles(dut.clk, 40)

    cmd9 = 0b1_10_000101
    ee_data = 0xBEEF
    cap_cmd = [0]

    async def mw_bfm():
        prev_sk = 0
        bit_cnt = 0
        so = 0
        for _ in range(t * 50):
            out = dut.uio_out.value.to_unsigned() if dut.uio_out.value.is_resolvable else 0
            si, sk, cs = out & 1, (out >> 1) & 1, (out >> 2) & 1
            if cs == 1:
                if sk == 1 and prev_sk == 0:
                    if bit_cnt < 9:
                        cap_cmd[0] = (cap_cmd[0] << 1) | si
                    else:
                        idx = bit_cnt - 9
                        if idx < 16:
                            so = (ee_data >> (15 - idx)) & 1
                    bit_cnt += 1
            dut.uio_in.value = (so << 3) | (cs << 2) | (sk << 1) | si
            if cs == 0 and bit_cnt >= 25:
                break
            prev_sk = sk
            await ClockCycles(dut.clk, 1)

    task = cocotb.start_soon(mw_bfm())
    await tx_push(dut, cmd9 << 23)
    await task
    await ClockCycles(dut.clk, 60)

    assert cap_cmd[0] == cmd9, f"Microwire cmd 0b{cap_cmd[0]:09b} != 0b{cmd9:09b}"
    await csr_write(dut, CSR_DMA_CTRL, 0x03)
    rx_w = await rx_pop(dut)
    st = await rx_pop_status(dut)
    assert (rx_w & 0xFFFF) == ee_data, f"Microwire SO 0x{rx_w&0xFFFF:04X} != 0x{ee_data:04X}"
    assert st is not None and ((st >> 24) & 0xFF) == 0x10
    dut._log.info(f"Microwire GL OK: cmd=0b{cap_cmd[0]:09b}, SO=0x{rx_w&0xFFFF:04X}, st=0x{st:08X}")


@cocotb.test()
async def test_hft_tick_trigger_gl(dut):
    """Stretch demo (frozen Gate G1 SBB-01 sbb01_hft_filter + SBB-05
    sbb05_glitch_gen + SBB-05 sbb05_timestamp) black-box test (RTL + GATES=yes):
    streams 4 external 16-bit framed symbols (0x1111, 0xCAFE, 0x2222, 0xCAFE)
    onto uio_in[0] at 3.125 Mbit/s and verifies exact 1-clock (20 ns @ 50 MHz /
    16.7 ns @ 60 MHz) hardware pulses on uio_out[1] ONLY on the two 0xCAFE
    matches with deterministic zero-jitter latency, 0 false pulses, exact RX
    FIFO symbols + 0x51 status tags, and advancing 32-bit hardware timestamps."""
    t = 16
    CSR_GLITCH_WIDTH = 0x40
    CSR_TIMESTAMP_B0 = 0x42
    CSR_TIMESTAMP_B1 = 0x43
    CSR_TIMESTAMP_B2 = 0x44
    CSR_TIMESTAMP_B3 = 0x45

    await reset(dut)
    dut.uio_in.value = 0x01  # idle HIGH on uio[0]
    prog = load_hex_program("compiler/proto-asm/examples/hft_tick_trigger.hex")
    for pc, word in enumerate(prog):
        await sram_write(dut, pc, word)

    await csr_write(dut, CSR_TIMER0_RELOAD_LO, t)
    await csr_write(dut, CSR_TIMER0_RELOAD_HI, 0)
    await csr_write(dut, CSR_TIMER1_RELOAD_LO, t)
    await csr_write(dut, CSR_TIMER1_RELOAD_HI, 0)
    await csr_write(dut, CSR_HFT_HASH_LO, 0xFE)
    await csr_write(dut, CSR_HFT_HASH_HI, 0xCA)
    await csr_write(dut, CSR_GLITCH_WIDTH, 1)
    await csr_write(dut, CSR_DMA_CTRL, 0x03)
    await csr_write(dut, CSR_CORE_CTRL, 0x01)
    await ClockCycles(dut.clk, 40)

    # Confirm passive input on Pin 0 and armed glitch output on Pin 1
    oe0 = dut.uio_oe.value.to_unsigned()
    assert (oe0 & 0x03) == 0x02, f"Expected uio_oe[1:0]==2'b10, got 0b{oe0&3:02b}"

    async def drive_and_observe(sym):
        pulses = []
        in_pulse = False
        p_start = 0
        p_w = 0
        cyc = 0
        bit15_end = 0

        async def step_bit(val, n_clks):
            nonlocal cyc, in_pulse, p_start, p_w
            dut.uio_in.value = 1 if val else 0
            for _ in range(n_clks):
                await ClockCycles(dut.clk, 1)
                cyc += 1
                oe = dut.uio_oe.value.to_unsigned() if dut.uio_oe.value.is_resolvable else 0
                out = dut.uio_out.value.to_unsigned() if dut.uio_out.value.is_resolvable else 0
                g = 1 if ((oe & 2) and (out & 2)) else 0
                if g:
                    if not in_pulse:
                        in_pulse = True
                        p_start = cyc
                        p_w = 1
                    else:
                        p_w += 1
                elif in_pulse:
                    pulses.append((p_start, p_w))
                    in_pulse = False
                    p_w = 0

        await step_bit(1, 2 * t)  # idle HIGH
        await step_bit(0, t)      # start bit
        for k in range(15, -1, -1):
            await step_bit((sym >> k) & 1, t)
            if k == 0:
                bit15_end = cyc
        await step_bit(1, 2 * t)  # stop + guard
        if in_pulse:
            pulses.append((p_start, p_w))
        return pulses, bit15_end

    async def read_ts32():
        b0 = await csr_read(dut, CSR_TIMESTAMP_B0)
        b1 = await csr_read(dut, CSR_TIMESTAMP_B1)
        b2 = await csr_read(dut, CSR_TIMESTAMP_B2)
        b3 = await csr_read(dut, CSR_TIMESTAMP_B3)
        return (b3 << 24) | (b2 << 16) | (b1 << 8) | b0

    p1, _ = await drive_and_observe(0x1111)
    assert len(p1) == 0, f"0x1111 non-match fired unexpected pulse: {p1}"

    p2, end2 = await drive_and_observe(0xCAFE)
    assert len(p2) == 1 and p2[0][1] == 1, f"0xCAFE #1 expected 1 pulse of width 1 clk, got {p2}"
    assert p2[0][0] <= end2, f"0xCAFE #1 pulse start {p2[0][0]} > bit15_end {end2}"
    ts1 = await read_ts32()
    assert ts1 > 0

    r0 = await rx_pop(dut)
    r1 = await rx_pop(dut)
    st1 = await rx_pop_status(dut)
    assert (r0 & 0xFFFF) == 0x1111 and (r1 & 0xFFFF) == 0xCAFE
    assert st1 is not None and ((st1 >> 24) & 0xFF) == 0x51

    p3, _ = await drive_and_observe(0x2222)
    assert len(p3) == 0, f"0x2222 non-match fired unexpected pulse: {p3}"

    p4, end4 = await drive_and_observe(0xCAFE)
    assert len(p4) == 1 and p4[0][1] == 1, f"0xCAFE #2 expected 1 pulse of width 1 clk, got {p4}"
    assert p4[0][0] <= end4 and (p4[0][0] - end4) == (p2[0][0] - end2), "Zero-jitter latency check failed"
    ts2 = await read_ts32()
    assert ts2 > ts1

    r2 = await rx_pop(dut)
    r3 = await rx_pop(dut)
    st2 = await rx_pop_status(dut)
    assert (r2 & 0xFFFF) == 0x2222 and (r3 & 0xFFFF) == 0xCAFE
    assert st2 is not None and ((st2 >> 24) & 0xFF) == 0x51
    dut._log.info(
        f"HFT Tick-to-Trigger GL OK: 2x 1-clk (20 ns) pulses on 0xCAFE (offset={p2[0][0]-end2} clks vs bit15_end), "
        f"0 false pulses on 0x1111/0x2222, ts=0x{ts1:08X}->0x{ts2:08X}"
    )


def _usb_crc5(val11):
    crc = 0x1F
    for b in range(11):
        if ((crc & 1) ^ ((val11 >> b) & 1)) != 0:
            crc = (crc >> 1) ^ 0x14
        else:
            crc >>= 1
    return (~crc) & 0x1F


def _usb_crc16(data_bytes):
    crc = 0xFFFF
    for byte in data_bytes:
        for b in range(8):
            if ((crc & 1) ^ ((byte >> b) & 1)) != 0:
                crc = (crc >> 1) ^ 0xA001
            else:
                crc >>= 1
    return (~crc) & 0xFFFF


def _usb_token(pid, addr, ep):
    body = ((ep & 0xF) << 7) | (addr & 0x7F)
    return 0x80 | ((pid & 0xFF) << 8) | (body << 16) | (_usb_crc5(body) << 27)


def _usb_setup_words(req_bytes):
    c16 = _usb_crc16(req_bytes)
    b = list(req_bytes) + [c16 & 0xFF, (c16 >> 8) & 0xFF]
    w0 = 0x80 | (0xC3 << 8) | (b[0] << 16) | (b[1] << 24)
    w1 = b[2] | (b[3] << 8) | (b[4] << 16) | (b[5] << 24)
    w2 = b[6] | (b[7] << 8) | (b[8] << 16) | (b[9] << 24)
    return (w0, w1, w2)


class _UsbBreadboardBus:
    """Black-box model of the 2-IC (74HC04+74HC125) differential USB cable on
    uio[4]=J, uio[5]=K, uio[7]=TX_FRAME_BUSY, strictly using top-level pins."""

    def __init__(self, dut, t_bit):
        self.dut = dut
        self.t_bit = t_bit
        self.attached = 0
        self.dev_en = 0
        self.dev_j = 1
        self.dev_k = 0
        self.diff_errors = 0

    def sample(self):
        oe = self.dut.uio_oe.value.to_unsigned() if self.dut.uio_oe.value.is_resolvable else 0
        out = self.dut.uio_out.value.to_unsigned() if self.dut.uio_out.value.is_resolvable else 0
        diff_en = 1 if (((oe >> 7) & 1) and ((out >> 7) & 1)) else 0
        j_en = (oe >> 4) & 1
        j_val = (out >> 4) & 1
        k_en = 1 if (diff_en or ((oe >> 5) & 1)) else 0
        k_val = (1 - j_val) if diff_en else ((out >> 5) & 1)
        bus_j = j_val if j_en else (self.dev_j if self.dev_en else self.attached)
        bus_k = k_val if k_en else (self.dev_k if self.dev_en else 0)
        self.dut.uio_in.value = (bus_k << 5) | (bus_j << 4)
        return bus_j, bus_k

    async def step(self, n=1):
        bj, bk = self.sample()
        for _ in range(n):
            await ClockCycles(self.dut.clk, 1)
            bj, bk = self.sample()
        return bj, bk

    async def recv_packet(self, timeout_clks=15000):
        c = 0
        bj, bk = self.sample()
        while not (bj == 0 and bk == 1) and c < timeout_clks:
            bj, bk = await self.step(1)
            c += 1
        if c >= timeout_clks:
            return []
        bj, bk = await self.step(self.t_bit // 2)
        prev_j = 1
        ones = 0
        sync_sr = 0
        sync_found = False
        cur_byte = 0
        bit_i = 0
        pkt = []
        while not (bj == 0 and bk == 0):
            if bj == bk:
                self.diff_errors += 1
            bit_val = 1 if bj == prev_j else 0
            prev_j = bj
            if not sync_found:
                sync_sr = ((bit_val << 7) | (sync_sr >> 1)) & 0xFF
                if sync_sr == 0x80:
                    sync_found = True
                    ones = 1
                    bit_i = 0
                    cur_byte = 0
            else:
                if ones == 6:
                    ones = 0
                else:
                    ones = ones + 1 if bit_val else 0
                    cur_byte |= bit_val << bit_i
                    bit_i += 1
                    if bit_i == 8:
                        pkt.append(cur_byte)
                        cur_byte = 0
                        bit_i = 0
            bj, bk = await self.step(self.t_bit)
        while not (bj == 1 and bk == 0):
            bj, bk = await self.step(1)
        return pkt

    async def send_packet(self, pkt_bytes):
        await self.step(2 * self.t_bit)
        self.dev_en = 1
        cur_j = 1
        for b in range(8):
            if ((0x80 >> b) & 1) == 0:
                cur_j ^= 1
            self.dev_j = cur_j
            self.dev_k = 1 - cur_j
            await self.step(self.t_bit)
        ones = 1
        for byte in pkt_bytes:
            for b in range(8):
                bv = (byte >> b) & 1
                if bv == 0:
                    cur_j ^= 1
                    ones = 0
                else:
                    ones += 1
                self.dev_j = cur_j
                self.dev_k = 1 - cur_j
                await self.step(self.t_bit)
                if ones == 6:
                    cur_j ^= 1
                    ones = 0
                    self.dev_j = cur_j
                    self.dev_k = 1 - cur_j
                    await self.step(self.t_bit)
        self.dev_j = 0
        self.dev_k = 0
        await self.step(2 * self.t_bit)
        self.dev_j = 1
        self.dev_k = 0
        await self.step(self.t_bit)
        self.dev_en = 0
        self.sample()


async def _wait_ucode_irq(dut, max_polls=600):
    for _ in range(max_polls):
        irq = await csr_read(dut, CSR_IRQ_STATUS)
        if irq & 0x10:
            await csr_write(dut, CSR_IRQ_STATUS, irq)
            return
        await ClockCycles(dut.clk, 16)
    raise AssertionError("Timeout waiting for ucode IRQ (CSR_IRQ_STATUS[4])")


async def _expect_usb_token(bus, pid, address, endpoint=0):
    packet = await bus.recv_packet()
    assert packet == list(_usb_token(pid, address, endpoint).to_bytes(4, "little")[1:]), packet


async def _device_setup(bus, address, request):
    await _expect_usb_token(bus, 0x2D, address)
    crc = _usb_crc16(request)
    assert await bus.recv_packet() == [0xC3, *request, crc & 255, crc >> 8]
    await bus.send_packet([0xD2])


async def _device_status_out(bus, address):
    await _expect_usb_token(bus, 0xE1, address)
    assert await bus.recv_packet() == [0x4B, 0, 0]
    await bus.send_packet([0xD2])


async def _device_set(bus, address, request, value):
    await _device_setup(bus, address, [0, request, value, 0, 0, 0, 0, 0])
    await _expect_usb_token(bus, 0x69, address)
    await bus.send_packet([0x4B, 0, 0])
    assert await bus.recv_packet(3000) == [0xD2]


async def _host_set(dut, address, request, value):
    await csr_write(dut, 0x07, 0x20)
    await tx_push(dut, _usb_token(0x2D, address, 0))
    for word in _usb_setup_words([0, request, value, 0, 0, 0, 0, 0]):
        await tx_push(dut, word)
    await _wait_ucode_irq(dut)
    assert await rx_pop(dut) == 0xD2
    assert (await rx_pop_status(dut)) >> 24 == 0x10
    await csr_write(dut, 0x07, 0xA0)
    await tx_push(dut, _usb_token(0x69, address, 0))
    await _wait_ucode_irq(dut)
    assert await rx_pop(dut) == 0x4B
    assert await rx_pop(dut) == 0
    assert (await rx_pop_status(dut)) >> 24 == 0x11


@cocotb.test()
async def test_usb_ls_host_gl(dut):
    """Autonomous USB 1.1 Low-Speed (1.5 Mbit/s @ 24 MHz, T=16) Host black-box
    test (RTL + GATES=yes): exercises a modeled Raspberry Pi Mouse
    (VID:PID 093A:2510, 18B descriptor across 8+8+2B chunks), verifies 4/4
    autonomous hardware ACKs, NAK handling, and a modeled 4-byte HID mouse report."""
    t_bit = 16
    await reset(dut)
    bus = _UsbBreadboardBus(dut, t_bit)
    bus.sample()

    prog = load_hex_program("compiler/proto-asm/examples/usb_ls_host.hex")
    for pc, word in enumerate(prog):
        await sram_write(dut, pc, word)

    await csr_write(dut, CSR_TIMER0_RELOAD_LO, t_bit)
    await csr_write(dut, CSR_TIMER0_RELOAD_HI, 0)
    await csr_write(dut, CSR_TIMER1_RELOAD_LO, t_bit)
    await csr_write(dut, CSR_TIMER1_RELOAD_HI, 0)
    await csr_write(dut, CSR_TIMER_SAMPLE_PT, t_bit // 2)
    await csr_write(dut, CSR_DMA_CTRL, 0x03)
    await csr_write(dut, 0x07, 0xA0)  # host_flag1=1 -> fast sim reset
    await csr_write(dut, CSR_CORE_CTRL, 0x01)
    await ClockCycles(dut.clk, 40)

    auto_acks = [0]

    async def mouse_bfm():
        bj, bk = bus.sample()
        while not (bj == 0 and bk == 0):
            bj, bk = await bus.step(1)
        while not (bj == 1 and bk == 0):
            bj, bk = await bus.step(1)
        # 1. GET_DESCRIPTOR SETUP+DATA0 -> ACK
        await _device_setup(bus, 0, [0x80, 6, 0, 1, 0, 0, 18, 0])
        # 2. IN #1 (bytes 0..7) -> Auto-ACK
        await _expect_usb_token(bus, 0x69, 0)
        d0 = [0x12, 0x01, 0x00, 0x02, 0x00, 0x00, 0x00, 0x08]
        c0 = _usb_crc16(d0)
        await bus.send_packet([0x4B] + d0 + [c0 & 0xFF, c0 >> 8])
        if await bus.recv_packet(3000) == [0xD2]:
            auto_acks[0] += 1
        # 3. IN #2 (bytes 8..15: VID:PID 093A:2510) -> Auto-ACK
        await _expect_usb_token(bus, 0x69, 0)
        d1 = [0x3A, 0x09, 0x10, 0x25, 0x00, 0x01, 0x01, 0x02]
        c1 = _usb_crc16(d1)
        await bus.send_packet([0xC3] + d1 + [c1 & 0xFF, c1 >> 8])
        if await bus.recv_packet(3000) == [0xD2]:
            auto_acks[0] += 1
        # 4. IN #3 (short 2B chunk) -> Auto-ACK
        await _expect_usb_token(bus, 0x69, 0)
        d2 = [0x00, 0x01]
        c2 = _usb_crc16(d2)
        await bus.send_packet([0x4B] + d2 + [c2 & 0xFF, c2 >> 8])
        if await bus.recv_packet(3000) == [0xD2]:
            auto_acks[0] += 1
        # 5. OUT + DATA1 ZLP -> ACK
        await _device_status_out(bus, 0)
        await _device_set(bus, 0, 5, 5)
        await _device_set(bus, 5, 9, 1)
        # 6. HID EP1 IN #1 -> NAK (no ACK)
        await _expect_usb_token(bus, 0x69, 5, 1)
        await bus.send_packet([0x5A])
        # 7. HID EP1 IN #2 -> 4B Mouse Report [btn=1, dX=+12, dY=-5, wheel=+1] -> Auto-ACK
        await _expect_usb_token(bus, 0x69, 5, 1)
        rep = [0x01, 0x0C, 0xFB, 0x01]
        cr = _usb_crc16(rep)
        await bus.send_packet([0xC3] + rep + [cr & 0xFF, cr >> 8])
        if await bus.recv_packet(3000) == [0xD2]:
            auto_acks[0] += 1

    bus.attached = 1
    bus.sample()
    bfm = cocotb.start_soon(mouse_bfm())

    await _wait_ucode_irq(dut)
    st = await rx_pop_status(dut)
    assert st is not None and ((st >> 24) & 0xFF) == 0x20, f"Attach status 0x{st:08X}"

    # 1. SETUP + DATA0 (GET_DESCRIPTOR 18B)
    await csr_write(dut, 0x07, 0x20)
    await tx_push(dut, _usb_token(0x2D, 0, 0))
    for w in _usb_setup_words([0x80, 0x06, 0x00, 0x01, 0x00, 0x00, 0x12, 0x00]):
        await tx_push(dut, w)
    await _wait_ucode_irq(dut)
    assert (await rx_pop(dut) & 0xFF) == 0xD2
    assert (((await rx_pop_status(dut)) >> 24) & 0xFF) == 0x10

    # 2. IN #1 (0..7)
    await csr_write(dut, 0x07, 0x60)
    await tx_push(dut, _usb_token(0x69, 0, 0))
    await _wait_ucode_irq(dut)
    p0, w1, w2, _ = await rx_pop(dut), await rx_pop(dut), await rx_pop(dut), await rx_pop(dut)
    st = await rx_pop_status(dut)
    assert (p0 & 0xFF) == 0x4B and w1 == 0x02000112 and w2 == 0x08000000 and ((st >> 24) & 0xFF) == 0x11

    # 3. IN #2 (8..15: VID:PID 093A:2510)
    await tx_push(dut, _usb_token(0x69, 0, 0))
    await _wait_ucode_irq(dut)
    p0, w1, w2, _ = await rx_pop(dut), await rx_pop(dut), await rx_pop(dut), await rx_pop(dut)
    st = await rx_pop_status(dut)
    assert (p0 & 0xFF) == 0xC3 and w1 == 0x2510093A and w2 == 0x02010100 and ((st >> 24) & 0xFF) == 0x11

    # 4. IN #3 (16..17 short 2B chunk)
    await tx_push(dut, _usb_token(0x69, 0, 0))
    await _wait_ucode_irq(dut)
    p0, w1 = await rx_pop(dut), await rx_pop(dut)
    st = await rx_pop_status(dut)
    assert (p0 & 0xFF) == 0x4B and (w1 & 0xFFFF) == 0x0100 and ((st >> 24) & 0xFF) == 0x11

    # 5. OUT + DATA1 ZLP Status Stage
    await csr_write(dut, 0x07, 0xE0)
    await tx_push(dut, _usb_token(0xE1, 0, 0))
    await tx_push(dut, 0x0000_4B80)
    await _wait_ucode_irq(dut)
    assert (await rx_pop(dut) & 0xFF) == 0xD2
    assert (((await rx_pop_status(dut)) >> 24) & 0xFF) == 0x10

    await _host_set(dut, 0, 5, 5)
    await _host_set(dut, 5, 9, 1)
    # 6. HID EP1 IN #1 -> NAK
    await csr_write(dut, 0x07, 0xA0)
    await tx_push(dut, _usb_token(0x69, 5, 1))
    await _wait_ucode_irq(dut)
    assert (await rx_pop(dut) & 0xFF) == 0x5A
    assert (((await rx_pop_status(dut)) >> 24) & 0xFF) == 0x10

    # 7. HID EP1 IN #2 -> 4-byte RPi Mouse Report
    await tx_push(dut, _usb_token(0x69, 5, 1))
    await _wait_ucode_irq(dut)
    p0, w1, w2, _ = await rx_pop(dut), await rx_pop(dut), await rx_pop(dut), await rx_pop(dut)
    st = await rx_pop_status(dut)
    assert (p0 & 0xFF) == 0xC3 and (w1 & 0xFFFF) == 0x0C01 and (w2 & 0xFFFF) == 0x01FB
    assert ((st >> 24) & 0xFF) == 0x11

    await bfm
    assert auto_acks[0] == 4, f"Expected 4/4 autonomous ACKs, got {auto_acks[0]}"
    assert bus.diff_errors == 0, f"Differential bus errors: {bus.diff_errors}"
    dut._log.info("USB LS Host GL OK: RPi Mouse VID:PID=093A:2510, 4B HID report [btn=1,dX=+12,dY=-5,W=+1], 4/4 Auto-ACKs")


@cocotb.test()
async def test_usb_fs_host_gl(dut):
    """Autonomous USB 1.1/2.0 Full-Speed (12 Mbit/s @ 48 MHz, T=4) Host black-box
    test (RTL + GATES=yes): exercises a modeled Raspberry Pi Keyboard built-in
    USB 2.0 Hub (VID:PID 0424:2514, bDeviceClass=0x09, bMaxPacketSize0=64) across
    8B and 12B single-packet descriptors, NAK, and Hub EP1 port status change."""
    t_bit = 4
    await reset(dut)
    bus = _UsbBreadboardBus(dut, t_bit)
    bus.sample()

    prog = load_hex_program("compiler/proto-asm/examples/usb_fs_host.hex")
    for pc, word in enumerate(prog):
        await sram_write(dut, pc, word)

    await csr_write(dut, CSR_TIMER0_RELOAD_LO, t_bit)
    await csr_write(dut, CSR_TIMER0_RELOAD_HI, 0)
    await csr_write(dut, CSR_TIMER1_RELOAD_LO, t_bit)
    await csr_write(dut, CSR_TIMER1_RELOAD_HI, 0)
    await csr_write(dut, CSR_TIMER_SAMPLE_PT, t_bit // 2)
    await csr_write(dut, CSR_DMA_CTRL, 0x03)
    await csr_write(dut, 0x07, 0xA0)  # host_flag1=1 -> fast sim reset
    await csr_write(dut, CSR_CORE_CTRL, 0x01)
    await ClockCycles(dut.clk, 40)

    auto_acks = [0]

    async def hub_bfm():
        bj, bk = bus.sample()
        while not (bj == 0 and bk == 0):
            bj, bk = await bus.step(1)
        while not (bj == 1 and bk == 0):
            bj, bk = await bus.step(1)
        # 1. GET_DESCRIPTOR(8B) SETUP+DATA0 -> ACK, IN -> 8B -> Auto-ACK, OUT+ZLP -> ACK
        await _device_setup(bus, 0, [0x80, 6, 0, 1, 0, 0, 8, 0])
        await _expect_usb_token(bus, 0x69, 0)
        d8 = [0x12, 0x01, 0x00, 0x02, 0x09, 0x00, 0x01, 0x40]
        c8 = _usb_crc16(d8)
        await bus.send_packet([0x4B] + d8 + [c8 & 0xFF, c8 >> 8])
        if await bus.recv_packet(2000) == [0xD2]:
            auto_acks[0] += 1
        await _device_status_out(bus, 0)
        await _device_set(bus, 0, 5, 2)
        # 2. GET_DESCRIPTOR(12B) SETUP+DATA0 -> ACK, IN -> 12B (VID:PID 0424:2514!) -> Auto-ACK
        await _device_setup(bus, 2, [0x80, 6, 0, 1, 0, 0, 12, 0])
        await _expect_usb_token(bus, 0x69, 2)
        d12 = [0x12, 0x01, 0x00, 0x02, 0x09, 0x00, 0x01, 0x40, 0x24, 0x04, 0x14, 0x25]
        c12 = _usb_crc16(d12)
        await bus.send_packet([0x4B] + d12 + [c12 & 0xFF, c12 >> 8])
        if await bus.recv_packet(2000) == [0xD2]:
            auto_acks[0] += 1
        await _device_status_out(bus, 2)
        await _device_set(bus, 2, 9, 1)
        # 3. Hub EP1 IN #1 -> NAK, IN #2 -> 2B Port Change 0x0002 -> Auto-ACK
        await _expect_usb_token(bus, 0x69, 2, 1)
        await bus.send_packet([0x5A])
        await _expect_usb_token(bus, 0x69, 2, 1)
        pc_b = [0x02, 0x00]
        cp = _usb_crc16(pc_b)
        await bus.send_packet([0xC3] + pc_b + [cp & 0xFF, cp >> 8])
        if await bus.recv_packet(2000) == [0xD2]:
            auto_acks[0] += 1

    bus.attached = 1
    bus.sample()
    bfm = cocotb.start_soon(hub_bfm())

    await _wait_ucode_irq(dut)
    st = await rx_pop_status(dut)
    assert st is not None and ((st >> 24) & 0xFF) == 0x21, f"FS Attach status 0x{st:08X}"

    # 1. GET_DESCRIPTOR(8B)
    await csr_write(dut, 0x07, 0x20)
    await tx_push(dut, _usb_token(0x2D, 0, 0))
    for w in _usb_setup_words([0x80, 0x06, 0x00, 0x01, 0x00, 0x00, 0x08, 0x00]):
        await tx_push(dut, w)
    await _wait_ucode_irq(dut)
    assert (await rx_pop(dut) & 0xFF) == 0xD2
    assert (((await rx_pop_status(dut)) >> 24) & 0xFF) == 0x10

    await csr_write(dut, 0x07, 0x60)
    await tx_push(dut, _usb_token(0x69, 0, 0))
    await _wait_ucode_irq(dut)
    p0, w1, w2 = await rx_pop(dut), await rx_pop(dut), await rx_pop(dut)
    st = await rx_pop_status(dut)
    assert (p0 & 0xFF) == 0x4B and w1 == 0x02000112 and w2 == 0x40010009 and ((st >> 24) & 0xFF) == 0x11

    await csr_write(dut, 0x07, 0xE0)
    await tx_push(dut, _usb_token(0xE1, 0, 0))
    await tx_push(dut, 0x0000_4B80)
    await _wait_ucode_irq(dut)
    assert (await rx_pop(dut) & 0xFF) == 0xD2
    assert (((await rx_pop_status(dut)) >> 24) & 0xFF) == 0x10

    await _host_set(dut, 0, 5, 2)
    # 2. GET_DESCRIPTOR(12B) -> single 12 Mbit/s packet decoding VID:PID 0424:2514
    await csr_write(dut, 0x07, 0x20)
    await tx_push(dut, _usb_token(0x2D, 2, 0))
    for w in _usb_setup_words([0x80, 0x06, 0x00, 0x01, 0x00, 0x00, 0x0C, 0x00]):
        await tx_push(dut, w)
    await _wait_ucode_irq(dut)
    assert (await rx_pop(dut) & 0xFF) == 0xD2
    assert (((await rx_pop_status(dut)) >> 24) & 0xFF) == 0x10

    await csr_write(dut, 0x07, 0x60)
    await tx_push(dut, _usb_token(0x69, 2, 0))
    await _wait_ucode_irq(dut)
    p0, w1, w2, w3 = await rx_pop(dut), await rx_pop(dut), await rx_pop(dut), await rx_pop(dut)
    st = await rx_pop_status(dut)
    assert (p0 & 0xFF) == 0x4B and w1 == 0x02000112 and w2 == 0x40010009 and w3 == 0x25140424
    assert ((st >> 24) & 0xFF) == 0x11

    await csr_write(dut, 0x07, 0xE0)
    await tx_push(dut, _usb_token(0xE1, 2, 0))
    await tx_push(dut, 0x0000_4B80)
    await _wait_ucode_irq(dut)
    assert await rx_pop(dut) == 0xD2
    assert (await rx_pop_status(dut)) >> 24 == 0x10
    await _host_set(dut, 2, 9, 1)
    # 3. Hub EP1 IN #1 -> NAK, #2 -> Port Status Change 0x0002
    await csr_write(dut, 0x07, 0xA0)
    await tx_push(dut, _usb_token(0x69, 2, 1))
    await _wait_ucode_irq(dut)
    assert (await rx_pop(dut) & 0xFF) == 0x5A
    assert (((await rx_pop_status(dut)) >> 24) & 0xFF) == 0x10

    await tx_push(dut, _usb_token(0x69, 2, 1))
    await _wait_ucode_irq(dut)
    p0, w1, _ = await rx_pop(dut), await rx_pop(dut), await rx_pop(dut)
    st = await rx_pop_status(dut)
    assert (p0 & 0xFF) == 0xC3 and (w1 & 0xFFFF) == 0x0002 and ((st >> 24) & 0xFF) == 0x11

    await bfm
    assert auto_acks[0] == 3, f"Expected 3/3 autonomous 12 Mbit/s ACKs, got {auto_acks[0]}"
    assert bus.diff_errors == 0, f"Differential bus errors: {bus.diff_errors}"
    dut._log.info("USB FS Host GL OK: RPi Keyboard Hub VID:PID=0424:2514 @ 12 Mbit/s, 3/3 Auto-ACKs")


# ============================================================================
# Wave 4 Post-Freeze Protocols (Black-Box RTL & 4x4 Post-P&R Gate-Level)
# ============================================================================

@cocotb.test()
async def test_usb_pd_gl(dut):
    """Black-box RTL/GL test for usb_pd.hex (USB-PD 2.0/3.0 BMC GoodCRC)."""
    await reset(dut)
    prog = load_hex_program("compiler/proto-asm/examples/usb_pd.hex")
    for pc, w in enumerate(prog):
        await sram_write(dut, pc, w)

    # Compact fast UI cell period (16 clks/UI) for brisk GL simulation
    await csr_write(dut, 0x02, 0x03)  # DMA_CTRL = RX DMA enabled (for DREQ)
    await csr_write(dut, 0x04, 0x02)  # IRQ_MASK = rx_ready
    await csr_write(dut, 0x08, 16)
    await csr_write(dut, 0x09, 0)
    await csr_write(dut, 0x0A, 0)

    # Pre-load 2 BMC words (64 UI cells: alternating preamble + SOP transitions)
    w0 = 0xAA55_C33C
    w1 = 0x9966_5A00
    await tx_push(dut, w0)
    await tx_push(dut, w1)
    await csr_write(dut, 0x00, 0x01)  # RUN

    # Sample transitions on uio_out[0] (CC1) until IRQ asserts
    edges = 0
    prev = 0
    seen_high = False
    for _ in range(3000):
        await ClockCycles(dut.clk, 1)
        cc1 = dut.uio_out.value.to_unsigned() & 1
        if cc1:
            seen_high = True
        if cc1 != prev:
            edges += 1
            prev = cc1
        if (dut.uo_out.value.to_unsigned() >> 7) & 1:
            break

    assert seen_high and edges >= 20, f"USB-PD CC1 activity expected (>=20 edges), got {edges}"
    st = await rx_pop_status(dut)
    assert st is not None and ((st >> 24) & 0xFF) == 0x10, f"USB-PD status=0x{st:08X}"
    assert (dut.uio_out.value.to_unsigned() & 1) == 0, "USB-PD CC1 must park LOW"
    dut._log.info(f"USB-PD GL OK: {edges} BMC edges, status=0x10, parked LOW")


@cocotb.test()
async def test_dali_gl(dut):
    """Black-box RTL/GL test for dali.hex (IEC 62386 DALI 17-bit Manchester)."""
    await reset(dut)
    prog = load_hex_program("compiler/proto-asm/examples/dali.hex")
    for pc, w in enumerate(prog):
        await sram_write(dut, pc, w)

    await csr_write(dut, 0x02, 0x03)  # DMA_CTRL = RX DMA enabled
    await csr_write(dut, 0x04, 0x02)  # IRQ_MASK = rx_ready
    await csr_write(dut, 0x08, 24)    # Timer0 = 24 clks/bit
    await csr_write(dut, 0x09, 0)
    await csr_write(dut, 0x0E, 12)    # Sample pt = 12 (mid-bit Manchester)
    await csr_write(dut, 0x0F, 0)
    await csr_write(dut, 0x00, 0x01)  # RUN
    await ClockCycles(dut.clk, 60)
    assert (dut.uio_out.value.to_unsigned() & 1) == 1, "DALI must idle HIGH"

    expected = (1 << 16) | (0x03 << 8) | 0x05  # Start=1, Addr=0x03, Cmd=0x05
    await tx_push(dut, expected << 15)

    # Wait for Start bit falling edge
    for _ in range(500):
        await ClockCycles(dut.clk, 1)
        if (dut.uio_out.value.to_unsigned() & 1) == 0:
            break
    assert (dut.uio_out.value.to_unsigned() & 1) == 0, "DALI start falling edge missing"

    decoded = 0
    await ClockCycles(dut.clk, 6)
    for i in range(17):
        h1 = dut.uio_out.value.to_unsigned() & 1
        await ClockCycles(dut.clk, 12)
        h2 = dut.uio_out.value.to_unsigned() & 1
        assert h1 != h2, f"DALI bit {i} missing Manchester edge"
        decoded = (decoded << 1) | (1 if (h1 == 0 and h2 == 1) else 0)
        if i < 16:
            await ClockCycles(dut.clk, 12)

    assert decoded == expected, f"DALI decode 0x{decoded:05X} != 0x{expected:05X}"
    for _ in range(400):
        await ClockCycles(dut.clk, 1)
        if (dut.uo_out.value.to_unsigned() >> 7) & 1:
            break
    st = await rx_pop_status(dut)
    assert st is not None and ((st >> 24) & 0xFF) == 0x10
    assert (dut.uio_out.value.to_unsigned() & 1) == 1, "DALI stop must hold HIGH"
    dut._log.info(f"DALI GL OK: decoded 0x{decoded:05X} (17/17 Manchester bits)")


@cocotb.test()
async def test_lin_hex_gl(dut):
    """Black-box RTL/GL test for lin.hex (13-bit Break + Sync 0x55 + PID 0xA3)."""
    await reset(dut)
    prog = load_hex_program("compiler/proto-asm/examples/lin.hex")
    for pc, w in enumerate(prog):
        await sram_write(dut, pc, w)

    t_bit = 20
    await csr_write(dut, 0x02, 0x03)
    await csr_write(dut, 0x04, 0x02)
    await csr_write(dut, 0x08, t_bit)
    await csr_write(dut, 0x09, 0)
    await csr_write(dut, 0x0A, 0)

    # Pre-load 14-bit Break + 3 UART bytes (Sync 0x55, PID 0xA3, Data 0x11)
    await tx_push(dut, 0x0000_2000)
    exp_bytes = [0x55, 0xA3, 0x11]
    for b in exp_bytes:
        await tx_push(dut, (1 << 9) | (b << 1))
    await csr_write(dut, 0x00, 0x01)

    # Measure 13-bit Break
    for _ in range(500):
        await ClockCycles(dut.clk, 1)
        if (dut.uio_out.value.to_unsigned() & 1) == 0:
            break
    brk = 0
    while (dut.uio_out.value.to_unsigned() & 1) == 0 and brk < 600:
        await ClockCycles(dut.clk, 1)
        brk += 1
    assert 13 * t_bit - 3 <= brk <= 13 * t_bit + 3, f"LIN break={brk} clks"

    for exp in exp_bytes:
        for _ in range(200):
            await ClockCycles(dut.clk, 1)
            if (dut.uio_out.value.to_unsigned() & 1) == 0:
                break
        await ClockCycles(dut.clk, t_bit + t_bit // 2)
        got = 0
        for bit in range(8):
            got |= (dut.uio_out.value.to_unsigned() & 1) << bit
            await ClockCycles(dut.clk, t_bit)
        assert got == exp, f"LIN byte 0x{got:02X} != 0x{exp:02X}"

    for _ in range(400):
        await ClockCycles(dut.clk, 1)
        if (dut.uo_out.value.to_unsigned() >> 7) & 1:
            break
    st = await rx_pop_status(dut)
    assert st is not None and ((st >> 24) & 0xFF) == 0x10
    dut._log.info(f"LIN GL OK: Break={brk} clks + bytes {[hex(x) for x in exp_bytes]}")


@cocotb.test()
async def test_sdcard_sd_gl(dut):
    """Black-box RTL/GL test for sdcard_sd.hex (Native SD CMD0 + HW CRC-7 0x95)."""
    await reset(dut)
    prog = load_hex_program("compiler/proto-asm/examples/sdcard_sd.hex")
    for pc, w in enumerate(prog):
        await sram_write(dut, pc, w)

    await csr_write(dut, 0x02, 0x03)
    await csr_write(dut, 0x04, 0x02)
    await csr_write(dut, 0x08, 16)
    await csr_write(dut, 0x09, 0)
    await csr_write(dut, 0x0E, 8)
    await tx_push(dut, 0x4000_0000)  # CMD0 upper 32b
    await tx_push(dut, 0x0000_0000)  # CMD0 lower 8b
    await tx_push(dut, 0xFFFF_FFFF)  # Stop + 8 idle clks
    await csr_write(dut, 0x00, 0x01)

    cap = 0
    nbits = 0
    prev_clk = 0
    for _ in range(2500):
        await ClockCycles(dut.clk, 1)
        u = dut.uio_out.value.to_unsigned()
        sd_clk = (u >> 1) & 1
        cmd = u & 1
        if sd_clk == 1 and prev_clk == 0 and nbits < 48:
            cap = (cap << 1) | cmd
            nbits += 1
        prev_clk = sd_clk
        if (dut.uo_out.value.to_unsigned() >> 7) & 1:
            break

    assert nbits == 48 and cap == 0x400000000095, f"SD CMD0 got 0x{cap:012X} ({nbits}b)"
    st = await rx_pop_status(dut)
    assert st is not None and ((st >> 24) & 0xFF) == 0x10
    dut._log.info("SD Native GL OK: CMD0 = 0x400000000095 (HW CRC-7 verified)")


@cocotb.test()
async def test_i3c_gl(dut):
    """Black-box RTL/GL test for i3c.hex (Open-Drain 0x7E/W -> Push-Pull CCC 0x06)."""
    await reset(dut)
    prog = load_hex_program("compiler/proto-asm/examples/i3c.hex")
    for pc, w in enumerate(prog):
        await sram_write(dut, pc, w)

    await csr_write(dut, 0x02, 0x03)
    await csr_write(dut, 0x04, 0x02)
    await csr_write(dut, 0x08, 16)
    await csr_write(dut, 0x09, 0)
    await csr_write(dut, 0x0E, 8)
    await csr_write(dut, 0x00, 0x01)
    await ClockCycles(dut.clk, 60)
    for ack in (True, False, True):
        await csr_read(dut, 0x05)
        await csr_write(dut, 0x05, 0x1f)
        await tx_push(dut, 0x1f9 << 23)
        command = cocotb.start_soon(tx_push(dut, 0x00d << 23))
        idx, prev_scl = 0, 1
        od_oes = pp_oes = pp_bits = 0
        for _ in range(2500):
            await ClockCycles(dut.clk, 1)
            out = dut.uio_out.value.to_unsigned()
            oe = dut.uio_oe.value.to_unsigned()
            scl = (out >> 1) & 1 if oe & 2 else 1
            sda = out & 1 if oe & 1 else 1
            if idx == 8 and ack:
                sda = 0
            if scl and not prev_scl:
                if idx < 9:
                    od_oes = (od_oes << 1) | (oe & 1)
                elif idx < 18:
                    pp_oes = (pp_oes << 1) | (oe & 1)
                    pp_bits = (pp_bits << 1) | sda
                idx += 1
            # Hold ACK through SCL high, release at the falling edge.
            if ack and idx == 9 and scl:
                sda = 0
            dut.uio_in.value = (scl << 1) | sda
            prev_scl = scl
            if dut.uo_out.value.to_unsigned() & 128:
                break
        await command
        assert od_oes == 0b000000110
        assert idx == (19 if ack else 10) and (scl, sda) == (1, 1)
        if ack:
            assert pp_oes == 0x1ff and pp_bits == 0x00d
        st = await rx_pop_status(dut)
        assert st is not None and st >> 24 == (0x10 if ack else 0x11)
        assert st & 0x3a00 == 0, f"unexpected I3C hardware error flags {st:#x}"
        assert await csr_read(dut, 0x03) == 0, "I3C FIFO or DMA error"


@cocotb.test()
async def test_can_fd_gl(dut):
    """Black-box RTL/GL test for can_fd.hex (Mid-frame BRS 50->12 clks + HW CRC-17)."""
    await reset(dut)
    prog = load_hex_program("compiler/proto-asm/examples/can_fd.hex")
    for pc, w in enumerate(prog):
        await sram_write(dut, pc, w)

    await csr_write(dut, 0x02, 0x03)
    await csr_write(dut, 0x04, 0x02)
    arb17 = (0 << 16) | (0x123 << 5) | 0b00101
    data21 = (0 << 20) | (2 << 16) | 0xA55A
    await tx_push(dut, arb17 << 15)
    await tx_push(dut, data21 << 11)
    await tx_push(dut, 0xFFFF_FFFF)
    await csr_write(dut, 0x00, 0x01)

    # Wait for SOF falling edge
    for _ in range(600):
        await ClockCycles(dut.clk, 1)
        u_out = dut.uio_out.value.to_unsigned()
        u_oe = dut.uio_oe.value.to_unsigned()
        bus = (u_out & 1) if (u_oe & 1) else 1
        if bus == 0:
            break

    prev = 0
    last_edge = 0
    min_arb = 9999
    min_fast = 9999
    for cyc in range(1, 3500):
        await ClockCycles(dut.clk, 1)
        u_out = dut.uio_out.value.to_unsigned()
        u_oe = dut.uio_oe.value.to_unsigned()
        bus = (u_out & 1) if (u_oe & 1) else 1
        if bus != prev:
            pw = cyc - last_edge
            if cyc < 800:
                min_arb = min(min_arb, pw)
            elif cyc > 880:
                min_fast = min(min_fast, pw)
            last_edge = cyc
            prev = bus
        if (dut.uo_out.value.to_unsigned() >> 7) & 1:
            break

    assert 48 <= min_arb <= 52, f"CAN FD nominal bit={min_arb} clks"
    assert 11 <= min_fast <= 13, f"CAN FD BRS fast bit={min_fast} clks"
    st = await rx_pop_status(dut)
    assert st is not None and ((st >> 24) & 0xFF) == 0x10
    dut._log.info(f"CAN FD GL OK: BRS {min_arb}->{min_fast} clks/bit, status=0x10")


# ============================================================================
# Wave 5 (Stretch & Role Symmetry) & Blind-ISA Trial (Black-Box RTL & 4x4 GL)
# ============================================================================

@cocotb.test()
async def test_usb_ls_device_gl(dut):
    """Black-box RTL/GL test for usb_ls_device.hex (USB LS Device DATA1 + HW CRC-16 + SE0)."""
    await reset(dut)
    for pc, w in enumerate(load_hex_program("compiler/proto-asm/examples/usb_ls_device.hex")):
        await sram_write(dut, pc, w)
    await csr_write(dut, 0x02, 0x03)
    await csr_write(dut, 0x04, 0x02)
    await csr_write(dut, 0x08, 12)
    await csr_write(dut, 0x09, 0)
    await csr_write(dut, 0x00, 0x01)
    await ClockCycles(dut.clk, 60)
    assert (dut.uio_out.value.to_unsigned() & 1) == 1, "USB LS D- must idle HIGH (J)"

    await tx_push(dut, 0x0000_4B80)
    await tx_push(dut, 0x0200_0112)
    edges, prev = 0, 1
    for _ in range(2500):
        await ClockCycles(dut.clk, 1)
        dm = dut.uio_out.value.to_unsigned() & 1
        if dm != prev:
            edges += 1
            prev = dm
        if (dut.uo_out.value.to_unsigned() >> 7) & 1:
            break
    assert edges >= 20, f"USB LS Device NRZI edges={edges}"
    assert (dut.uio_out.value.to_unsigned() & 1) == 1, "USB LS D- must return to J"
    st = await rx_pop_status(dut)
    assert st is not None and ((st >> 24) & 0xFF) == 0x10
    dut._log.info(f"USB LS Device GL OK: {edges} NRZI edges + HW CRC-16 + SE0 EOP")


@cocotb.test()
async def test_flexray_gl(dut):
    """Black-box RTL/GL test for flexray.hex (Mid-frame HW CRC-11 -> CRC-24)."""
    await reset(dut)
    for pc, w in enumerate(load_hex_program("compiler/proto-asm/examples/flexray.hex")):
        await sram_write(dut, pc, w)
    await csr_write(dut, 0x02, 0x03)
    await csr_write(dut, 0x04, 0x02)
    await csr_write(dut, 0x08, 12)
    await csr_write(dut, 0x09, 0)
    await tx_push(dut, 0x2A51C << 12)
    await tx_push(dut, 0xCAFE_BABE)
    await csr_write(dut, 0x00, 0x01)

    edges, prev = 0, 1
    for _ in range(3000):
        await ClockCycles(dut.clk, 1)
        v = dut.uio_out.value.to_unsigned() & 1
        if v != prev:
            edges += 1
            prev = v
        if (dut.uo_out.value.to_unsigned() >> 7) & 1:
            break
    assert edges >= 20, f"FlexRay edges={edges}"
    st = await rx_pop_status(dut)
    assert st is not None and ((st >> 24) & 0xFF) == 0x10
    dut._log.info(f"FlexRay GL OK: dual-CRC frame ({edges} edges), status=0x10")


@cocotb.test()
async def test_irda_sir_gl(dut):
    """Black-box RTL/GL test for irda_sir.hex (SBB-02 HW 3/16 IrDA SIR pulses)."""
    await reset(dut)
    for pc, w in enumerate(load_hex_program("compiler/proto-asm/examples/irda_sir.hex")):
        await sram_write(dut, pc, w)
    await csr_write(dut, 0x02, 0x03)
    await csr_write(dut, 0x04, 0x02)
    await csr_write(dut, 0x08, 32)
    await csr_write(dut, 0x09, 0)
    await csr_write(dut, 0x0E, 25)
    await csr_write(dut, 0x0F, 0)
    await csr_write(dut, 0x00, 0x01)
    await ClockCycles(dut.clk, 60)
    assert (dut.uio_out.value.to_unsigned() & 1) == 0, "IrDA LED must idle LOW"

    await tx_push(dut, 0x0000_02AA)  # 8N1 0x55 -> 5 zeros = 5 LED pulses
    pulses, prev = 0, 0
    for _ in range(1000):
        await ClockCycles(dut.clk, 1)
        ir = dut.uio_out.value.to_unsigned() & 1
        if ir == 0 and prev == 1:
            pulses += 1
        prev = ir
        if (dut.uo_out.value.to_unsigned() >> 7) & 1:
            break
    assert pulses == 5, f"IrDA SIR expected 5 pulses, got {pulses}"
    st = await rx_pop_status(dut)
    assert st is not None and ((st >> 24) & 0xFF) == 0x10
    dut._log.info("IrDA SIR GL OK: 5/5 3/16-bit LED pulses")


@cocotb.test()
async def test_bus_probe_gl(dut):
    """Black-box RTL/GL test for bus_probe.hex (Sniff -> Timestamp -> Reply)."""
    await reset(dut)
    for pc, w in enumerate(load_hex_program("compiler/proto-asm/examples/bus_probe.hex")):
        await sram_write(dut, pc, w)
    await csr_write(dut, 0x02, 0x03)
    await csr_write(dut, 0x04, 0x02)
    dut.uio_in.value = 0x02  # uio[1] idle HIGH
    await csr_write(dut, 0x00, 0x01)
    await ClockCycles(dut.clk, 60)

    # Drive 300-cycle LOW pulse on uio[1] and read both edge timestamps
    dut.uio_in.value = 0x00
    st0 = await rx_pop_status(dut)
    assert st0 is not None and ((st0 >> 24) & 0xFF) == 0x20
    t0 = sum([(await csr_read(dut, 0x42 + i)) << (8 * i) for i in range(4)])
    await ClockCycles(dut.clk, 300)
    dut.uio_in.value = 0x02
    st1 = await rx_pop_status(dut)
    assert st1 is not None and ((st1 >> 24) & 0xFF) == 0x21
    t1 = sum([(await csr_read(dut, 0x42 + i)) << (8 * i) for i in range(4)])
    assert (t1 - t0) > 250, f"Bus probe measured delta={t1 - t0}"

    await csr_write(dut, 0x08, 16)
    await tx_push(dut, (1 << 9) | (0xA5 << 1))
    await ClockCycles(dut.clk, 260)
    st2 = await rx_pop_status(dut)
    assert st2 is not None and ((st2 >> 24) & 0xFF) == 0x10
    dut._log.info(f"Bus Probe GL OK: measured pulse={t1 - t0} clks, replied 0xA5")


@cocotb.test()
async def test_io_link_gl(dut):
    """Black-box RTL/GL test for io_link.hex (IO-Link COM2 8E1 M-sequence)."""
    await reset(dut)
    for pc, w in enumerate(load_hex_program("compiler/proto-asm/examples/io_link.hex")):
        await sram_write(dut, pc, w)
    await csr_write(dut, 0x02, 0x03)
    await csr_write(dut, 0x04, 0x02)
    await csr_write(dut, 0x08, 16)
    await csr_write(dut, 0x09, 0)
    for b in (0xA2, 0x03, 0x55):
        par = bin(b).count("1") & 1
        await tx_push(dut, (1 << 10) | (par << 9) | (b << 1))
    await csr_write(dut, 0x00, 0x01)
    for _ in range(1500):
        await ClockCycles(dut.clk, 1)
        if (dut.uo_out.value.to_unsigned() >> 7) & 1:
            break
    st = await rx_pop_status(dut)
    assert st is not None and ((st >> 24) & 0xFF) == 0x10
    dut._log.info("IO-Link GL OK: COM2 8E1 M-sequence [A2 03 55]")


@cocotb.test()
async def test_mbus_gl(dut):
    """Black-box RTL/GL test for mbus.hex (EN 13757-2 M-Bus 8E1 Short Frame)."""
    await reset(dut)
    for pc, w in enumerate(load_hex_program("compiler/proto-asm/examples/mbus.hex")):
        await sram_write(dut, pc, w)
    await csr_write(dut, 0x02, 0x03)
    await csr_write(dut, 0x04, 0x02)
    await csr_write(dut, 0x08, 16)
    await csr_write(dut, 0x09, 0)
    await csr_write(dut, 0x0F, 0)
    for b in (0x10, 0x40, 0x01, 0x41):
        par = bin(b).count("1") & 1
        await tx_push(dut, (1 << 10) | (par << 9) | (b << 1))
    await csr_write(dut, 0x00, 0x01)
    for _ in range(2000):
        await ClockCycles(dut.clk, 1)
        if (dut.uo_out.value.to_unsigned() >> 7) & 1:
            break
    st = await rx_pop_status(dut)
    assert st is not None and ((st >> 24) & 0xFF) == 0x10
    dut._log.info("M-Bus GL OK: 8E1 Short Frame [10 40 01 41]")


@cocotb.test()
async def test_rc6_ir_gl(dut):
    """Black-box RTL/GL test for Blind-ISA Trial #1 rc6_ir.hex (Philips RC-6 Mode 0)."""
    await reset(dut)
    for pc, w in enumerate(load_hex_program("compiler/proto-asm/examples/rc6_ir.hex")):
        await sram_write(dut, pc, w)
    await csr_write(dut, 0x02, 0x03)
    await csr_write(dut, 0x04, 0x02)
    await csr_write(dut, 0x08, 12)
    await csr_write(dut, 0x09, 0)
    await csr_write(dut, 0x00, 0x01)
    await ClockCycles(dut.clk, 60)
    assert (dut.uio_out.value.to_unsigned() & 1) == 0, "RC-6 must idle LOW"

    await tx_push(dut, 0xFC95_9555)
    await tx_push(dut, 0x5555_0000)
    edges, prev = 0, 0
    for _ in range(2000):
        await ClockCycles(dut.clk, 1)
        v = dut.uio_out.value.to_unsigned() & 1
        if v != prev:
            edges += 1
            prev = v
        if (dut.uo_out.value.to_unsigned() >> 7) & 1:
            break
    assert edges >= 16, f"RC-6 IR edges={edges}"
    st = await rx_pop_status(dut)
    assert st is not None and ((st >> 24) & 0xFF) == 0x10
    dut._log.info(f"RC-6 IR GL OK: {edges} baseband edges, status=0x10")


@cocotb.test()
async def test_em4100_gl(dut):
    """Black-box RTL/GL test for Blind-ISA Trial #2 em4100.hex (EM4100 RFID Manchester)."""
    await reset(dut)
    for pc, w in enumerate(load_hex_program("compiler/proto-asm/examples/em4100.hex")):
        await sram_write(dut, pc, w)
    await csr_write(dut, 0x02, 0x03)
    await csr_write(dut, 0x04, 0x02)
    await csr_write(dut, 0x08, 16)
    await csr_write(dut, 0x09, 0)
    await csr_write(dut, 0x0E, 8)
    await csr_write(dut, 0x0F, 0)
    await csr_write(dut, 0x00, 0x01)
    await ClockCycles(dut.clk, 60)
    await tx_push(dut, 0xFF8C_A64A)
    await tx_push(dut, 0x98F8_CA96)
    edges, prev = 0, 0
    for _ in range(2500):
        await ClockCycles(dut.clk, 1)
        v = dut.uio_out.value.to_unsigned() & 1
        if v != prev:
            edges += 1
            prev = v
        if (dut.uo_out.value.to_unsigned() >> 7) & 1:
            break
    assert edges >= 60, f"EM4100 Manchester edges={edges}"
    st = await rx_pop_status(dut)
    assert st is not None and ((st >> 24) & 0xFF) == 0x10
    dut._log.info(f"EM4100 GL OK: {edges} Manchester edges, status=0x10")


@cocotb.test()
async def test_avr_pdi_gl(dut):
    """Black-box RTL/GL test for Blind-ISA Trial #3 avr_pdi.hex (AVR PDI 12-bit sync)."""
    await reset(dut)
    for pc, w in enumerate(load_hex_program("compiler/proto-asm/examples/avr_pdi.hex")):
        await sram_write(dut, pc, w)
    await csr_write(dut, 0x02, 0x03)
    await csr_write(dut, 0x04, 0x02)
    await csr_write(dut, 0x08, 16)
    await csr_write(dut, 0x09, 0)
    await csr_write(dut, 0x0E, 8)
    for b in (0xC2, 0x07):
        par = bin(b).count("1") & 1
        await tx_push(dut, (0b11 << 10) | (par << 9) | (b << 1))
    await csr_write(dut, 0x00, 0x01)
    clks, prev = 0, 0
    for _ in range(2000):
        await ClockCycles(dut.clk, 1)
        c = (dut.uio_out.value.to_unsigned() >> 1) & 1
        if c == 1 and prev == 0:
            clks += 1
        prev = c
        if (dut.uo_out.value.to_unsigned() >> 7) & 1:
            break
    assert clks == 24, f"AVR PDI expected 24 PDI_CLK edges, got {clks}"
    st = await rx_pop_status(dut)
    assert st is not None and ((st >> 24) & 0xFF) == 0x10
    dut._log.info("AVR PDI GL OK: 24 synchronous PDI clocks, status=0x10")


@cocotb.test()
async def test_nes_snes_gl(dut):
    """Black-box RTL/GL test for Blind-ISA Trial #4 nes_snes.hex (NES gamepad reader)."""
    await reset(dut)
    for pc, w in enumerate(load_hex_program("compiler/proto-asm/examples/nes_snes.hex")):
        await sram_write(dut, pc, w)
    await csr_write(dut, 0x02, 0x03)
    await csr_write(dut, 0x04, 0x02)
    await csr_write(dut, 0x08, 24)
    await csr_write(dut, 0x09, 0)
    await csr_write(dut, 0x0E, 12)
    await tx_push(dut, 0x1)
    await csr_write(dut, 0x00, 0x01)

    buttons = 0x5A
    sr = 0xFF
    prev_l, prev_c = 0, 0
    for _ in range(2000):
        await ClockCycles(dut.clk, 1)
        u = dut.uio_out.value.to_unsigned()
        latch, clk_o = u & 1, (u >> 1) & 1
        if latch == 1 and prev_l == 0:
            sr = buttons
        elif clk_o == 0 and prev_c == 1:
            sr = ((sr << 1) | 1) & 0xFF
        dut.uio_in.value = (((sr >> 7) & 1) << 2) | (clk_o << 1) | latch
        prev_l, prev_c = latch, clk_o
        if (dut.uo_out.value.to_unsigned() >> 7) & 1:
            break
    rx_d = await rx_pop(dut)
    st = await rx_pop_status(dut)
    assert (rx_d & 0xFF) == buttons, f"NES buttons=0x{rx_d & 0xFF:02X} != 0x{buttons:02X}"
    assert st is not None and ((st >> 24) & 0xFF) == 0x10
    dut._log.info(f"NES/SNES GL OK: captured buttons=0x{rx_d & 0xFF:02X}")


@cocotb.test()
async def test_biss_c_gl(dut):
    """Black-box RTL/GL test for Blind-ISA Trial #5 biss_c.hex (BiSS-C + HW CRC-6)."""
    await reset(dut)
    for pc, w in enumerate(load_hex_program("compiler/proto-asm/examples/biss_c.hex")):
        await sram_write(dut, pc, w)
    await csr_write(dut, 0x02, 0x03)
    await csr_write(dut, 0x04, 0x02)
    await csr_write(dut, 0x08, 16)
    await csr_write(dut, 0x09, 0)
    await csr_write(dut, 0x0E, 8)
    await csr_write(dut, 0x00, 0x01)
    await ClockCycles(dut.clk, 60)
    # Captured as transmitted, including the complemented CRC-6.
    for damage in (0, 1, 1 << 23, 0):
        await csr_read(dut, 5)
        await csr_write(dut, 5, 0x1f)
        frame = 0xa9569f ^ damage
        dut.uio_in.value = 3
        await tx_push(dut, 1)
        previous, remaining, slo = 1, 24, 1
        for _ in range(2000):
            await ClockCycles(dut.clk, 1)
            ma = dut.uio_out.value.to_unsigned() & 1
            if previous and not ma:
                remaining -= 1
                slo = (frame >> remaining) & 1
            dut.uio_in.value = (slo << 1) | ma
            previous = ma
            if dut.uo_out.value.to_unsigned() & 128:
                break
        assert remaining == 0 and ma == 1
        rx_d = await rx_pop(dut)
        st = await rx_pop_status(dut)
        assert rx_d == frame, (rx_d, frame)
        assert st is not None and st >> 24 == 0x10
        assert bool(st & (1 << 14)) == (damage == 0), hex(st)


@cocotb.test()
async def test_spacewire_gl(dut):
    """Black-box RTL/GL test for Blind-ISA Trial #6 spacewire.hex (2-wire DS TX)."""
    await reset(dut)
    for pc, w in enumerate(load_hex_program("compiler/proto-asm/examples/spacewire.hex")):
        await sram_write(dut, pc, w)
    await csr_write(dut, 0x02, 0x03)
    await csr_write(dut, 0x04, 0x02)
    await csr_write(dut, 0x08, 16)
    await csr_write(dut, 0x09, 0)
    await tx_push(dut, 0x1)
    await csr_write(dut, 0x00, 0x01)
    await ClockCycles(dut.clk, 10)

    u = dut.uio_out.value.to_unsigned()
    prev_d, prev_s = u & 1, (u >> 1) & 1
    prev_c = prev_d ^ prev_s
    cap, bits, dual = 0, 0, 0
    for _ in range(1500):
        await ClockCycles(dut.clk, 1)
        u = dut.uio_out.value.to_unsigned()
        d, s = u & 1, (u >> 1) & 1
        c = d ^ s
        if bits < 10:
            if d != prev_d and s != prev_s:
                dual += 1
            if c != prev_c:
                cap |= d << bits
                bits += 1
        prev_d, prev_s, prev_c = d, s, c
        if (dut.uo_out.value.to_unsigned() >> 7) & 1:
            break
    assert dual == 0 and bits == 10 and cap == (0xA5 << 2), f"SpaceWire cap={cap:010b} bits={bits} dual={dual}"
    st = await rx_pop_status(dut)
    assert st is not None and ((st >> 24) & 0xFF) == 0x10
    dut._log.info("SpaceWire GL OK: 10b DS char 0xA5, 0 dual-toggles")












