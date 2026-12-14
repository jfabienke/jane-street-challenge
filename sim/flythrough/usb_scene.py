"""USB camera track and captions. Coordinates are in the submitted macro frame."""

# Look east down the NRZI rail, then bank around its middle contact before
# rising through the gap between the Metal 4 routes on either side.
KEYS = [
    (0, 427.2, 355.32, 4, 4980, 42, 38, 0),
    (2, 427.2, 355.32, 4, 3030, 30, 44, 2),
    (4, 310, 355.32, 4, 1580, 12, 62, 1),
    (6, 305, 355.32, 4, 1370, 4, 70, 0),
    (9, 310, 355.32, 4, 1310, -2, 75, 0),
    (10.4, 316, 353, 4, 1280, -6, 77, 0),
    (11.4, 506, 333, 4, 590, -22, 73, 4),
    (12.55, 535.4, 332.22, 3.8, 43, -55, 69, 2),
    (13.35, 535.6, 332.22, 3.52, 6.6, -71, 62, -4),
    (14.2, 535.7, 332.22, 3.52, 2.1, -87, 20, -7),
    (15.35, 536.1, 332.22, 3.58, 1.66, -90, 8, -2),
    (17.35, 537.3, 332.22, 3.57, 1.90, -90, 7, 3),
    (18.7, 538.05, 332.22, 3.55, 1.74, -92, 9, 6),
    (19.9, 538.08, 332.22, 3.48, 1.4, -121, 17, 0),
    (21, 538.08, 332.22, 3.09, 1.98, -154, 9, -5),
    (22.5, 538.08, 332.22, 2.96, 1.90, -187, 4, 0),
    (23.7, 538.08, 332.22, 2.94, 1.96, -201, 2, 3),
    (24.7, 538.08, 332.22, 3.07, 2.06, -221, 10, 5),
    (25.5, 537.9, 332.22, 3.49, 2.96, -236, 57, 1),
    (26.2, 537.3, 332.22, 3.7, 19, -230, 73, -3),
    (27.05, 462, 408, 4, 240, -204, 78, -1),
    (27.8, 181, 642, 4, 498, -183, 74, 0),
    (28.8, 94, 695, 4, 519, -172, 66, 1),
    (30.4, 106, 674, 4, 645, -165, 62, 0),
    (31.7, 227, 544, 4, 1270, -183, 52, -2),
    (33.4, 427.2, 355.32, 4, 2650, -251, 38, -4),
    (35, 427.2, 355.32, 4, 4980, -318, 38, 0),
]


# Thirteen instructions, with a second display line for the six operations at PC 31.
PANEL_LEFT, PANEL_RIGHT = 68, 806
BODY_TOP, LINE = 300, 30
WINDOW = 13
BODY_HEIGHT = (WINDOW + 1) * LINE
REGISTER_Y = BODY_TOP + BODY_HEIGHT + 32


def first_address(t, pc):
    """Pan through straight-line code, with a fixed view for the busy loop and timer holds."""
    from titles import fade

    # PC 41 branches back to the polling loop after its delay slot at 42.
    if t > 32 and pc < 31:
        return 19
    return 19 + 5 * fade(t, 3.7, 5.9) + 3 * fade(t, 10.4, 12.04) + 4 * fade(t, 31.57, 32.9)


def listing(d, t, sim, pc, accent):
    from PIL import Image
    from titles import AMBER, GRAY, ICE, LILAC, MINT, WHITE, Ink

    # Composite the rows separately so fractional scroll clips at the two rules.
    width = PANEL_RIGHT - PANEL_LEFT
    layer = Image.new("RGBA", (round(width * d.s), round(BODY_HEIGHT * d.s)))
    rows = Ink(layer, scale=d.s)
    rows.alpha = d.alpha
    first = first_address(t, pc)
    # A camera retime must keep both the PC and the wrapped instruction fully visible.
    assert first <= min(pc, 31) and max(pc, 31) <= first + WINDOW - 1, (t, first, pc)
    loop = pc in (33, 34)
    # PC 31 stays in view throughout. Draw one extra address for the incoming row.
    for addr in range(int(first), int(first) + WINDOW + 1):
        y = LINE * (addr - first + (addr > 31) + 0.5)
        height = LINE * (2 if addr == 31 else 1)
        active = addr == pc
        paired = loop and addr in (33, 34)
        if active or paired:
            # Keep both backgrounds stable through the rapid branch / delay-slot loop.
            rows.box(0, y - LINE / 2, width, height, accent, 0.12 if paired else 0.19)
        if active:
            rows.box(0, y - LINE / 2, 5, height, accent)
            rows.line([(18, y - 7), (26, y), (18, y + 7)], accent, 4)
        rows.text(40, y, f"{addr:02}", 21, accent if active else (141, 164, 186), "b")
        cmd = sim.disassembly[addr]
        if addr == 31:
            # Align each group to its engine-let's leader and bit-field color.
            load, reset, line, stuff, timer, pop = cmd.split(", ")
            for x, by, text, col in [
                (92, y, f"{load}, {reset},", AMBER),
                (395, y, f"{line}, {stuff},", MINT),
                (118, y + LINE, f"{timer},", ICE),
                (423, y + LINE, pop, LILAC),
            ]:
                rows.text(x, by, text, 22, col if active else GRAY, "b" if active else "m")
        else:
            color = WHITE if active or paired else (149, 169, 191) if cmd == "nop" else GRAY
            rows.text(92, y, cmd, 22, color, "b" if active and not loop else "m")
            if cmd == "nop":
                rows.text(width - 22, y, "delay slot", 19, (145, 169, 194), "m", "r")
    d.image.alpha_composite(layer, (round(PANEL_LEFT * d.s), round(BODY_TOP * d.s)))


def instruction_panel(d, t, sim, ps):
    from titles import AMBER, GRAY, ICE, INK, WHITE, bit_bar, fade
    from usb import CHANNELS

    d.alpha = fade(t, 0.35, 1.08) * fade(t, 34.96, 34.48)
    if not d.alpha:
        return
    pc, word, issued, n = sim.instruction(ps)
    accent = ICE if issued else AMBER
    left, right = PANEL_LEFT, PANEL_RIGHT
    d.box(left, 235, right - left, 550, INK, 0.95)
    d.text(left + 22, 267, "SBB-03  /  VLIW", 24, WHITE, "b")
    d.text(right - 205, 267, f"PC {pc:02}", 25, accent, "b", "r")
    d.text(right - 22, 267, f"ISSUE {n:03}", 23, GRAY, "m", "r")
    for y in (BODY_TOP - 1, BODY_TOP + BODY_HEIGHT):
        d.line([(left, y), (right, y)], (67, 94, 117), 1)
    d.line([(left + 76, BODY_TOP), (left + 76, BODY_TOP + BODY_HEIGHT)], (44, 64, 83), 1)
    listing(d, t, sim, pc, accent)

    note = (
        {
            25: "Poll the bus",
            26: "Branch delay slot",
            27: "Check the TX FIFO",
            28: "Branch delay slot",
            29: "Configure TX",
            30: "Configure TX",
            31: "Six operations in parallel",
            32: "Arm the end-of-packet outputs",
            33: "Wait for TX to finish",
            34: "Wait for TX to finish",
            35: "Reload Timer 0",
            36: "Keep both lines low",
            37: "Drive J",
            38: "Release both pins",
            39: "Restore receive timing",
            40: "Enable SYNC detection",
            41: "Return to polling",
            42: "Branch delay slot",
        }[pc]
        if issued
        else "HOLD   /   Waiting for Timer 0"
    )
    d.text(left + 22, REGISTER_Y, note, 23, accent, "r")
    d.text(right - 22, REGISTER_Y, f"{word:016X}", 23, WHITE, "m", "r")

    d.alpha *= fade(t, 11, 10.55)
    if d.alpha:
        d.box(348, 877, 1224, 151, INK, 0.90)
        d.text(384, 915, "64-BIT INSTRUCTION", 22, ICE, "b")
        if pc == 31:
            d.text(1535, 915, "Four engine-lets on one rising edge", 24, WHITE, "r", "r")
        bit_bar(d, word, pc == 31, CHANNELS, True, 954)


def usb_scope(d, t, cam, sim):
    from bisect import bisect_right

    from titles import AMBER, GRAY, ICE, INK, LILAC, MINT, WHITE, fade
    from usb import DM, DP, NRZI, RUN

    ps = cam.ps
    instruction_panel(d, t, sim, ps)
    a = fade(t, 11, 11.54) * fade(t, 33.15, 32.75)
    if not a:
        return
    d.alpha = a
    b = sim.boundaries
    insert = sim.insertions[0]
    idx = bisect_right(b, ps) - 1
    # Short captions follow the packet. Only the signal and counter labels
    # below use the internal clock domain, one cycle ahead of the board.
    if t < 18.45:
        chapter = "02   /   NRZI ON METAL 3"
        title = "A zero flips the line"
        detail = "A one keeps the previous level"
    elif t < 25.5:
        chapter = "03   /   BIT STUFFING"
        title = "Six ones in a row" if ps < sim.stuff else "An extra zero forces an edge"
        detail = (
            f"Device {sim.address} starts with six ones, LSB first"
            if ps < sim.stuff
            else "The receiver discards this zero"
        )
    elif ps < sim.se0:
        chapter = "04   /   SETUP TOKEN"
        title = f"Address {sim.address}   /   Endpoint {sim.ep}"
        detail = f"CRC-5   0x{sim.crc:02X}    /    32 bits + 1 stuffed zero"
    else:
        chapter = "05   /   END OF PACKET"
        title = "Both lines go low" if ps < sim.j else "Back to idle"
        detail = (
            "SE0 lasts two bit times"
            if ps < sim.j
            else "Drive J for one bit time"
            if ps < sim.release
            else "Drivers released   /   D- pulled high"
        )
    d.text(74, 74, chapter, 24, MINT, "b")
    d.text(71, 137, title, 51)
    d.text(74, 198, detail, 29, WHITE, "r")

    # The line coder and stuffer are independent of the sequencer wait loop.
    d.alpha = a * fade(t, 25.6, 25.05)
    if d.alpha:
        high = sim.bit(NRZI, ps)
        d.box(1394, 620, 450, 165, INK, 0.90)
        d.text(1421, 654, "SBB-02  /  LINE CODER", 22, MINT, "b")
        d.text(1421, 701, f"nrzi_q   {high}", 26, WHITE, "m")
        d.dot(1801, 701, 10, MINT if high else GRAY, ring=0 if high else 2)
        d.text(1421, 748, "Ones", 23, GRAY, "r")
        run = sim.bus(RUN, 4, ps)
        for k in range(6):
            lit = k < run
            d.box(1528 + k * 49, 738, 38, 19, AMBER if lit else GRAY, 1 if lit else 0.20)
    d.alpha = a * fade(t, 28, 28.46) * fade(t, 31.9, 31.25)
    if d.alpha:
        # The inverter is on the Wing. Never label an ASIC pin as the
        # complementary D+ driver while that inverter owns the data phase.
        for x, y, label, pin, net, col in [
            (1000, 412, "UIO 0   /   D-", 87.36, DM, MINT),
            (1460, 412, "UIO 7   /   TX active", 60.48, "uio_in[7]", ICE),
        ]:
            p = cam.project(pin, 710.14)
            d.line([(x, y + 26), p], INK, 7)
            d.line([(x, y + 26), p], col, 3)
            d.box(x - 173, y - 28, 346, 56, INK, 0.92)
            d.text(x, y, label, 23, col, "b", "m")
            d.node(p, col, sim.bit(net, ps))

    # Full packet, linear time. Both paths use the actual board-model VCD,
    # including the intervals where D+ is no longer the complement of D-.
    d.alpha = a
    left, right = 421, 1820

    def sx(p):
        return left + (right - left) * (p - sim.start) / (sim.release - sim.start)

    d.box(345, 806, 1500, 224, INK, 0.94)
    d.text(368, 841, "USB", 20, WHITE, "b")
    for start, end, name, col in [
        (0, 8, "SYNC", ICE),
        (8, 16, "SETUP", LILAC),
        (16, 24, "ADDR", AMBER),
        (24, 28, "EP", ICE),
        (28, 33, "CRC-5", MINT),
    ]:
        x1, x2 = sx(b[start]), sx(b[end])
        d.line([(x1 + 2, 860), (x2 - 2, 860)], col, 3)
        d.text((x1 + x2) / 2, 837, name, 21, col, "b", "m")
    d.text((sx(sim.se0) + right) / 2, 837, "EOP", 21, GRAY, "b", "m")
    d.line([(sx(sim.se0) + 2, 860), (right, 860)], GRAY, 3)
    for i, bit in enumerate(sim.bits):
        x1, x2 = sx(b[i]), sx(b[i + 1])
        if i == insert and ps >= b[i]:
            d.box(x1, 867, x2 - x1, 149, AMBER, 0.22)
        d.line([(x1, 868), (x1, 1016)], GRAY, 1, 0.29)
        if i <= idx:
            d.text((x1 + x2) * 0.5, 886, str(bit), 23, AMBER if i == insert else WHITE, "b", "m")
    if ps >= sim.se0:
        d.text((sx(sim.se0) + sx(sim.j)) / 2, 886, "SE0", 21, AMBER, "b", "m")
    if ps >= sim.j:
        d.text((sx(sim.j) + right) / 2, 886, "J", 21, MINT, "b", "m")
    for x in [sx(sim.se0), sx(sim.j), right]:
        d.line([(x, 868), (x, 1016)], GRAY, 2, 0.5)
    cursor = min(ps, sim.release)
    for y, key, title, col in [(949, DM, "D-", MINT), (1008, DP, "D+", LILAC)]:
        d.text(368, y - 17, title, 25, col, "b")
        d.line([(left, y), (right, y)], GRAY, 1, 0.26)
        if cursor < sim.start:
            continue
        v = sim.bit(key, sim.start - 1)
        pts = [(left, y - 34 * v)]
        for tick, value in zip(*sim.series[key]):
            if sim.start <= tick <= cursor:
                pts.append((sx(tick), y - 34 * v))
                v = int(value)
                pts.append((sx(tick), y - 34 * v))
        pts.append((sx(cursor), y - 34 * v))
        d.line(pts, col, 4)
        d.dot(*pts[-1], 5, col)
    d.text(74, 852, "WING REV A", 21, GRAY, "b")
    d.text(
        74,
        893,
        "D+ via inverter" if ps < sim.se0 else "Pad control" if ps < sim.release else "Bus idle",
        24,
        WHITE,
        "r",
    )
    d.text(74, 933, "1.5 Mbit/s", 23, MINT, "m")
