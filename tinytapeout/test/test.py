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


async def read_beat(dut, n):
    """Read beat n (tag = n & 1); returns the 6-bit egress {tag, nibble}."""
    s = await beat(dut, 0, (n & 1) << 4)
    assert s.is_resolvable, f"egress nibble {n} unresolved: {s}"
    s = s.to_unsigned() & 0x3F
    assert s >> 4 == (n & 1), f"egress nibble {n}: tag {s >> 4:02b}"
    return s & 0xF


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
