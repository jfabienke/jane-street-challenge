"""An HTTPS exchange, following the retried SYN down to a single serializer route."""

from bisect import bisect_right

from eth import CHANNELS, CLK, TD
from film import KEYS as SPI_KEYS
from PIL import Image
from signals import COUNT, SER, SHIFT
from titles import (
    AMBER,
    GRAY,
    ICE,
    INK,
    LILAC,
    MINT,
    WHITE,
    Ink,
    bit_bar,
    fade,
    scale,
    shade,
)

# The Pico and the package share an illustrative scale. Switch to measured units
# only over the die. Reuse the collision-checked flight down the serializer.
KEYS = [
    (0, -2640, 355, 0, 12800, -16, 42, 1),
    (3, -2840, 355, 0, 11200, -7, 51, -1),
    (5.5, -5370, 355, 0, 6280, 9, 59, -2),
    (8.9, -5150, 355, 0, 3760, 19, 55, 1),
    (11.4, -4910, 355, 20, 2340, 12, 52, 2),
    (13.7, -3950, 355, 60, 2960, 3, 44, 0),
    (16.2, -1920, 355, 130, 3200, -16, 53, -3),
    (17.4, -1190, 350, 90, 3430, -27, 58, 0),
    (19.8, 245, 355, 4, 1900, -15, 62, 1),
    (21.5, 306, 355, 4, 1420, -4, 69, 0),
    (24.5, 310, 355, 4, 1310, 2, 75, 0),
    (25.5, 318, 355, 4, 1280, 6, 77, 0),
    *((t + 15, *key) for t, *key in SPI_KEYS if 11.4 <= t <= 21.9),
    (38, 150, 652, 4, 550, 182, 64, 0),
    (39.7, 167, 644, 4, 650, 198, 62, -2),
    (41.3, 427, 355, 4, 2310, 277, 49, 1),
    (43.4, -1010, 355, 45, 4850, 357, 53, -2),
    (45.9, -4310, 355, 30, 5140, 383, 51, 2),
    (48.5, -3740, 355, 0, 8120, 370, 52, 1),
    (51, -2580, 355, 0, 11100, 353, 48, -1),
    (55.8, -2670, 355, 0, 11400, 365, 58, 0),
    (59, -2640, 355, 0, 12800, 344, 42, 1),
]

MUTED = (146, 169, 192)
RUST = (255, 161, 116)
# Only the fills are translucent. The bottom strips already sit over a vignette.
PANEL_OPACITY = 0.66
STRIP_OPACITY = 0.50
ACTIVE_OPACITY = 0.76
TX_CODE = [
    "wait 1 gpio 16",
    "set x, 7",
    "pull ifempty block",
    "out pins, 7   side 1 [3]",
    "out null, 1   side 0 [2]",
    "jmp x-- 2",
]
RX_CODE = [
    "wait 1 gpio 16",
    "jmp pin 9",
    "set x, 7",
    "nop           side 1 [2]",
    "in pins, 4    side 1",
    "nop           side 0 [2]",
    "jmp x-- 3",
    "push block",
    "jmp 0",
    "irq set 0",
    "set x, 7",
    "nop           side 1 [2]",
    "in pins, 4    side 1",
    "nop           side 0 [2]",
    "jmp x-- 11",
    "push block",
]


def chapter(d, index, topic, title, detail, col):
    d.text(74, 74, f"{index:02}   /   {topic}", 24, col, "b")
    d.text(71, 138, title, 51)
    d.text(74, 198, detail, 28, WHITE, "r")


def clock_label(d, source, tick):
    d.text(1846, 74, source, 22, GRAY, "b", "r")
    d.text(1846, 128, f"+{tick * 0.025:07.3f} µs", 36, WHITE, "m", "r")


def path(d, t):
    # The five actors share a line on the opening and closing shots.
    start, end = 75, 1845
    y = 909
    d.box(58, 848, 1804, 178, INK, STRIP_OPACITY)
    names = ["Rust client", "Pico PIO", "ProtoSeq ASIC", "Virtual gateway", "TLS server"]
    roles = ["smoltcp + rustls", "DMA + GPIO", "10BASE-T", "TCP socket", "localhost"]
    x = [240, 582, 918, 1303, 1674]
    start_t, end_t = (
        (0.35, 3.3)
        if t < 10
        else (47.5, 49.5)
        if t < 49.5
        else (49.5, 51.5)
        if t < 51.5
        else (51.5, 54)
        if t < 54
        else (54, 56.15)
    )
    reverse = 49.5 <= t < 51.5 or t >= 54
    progress = fade(t, start_t, end_t)
    if reverse:
        progress = 1 - progress
    for j in range(4):
        a, b = x[j] + 125, x[j + 1] - 125
        d.line([(a, y), (b, y)], MUTED, 2)
        tip, tail = (a, a + 8) if reverse else (b, b - 8)
        d.line([(tail, y - 6), (tip, y), (tail, y + 6)], MUTED, 2)
    for i, (name, role, px) in enumerate(zip(names, roles, x)):
        active = abs(i - 4 * progress) < 0.65
        col = (RUST, ICE, AMBER, LILAC, MINT)[i]
        d.text(px, y, name, 30, col if active or t > 56.15 else WHITE, "t", "m")
        d.text(px, y + 47, role, 22, GRAY, "m", "m")
    d.line([(start, 1019), (end, 1019)], (42, 64, 76), 3)
    d.line([(start, 1019), (start + (end - start) * progress, 1019)], MINT if reverse else ICE, 4)


def rust(d, t, sim):
    n = bisect_right([5.2, 6.65, 8.0], t)
    a = sim.session
    titles = ["Find the gateway", "Open a TCP connection", "Wait one slot", "Retry the SYN"]
    details = [
        "smoltcp resolves the gateway MAC",
        "Rust injects a collision on attempt 1",
        "The driver calculates a 51.2 µs backoff",
        "Only the clean retry goes to the ASIC",
    ]
    chapter(d, 1, "RUST   /   HOST TEST", titles[n], details[n], RUST)
    d.box(68, 284, 733, 494, INK, PANEL_OPACITY)
    d.text(95, 326, "EthTxSession", 28, WHITE, "b")
    d.text(774, 326, "smoltcp", 22, RUST, "m", "r")
    for j, (label, sub) in enumerate(
        [
            ("ARP reply", a["gateway"].upper()),
            ("resolve_outcome(true)", "EthInFlight → EthBackoffRequired"),
            ("apply_backoff(1)", "512 bit times at 10 Mbit/s"),
            ("start_tx(…)", "Attempt 2    /    20 FIFO words"),
        ]
    ):
        y = 407 + j * 96
        col = RUST if j == n else MINT if j < n else MUTED
        if n == j:
            d.box(69, y - 37, 731, 89, (56, 39, 39), ACTIVE_OPACITY)
            d.box(69, y - 37, 5, 89, RUST)
        d.text(96, y, f"{j + 1:02}", 20, col, "b")
        d.text(155, y, label, 26, col, "b")
        d.text(155, y + 34, sub, 23, WHITE if j == n else GRAY, "m")
    d.text(74, 965, "NEXT   /   encode_tx_word_dma(0x55555555)", 25, ICE, "b")
    d.text(74, 1006, "One 32-bit preamble word becomes two DMA words.", 26, WHITE, "r")


def pio(d, t, sim, tick, rx):
    index = int(tick)
    _, _, pc = (sim.rx if rx else sim.tx)[index]
    code = RX_CODE if rx else TX_CODE
    program = sim.session["rx" if rx else "tx"]
    col = LILAC if rx else ICE
    label = "parallel_rx" if rx else "parallel_tx"
    which = "SYN + ACK" if rx else "TCP SYN"
    clock_label(d, which + "   /   PIO MODEL", tick)
    d.box(68, 252, 754, 531, INK, PANEL_OPACITY)
    d.text(92, 296, label, 28, col, "b")
    d.text(795, 296, f"PC {pc:02}" if pc >= 0 else "HOST", 24, WHITE, "b", "r")
    d.line([(68, 334), (822, 334)], (57, 78, 100), 2)
    if rx:
        chapter(
            d,
            5,
            "PICO   /   RECEIVE",
            "Read the SYN-ACK",
            "GPIO 15 marks the final word as status",
            col,
        )
        lines = (
            [0, 1, 2, 3, 4, 5, 6, 7, 8] if index < sim.irq else [0, 1, 9, 10, 11, 12, 13, 14, 15]
        )
    else:
        chapter(
            d,
            2,
            "PICO   /   TRANSMIT",
            "Eight beats per word",
            "The PIO model waits for HOST_DREQ on GPIO 16",
            col,
        )
        lines = range(6)
    for j, i in enumerate(lines):
        h = 38 if rx else 51
        y = 338 + h * (j + 0.5)
        if i == pc:
            d.box(69, y - h / 2, 752, h, (39, 44, 75) if rx else (23, 54, 75), ACTIVE_OPACITY)
            d.box(68, y - h / 2, 6, h, col)
        d.text(94, y, f"{i:02}", 21, col if i == pc else MUTED, "b")
        d.text(166, y, code[i], 23, WHITE if i == pc else GRAY, "b" if i == pc else "m")
        d.text(793, y, f"{program[i]:04X}", 22, col if i == pc else MUTED, "m", "r")
    d.line([(68, 696), (822, 696)], (57, 78, 100), 1)
    if rx:
        d.text(94, 737, "IRQ 0" if index >= sim.irq else "RX FIFO", 24, col, "b")
        d.text(792, 737, "Tagged status" if index >= sim.irq else "Frame data", 24, WHITE, "m", "r")
    else:
        low, high = sim.session["dma"]
        d.text(94, 665, f"DMA    {low:08X}    {high:08X}", 23, AMBER, "m")
        d.text(94, 737, "PIO clock", 24, col, "b")
        d.text(792, 737, "40 MHz   /   25 ns", 24, WHITE, "m", "r")
    d.box(68, 818, 1780, 203, INK, STRIP_OPACITY)
    if not rx:
        d.text(94, 864, "HOST_DREQ", 23, MINT, "b")
        d.text(94, 927, "STROBE", 23, AMBER, "b")
        d.text(94, 983, "TAG / DATA", 23, ICE, "b")
        a = 208

        def px(k):
            return 324 + (k - a) * 19.8

        for line, y, color in [(0, 942, AMBER), (1, 879, MINT)]:
            v = 127 if line == 0 else 63
            pts = []
            for k in range(a, min(index + 1, 282)):
                bit = sim.tx[k][line] & (v + 1)
                pts.extend(
                    [(px(k), y - 32 * bool(bit)), (px(min(k + 1, tick)), y - 32 * bool(bit))]
                )
            if len(pts) > 1:
                d.line(pts, color, 4)
        for k in range(8):
            b = a + 3 + k * 9
            val = sim.tx[b][0]
            x = px(b)
            d.line([(x, 840), (x, 1005)], MUTED, 1, 0.28)
            if tick >= b:
                d.text(x + 38, 983, f"{val >> 4 & 3} / {val & 15:X}", 23, ICE, "m", "m")
        if tick >= a:
            x = px(min(tick, 282))
            d.line([(x, 840), (x, 1005)], WHITE, 2)
    else:
        d.text(95, 867, "HOST RETURN", 23, col, "b")
        d.text(95, 956, "RX STATUS", 23, MINT, "b")
        d.text(363, 867, "Manchester RD    →    RX FIFO    →    PIO    →    Rust", 26, WHITE, "m")
        sample = [k for k, e in enumerate(sim.rx) if e[2] == 12]
        n = bisect_right(sample, index)
        digits = f"{sim.status:08X}"
        d.text(363, 956, "0x" + "·" * (8 - n) + digits[8 - n :], 32, col, "b")
        d.text(
            698,
            956,
            "CRC valid   /   Rust verifies the bytes and FCS"
            if n == 8
            else "Reading the tagged return word"
            if n
            else "Awaiting status",
            27,
            MINT if n == 8 else GRAY,
            "r",
        )


def sequencer(d, t, cam, sim):
    pc, word = sim.instruction(cam.ps)
    first = 13 + 12 * fade(t, 18.75, 21.32) + 2 * fade(t, 25, 26.8)
    assert first <= pc <= first + 12, (t, first, pc)
    x, y, width = 68, 302, 738
    d.box(x, 235, width, 550, INK, PANEL_OPACITY)
    d.text(x + 23, 268, "SBB-03  /  VLIW", 24, WHITE, "b")
    d.text(777, 268, f"PC {pc:02}", 25, ICE, "b", "r")
    layer = Image.new("RGBA", (round(width * d.s), round(416 * d.s)))
    rows = Ink(layer, d.s)
    rows.alpha = d.alpha
    loop = pc in range(32, 36)
    for addr in range(int(first), int(first) + 14):
        yy = (addr - first + 0.5) * 32
        active = pc == addr
        paired = loop and addr in range(32, 36)
        if active or paired:
            rows.box(0, yy - 16, width, 32, ICE, 0.11 if paired else 0.19)
        if active:
            rows.box(0, yy - 16, 6, 32, ICE)
            rows.line([(18, yy - 7), (26, yy), (18, yy + 7)], ICE, 4)
        rows.text(40, yy, f"{addr:02}", 21, ICE if active else MUTED, "b")
        cmd = sim.disassembly[addr]
        if active and addr == 31:
            a, b, c = cmd.split(", ")
            for xx, name, col in [(92, a + ",", AMBER), (252, b + ",", MINT), (423, c, LILAC)]:
                rows.text(xx, yy, name, 22, col, "b")
        else:
            color = WHITE if active or paired else MUTED if cmd == "nop" else GRAY
            rows.text(92, yy, cmd, 22, color, "b" if active and not loop else "m")
        if addr in (22, 26, 33, 35, 37, 40):
            rows.text(714, yy, "delay slot", 19, MUTED, "m", "r")
    d.image.alpha_composite(layer, (round(x * d.s), round(y * d.s)))
    for yy in (301, 718):
        d.line([(x, yy), (x + width, yy)], (60, 84, 108), 1)
    d.text(
        x + 22,
        751,
        "TX monitor loop"
        if loop
        else "Three parallel operations"
        if pc == 31
        else "Prepare to transmit",
        23,
        ICE,
        "r",
    )
    d.text(780, 751, f"{word:016X}", 23, WHITE, "m", "r")


def issue(d, t, cam, sim):
    ps = cam.ps
    pc, word = sim.instruction(ps)
    chapter(
        d,
        3,
        "PROTOSEQ   /   FIRST WORD",
        "One edge, three engine-lets",
        "Timer 0 starts one instruction earlier at PC 30",
        ICE,
    )
    launch = pc == 31
    loaded = sim.bus(SHIFT, 32, ps) == 0x55555555
    occ = sim.bus(COUNT, 3, ps)
    src = cam.project(428.64, 201.18)
    d.line([(803, 751), (856, 751), src], INK, 7)
    d.line([(803, 751), (856, 751), src], ICE, 3)
    for x, y, cy, num, col, name, detail, on in [
        (
            560.64,
            392.7,
            305,
            1,
            AMBER,
            "TX shifter",
            "0x55555555" if loaded else "Load the preamble",
            loaded,
        ),
        (
            516,
            291.48,
            487,
            2,
            MINT,
            "Line coder",
            "Manchester",
            sim.bit("uio_oe[1]", ps),
        ),
        (607.68, 254.1, 669, 6, LILAC, "TX FIFO", f"{occ} / 4 words", occ == 0),
    ]:
        pos = cam.project(x, y)
        d.arrow(src, pos, col, 1 if launch else 0.24)
        path = [(1504, cy), (1450, cy), pos]
        d.line(path, INK, 7)
        d.line(path, col, 3)
        d.node(pos, col, launch or on)
        d.text(1846, cy - 47, f"SBB-{num:02}", 23, col, "b", "r")
        d.text(1846, cy, name, 40, WHITE, "t", "r")
        d.text(1846, cy + 47, detail, 27, col, "t", "r")
    d.node(src, ICE, launch)
    d.box(348, 877, 1224, 151, INK, STRIP_OPACITY)
    d.text(384, 915, "64-BIT INSTRUCTION", 22, ICE, "b")
    d.text(
        1535,
        915,
        "Load   /   Encode   /   Pop" if launch else "Carrier sense and timer setup",
        24,
        WHITE,
        "r",
        "r",
    )
    bit_bar(d, word, launch, CHANNELS, True, 954)


def symbols(d, t, cam, sim):
    p = cam.ps
    index = max(0, int((p / CLK - sim.start) // 4))
    if t < 32.3:
        chapter(
            d,
            4,
            "10BASE-T   /   METAL 3",
            "From bits to transitions",
            "The shifter sends the low bit first",
            AMBER,
        )
    else:
        chapter(
            d,
            4,
            "10BASE-T   /   WORD BOUNDARY",
            "No gap at bit 32",
            "Prefetch keeps the next word on time",
            AMBER,
        )
    d.box(1394, 599, 450, 186, INK, PANEL_OPACITY)
    d.text(1421, 636, "SBB-01  /  SERIALIZER", 22, AMBER, "b")
    d.text(1421, 690, "tx_serial_out", 24, WHITE, "m")
    d.dot(1802, 690, 11, AMBER if sim.bit(SER, p) else GRAY, ring=0 if sim.bit(SER, p) else 2)
    d.text(1421, 747, f"TX FIFO     {sim.bus(COUNT, 3, p)} / 4", 23, LILAC, "m")
    # Change banks every eight bits, preserving the boundary in the middle.
    start = max(0, 8 * ((index - 4) // 8))
    d.box(343, 820, 1502, 211, INK, STRIP_OPACITY)
    d.text(371, 862, "BIT", 21, GRAY, "b")
    d.text(371, 920, "DATA", 21, AMBER, "b")
    d.text(371, 983, "TD+", 21, MINT, "b")
    a = sim.start * CLK + round(0.075 * CLK)

    def sx(when):
        return 513 + 80 * ((when - a) / (4 * CLK) - start)

    for i in range(start, start + 16):
        x = 513 + (i - start) * 80
        if i and i % 32 == 0:
            d.line([(x, 839), (x, 1013)], LILAC, 3)
        else:
            d.line([(x, 842), (x, 1013)], MUTED, 1, 0.32)
        d.text(x + 40, 862, str(i), 21, WHITE if i == index else GRAY, "m", "m")
        if p >= a + 4 * i * CLK:
            d.text(x + 40, 916, str(sim.bits[i]), 27, AMBER, "b", "m")
    # TD+ follows the SDF transitions. The bit grid is the ideal 100 ns cadence.
    begin = a + 4 * start * CLK
    if p >= begin:
        times, values = sim.series[TD]
        level = sim.bit(TD, begin)
        pts = [(sx(begin), 1002 - 41 * level)]
        for k in range(bisect_right(times, begin), bisect_right(times, p)):
            x = sx(times[k])
            pts.append((x, 1002 - 41 * level))
            level = int(values[k])
            pts.append((x, 1002 - 41 * level))
        pts.append((sx(p), 1002 - 41 * level))
        d.line(pts, MINT, 4)
        d.dot(*pts[-1], 5, MINT)
        d.line([(sx(p), 842), (sx(p), 1012)], WHITE, 2)


def frame_progress(d, t, cam, sim):
    clock = min(640, max(0, (cam.ps / CLK - sim.start) / 4))
    chapter(
        d,
        4,
        "10BASE-T   /   TRANSMIT",
        "The SYN reaches the gateway",
        "640 bits at 10 Mbit/s    /    64 µs",
        MINT,
    )
    if 37.86 < t < 39.72:
        d.alpha *= fade(t, 37.86, 38.13) * fade(t, 39.72, 39.4)
        target = cam.project(87.36, 710.14)
        d.line([(1345, 487), target], INK, 7)
        d.line([(1345, 487), target], MINT, 3)
        d.node(target, MINT, sim.bit(TD, cam.ps))
        d.box(1245, 418, 387, 69, INK, PANEL_OPACITY)
        d.text(1439, 452, "UIO 0   /   TD+", 25, MINT, "b", "m")
        d.alpha = 1
    d.box(68, 802, 1780, 225, INK, STRIP_OPACITY)
    d.text(94, 844, "20 WORDS   /   1,280 HALF-BITS", 23, WHITE, "b")
    crc = int.from_bytes(sim.wire[-4:], "little")
    d.text(1820, 844, f"FCS   0x{crc:08X}", 23, MINT, "m", "r")
    for x1, x2, txt, col in [
        (0, 8, "SYNC", ICE),
        (8, 22, "Ethernet", LILAC),
        (22, 42, "IPv4", AMBER),
        (42, 74, "TCP SYN", MINT),
        (74, 76, "", GRAY),
        (76, 80, "FCS", ICE),
    ]:
        left = 94 + 21.55 * x1
        width = 21.55 * (x2 - x1)
        d.box(left, 890, width - 3, 13, col, 0.35)
        reach = min(width - 3, 21.55 * (clock / 8 - x1))
        if reach > 0:
            d.box(left, 890, reach, 13, col)
        d.text(left + width / 2, 946, txt, 21, col, "b", "m")
    d.text(
        94,
        995,
        "Gateway checks the decoded frame and CRC-32"
        if clock >= 640
        else "Seven preamble bytes   /   D5 delimiter   /   Ethernet + IP + TCP   /   2 pad bytes   /   FCS",
        22,
        WHITE,
        "r",
    )


def overlay(frame, t, cam, sim):
    dim, wide = shade(*frame.size)
    weight = fade(t, 18.3, 19.65) * fade(t, 27, 25.9)
    scrim = Image.new("RGBA", frame.size, INK)
    scrim.putalpha(Image.blend(Image.fromarray(dim), Image.fromarray(wide), weight))
    art = Image.new("RGBA", frame.size)
    d = Ink(art)

    def stage(start, end, dt=0.35):
        d.alpha = fade(t, start, start + dt) * fade(t, end, end - dt)
        return d.alpha > 0

    if stage(-1, 3.8):
        for i, col in enumerate((AMBER, MINT, LILAC)):
            d.line([(80 + i * 20, 144), (98 + i * 20, 77)], col, 11)
        d.text(165, 114, "ProtoSeq", 82, WHITE, "h")
        d.text(77, 211, "HTTPS over 10BASE-T", 51)
        d.text(1846, 92, "OFFLINE   /   CO-SIMULATION", 23, ICE, "b", "r")
        d.text(1846, 142, "Rust + Pico PIO + ASIC", 32, WHITE, "t", "r")
        path(d, t)
    if stage(3.75, 9.82):
        rust(d, t, sim)
    if stage(9.8, 18.68):
        pio(d, t, sim, cam.ps / CLK, False)
    if stage(18.65, 41.85):
        clock_label(d, "SYN   /   GATE-LEVEL REPLAY", cam.ps / CLK)
    if stage(19.2, 36.8):
        scale(d, cam.span)
    if stage(18.65, 26.1):
        issue(d, t, cam, sim)
    if stage(18.65, 36.45):
        sequencer(d, t, cam, sim)
    if stage(26, 36.45):
        symbols(d, t, cam, sim)
    if stage(36.43, 41.85):
        frame_progress(d, t, cam, sim)
    if stage(41.8, 47.26):
        pio(d, t, sim, sim.rx_tick(t), True)
    if stage(47.24, 59.01):
        a = sim.session
        n = bisect_right([49.5, 51.5, 54, 56.15], t)
        if n < 4:
            name, detail = [
                ("ClientHello", "The gateway forwards TCP data to localhost"),
                ("ServerHello", "The client checks the local server certificate"),
                ("TLS 1.3   /   Encrypted request", "GET /protocol-emulator-asic-competition/"),
                ("Encrypted response", "rustls authenticates and decrypts the reply"),
            ][n]
            chapter(d, 6, "RUSTLS   /   LOCALHOST", name, detail, MINT)
            outbound = n % 2 == 0
            d.text(
                1846,
                87,
                "CLIENT  →  SERVER" if outbound else "SERVER  →  CLIENT",
                25,
                ICE if outbound else MINT,
                "b",
                "r",
            )
            d.text(1846, 139, f"{a['tcp_bytes'][n]} TCP payload bytes", 25, WHITE, "m", "r")
        else:
            chapter(
                d,
                6,
                "RUSTLS   /   DECRYPTED RESPONSE",
                "HTTP/1.1 200 OK",
                f"{a['decrypted']} bytes    /    Jane Street page text verified",
                MINT,
            )
            d.text(1846, 87, f"{a['sent']} TX   /   {a['received']} RX", 27, ICE, "b", "r")
            d.text(1846, 136, f"{a['halves']:,} TX half-bits incl. idle", 24, WHITE, "m", "r")
        path(d, t)
    return Image.alpha_composite(Image.alpha_composite(frame, scrim), art)
