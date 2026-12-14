"""Optical-plane scale, 64-bit issue diagram and pin scope for the film."""

import math
from functools import lru_cache

import numpy as np
from PIL import Image, ImageDraw, ImageFont
from signals import BIT_CHANNEL, COUNT, ISSUE, MOSI, SCK, SER, SHIFT, TIMER, WORD

ICE = (123, 222, 255)
AMBER = (255, 195, 94)
MINT = (92, 248, 200)
LILAC = (237, 154, 255)
WHITE = (247, 250, 255)
GRAY = (204, 215, 230)
INK = (5, 11, 21)
COLORS = (ICE, AMBER, MINT, LILAC)


@lru_cache(None)
def font(size, face):
    name, index = {
        "m": ("Menlo", 0),
        "b": ("Menlo", 1),
        "t": ("Avenir Next", 2),
        "r": ("Avenir Next", 5),
        "h": ("Avenir Next", 0),
    }[face]
    return ImageFont.truetype("/System/Library/Fonts/" + name + ".ttc", size, index=index)


def fade(t, a, b):
    v = min(1.0, max(0.0, (t - a) / (b - a)))
    return v * v * (3.0 - 2.0 * v)


@lru_cache(None)
def shade(w, h):
    # The sides darken only when the instruction annotations are visible.
    x = abs(np.linspace(-1, 1, w, dtype=np.float32))[None, :]
    y = np.linspace(0, 1, h, dtype=np.float32)[:, None]
    edge = np.maximum(0, (x - 0.49) * 3.3).clip(0, 1)
    bars = np.maximum((1 - y * 3.4).clip(0, 1), (y * 4.1 - 3.0).clip(0, 1))
    return np.uint8(np.broadcast_to(bars**0.8 * 220 + 15, (h, w))), np.uint8(
        (1 - (1 - edge * 0.96) * (1 - bars**0.75 * 0.96)) * 239 + 8
    )


class Ink:
    def __init__(self, img, scale=None):
        self.image = img
        self.w, self.h = img.size
        self.s = self.w / 1920 if scale is None else scale
        self.d = ImageDraw.Draw(img)
        self.alpha = 1

    def color(self, col, a=1):
        return (*col, int(min(1, a * self.alpha) * 255))

    def text(self, x, y, label, size, col=WHITE, style="t", align="l", a=1):
        if self.alpha * a < 0.005:
            return
        self.d.text(
            (round(x * self.s), round(y * self.s)),
            label,
            font=font(round(size * self.s), style),
            fill=self.color(col, a),
            anchor=align + "m",
            stroke_width=round(1.7 * self.s),
            stroke_fill=self.color(INK, 0.54 * a),
        )

    def line(self, pts, col, width=2, a=1):
        self.d.line(
            [(round(x * self.s), round(y * self.s)) for x, y in pts],
            self.color(col, a),
            max(1, round(width * self.s)),
            joint="curve",
        )

    def box(self, x, y, w, h, col, a=1):
        self.d.rectangle(tuple(round(i * self.s) for i in (x, y, x + w, y + h)), self.color(col, a))

    def dot(self, x, y, r, col, a=1, ring=0):
        self.d.ellipse(
            tuple(round(i * self.s) for i in (x - r, y - r, x + r, y + r)),
            fill=None if ring else self.color(col, a),
            outline=self.color(col, a),
            width=max(1, round(ring * self.s)),
        )

    def node(self, point, col, live):
        x, y = point
        self.dot(x, y, 21, INK, 0.87)
        self.dot(x, y, 18, col, 0.5 + live * 0.5, 3)
        self.dot(x, y, 9 if live else 4, col)

    def arrow(self, start, end, col, a):
        # Dashed lines are logical fan-out. Solid luminous wires are DEF tracks.
        x, y = start
        dx, dy = end[0] - x, end[1] - y
        length = math.hypot(dx, dy)
        dx, dy = dx / length, dy / length

        def at(d, p=0):
            return x + dx * d - dy * p, y + dy * d + dx * p

        for r in range(24, int(length) - 47, 18):
            self.line([at(r), at(r + 10)], INK, 7, a * 0.78)
            self.line([at(r), at(r + 11)], col, 5, a)
        self.line([at(length - 40, -8), at(length - 27), at(length - 40, 8)], col, 4, a)


def scale(d, span):
    unit = 10 ** math.floor(math.log10(span * 0.118))
    step = max(u * unit for u in (1, 2, 5) if u * unit <= span * 0.118)
    length = 1920 * step / span
    label = f"{step * 1000:g} nm" if step < 1 else f"{step:g} µm"
    d.text(74, 977, label, 25, WHITE, "m")
    d.line([(75, 1004), (75, 1013), (75 + length, 1013), (75 + length, 1004)], WHITE, 3)


def issue(d, t, cam, sim):
    from usb import CHANNELS, CODER, STUFFER

    usb = sim.protocol == "usb"
    edge = sim.issue if usb else ISSUE
    channels = CHANNELS if usb else BIT_CHANNEL
    ps = cam.ps
    a = fade(t, 3.55, 4.18) * fade(t, 10.86, 10.4)
    if a == 0:
        return
    d.alpha = a
    d.text(74, 74, "01   /   INSTRUCTION ISSUE", 24, ICE, "b")
    d.text(71, 137, "One word, four engine-lets" if usb else "One word, three engine-lets", 46)
    # Display the word on the bus until issue, then hold the sampled word
    # while the registered effects settle. Also latch the PC at the same edge.
    at = min(ps, edge)
    pc = sim.bus("exec_pc", 8, at)
    word = sim.bus(WORD, 64, at)
    if usb:
        pc, word, _, _ = sim.instruction(at)
    launch = word == sim.word and pc == (31 if usb else 3)
    source = cam.project(428.64, 201.18)
    shift = cam.project(560.64, 392.7) if usb else cam.project(564, 317.52)
    coder = cam.project(516, 291.48)
    timer = cam.project(266.88, 605.64)
    fifo = cam.project(607.68, 254.1)
    active = sim.bit(TIMER, ps)
    loaded = sim.bus(SHIFT, 32, ps) == sim.token if usb else sim.bus(SHIFT, 32, ps) >> 24 == 0x9F
    popped = ps >= edge and sim.bus(COUNT, 3, ps) == 0

    def leader(pos, right, y, color, code, title, detail, live, beg):
        d.alpha = a * fade(t, beg, beg + 0.39)
        if not d.alpha:
            return
        x = 1846 if right else 74
        align = "r" if right else "l"
        anchor = 1490 if right else 431
        mid = 1438 if right else 482
        path = [(anchor, y), (mid, y), pos]
        d.line(path, INK, 7, 0.82)
        d.line(path, color, 3, 0.95)
        d.node(pos, color, live)
        if not launch and pos != source:
            code = code.split("  /")[0]
        if live and pos != source:
            # One core edge, parallel registered results. Keep their clocks aligned.
            pulse = min(1, max(0, (ps - edge - 1300) / 2700))
            d.dot(*pos, 24 + 55 * pulse, color, 1 - pulse, 4)
        d.text(x, y - 48, code, 24, color, "b", align)
        d.text(x, y, title, 41, WHITE, "t", align)
        d.text(x, y + 47, detail, 29, color if live else GRAY, "t", align)

    if usb:
        # Connect the instruction register at the bottom of the listing to SBB-03.
        from usb_scene import PANEL_RIGHT, REGISTER_Y

        d.alpha = a * fade(t, 3.93, 4.32)
        path = [(PANEL_RIGHT, REGISTER_Y), (PANEL_RIGHT + 48, REGISTER_Y), source]
        d.line(path, INK, 7)
        d.line(path, ICE, 3)
        d.node(source, ICE, launch)
    else:
        leader(
            source,
            False,
            704,
            ICE,
            f"SBB-03  /  PC {pc:02d}",
            "VLIW sequencer",
            "Word issued" if ps >= edge else "64-bit instruction",
            launch,
            3.93,
        )
    pace = ICE if usb else MINT
    targets = [(timer, pace), (shift, AMBER), (fifo, LILAC)]
    if usb:
        targets.append((coder, MINT))
    for pin, col in targets:
        d.alpha = a * fade(t, 4.8, 5.48)
        d.arrow(source, pin, col, 1 if launch else 0.18)
    leader(
        timer,
        usb,
        224 if usb else 337,
        pace,
        "SBB-05  /  b17 + b14",
        "Timer 0",
        ("16 clocks per bit" if usb else "Period 80 ns")
        if active
        else "Start periodic timer"
        if launch
        else "Stopped",
        active,
        4.49,
    )
    leader(
        shift,
        True,
        382 if usb else 353,
        AMBER,
        "SBB-01  /  b46 + b44" if usb else "SBB-01  /  b46",
        "TX shifter",
        ("32 bits loaded" if usb else "0x9F loaded")
        if loaded
        else ("Load + reset CRC" if usb else "Load FIFO head")
        if launch
        else "Idle",
        loaded,
        4.67,
    )
    if usb:
        ready = sim.bit(CODER, ps) and sim.bit(STUFFER, ps)
        leader(
            coder,
            True,
            540,
            MINT,
            "SBB-02  /  b43 + b42",
            "Line coder",
            "NRZI + stuffing" if ready else "Arm NRZI + stuffing" if launch else "Idle",
            ready,
            4.76,
        )
    leader(
        fifo,
        True,
        698 if usb else 692,
        LILAC,
        "SBB-06  /  b12",
        "TX FIFO",
        "FIFO empty" if popped else "Pop one word" if launch else "1 word queued",
        popped,
        4.85,
    )

    if usb:
        return
    d.alpha = a * fade(t, 4, 4.68)
    d.box(348, 877, 1224, 151, INK, 0.90)
    d.text(
        384,
        915,
        f"RISING EDGE   /   {edge / 1000:.3f} ns" if ps >= edge else "SEQUENCER OUTPUT",
        22,
        ICE,
        "b",
    )
    d.text(1535, 915, f"PC {pc:02d}   /   {word:016X}", 23, WHITE, "m", "r")
    bit_bar(d, word, launch, channels, usb, 954)


def bit_bar(d, word, launch, channels, usb, y):
    # 63..0 from left to right with a gap between nibbles.
    for i in range(64):
        b = 63 - i
        x = 387 + i * 17 + (i // 4) * 4
        high = (word >> b) & 1
        color = COLORS[channels.get(b, 0)] if launch else ICE
        d.box(x, y, 11, 31, color if high else GRAY, 1 if high else 0.20)
        if high:
            d.box(x - 1, y - 6, 13, 3, color)
    for i in sorted({0, 63, *(63 - b for b in channels)}):
        b = 63 - i
        col = COLORS[channels[b]] if b in channels and launch else GRAY
        # Separate the two adjacent SBB-02 fields in the USB word.
        tweak = {46: -4, 44: -7, 43: 1, 42: 10}.get(b, 0) if usb else 0
        d.text(
            392 + i * 17 + (i // 4) * 4 + tweak, y + 51, str(b), 16 if usb else 18, col, "m", "m"
        )


def scope(d, t, cam, sim):
    ps = cam.ps
    a = fade(t, 11, 11.75) * fade(t, 25.9, 25.18)
    if not a:
        return
    d.alpha = a * fade(t, 21.66, 21.18)
    d.text(74, 74, "02   /   METAL 3", 24, AMBER, "b")
    d.text(71, 137, "From shifter to pin", 54)
    level = sim.bit(SER, ps)
    d.text(74, 201, f"tx_serial_out   {level}", 28, AMBER if level else WHITE, "b")
    # The sequencer alternates between the wait branch and its delay slot.
    d.alpha *= fade(t, 12.35, 12.9)
    d.text(74, 862, "SBB-03   /   WAIT LOOP", 23, ICE, "b")
    sampled_pc = sim.bus("exec_pc", 8, (ps // 20000) * 20000)
    for pos, pc, desc in [(74, 4, "Branch"), (300, 5, "NOP")]:
        lit = sampled_pc == pc
        d.box(pos, 892, 201, 4, ICE if lit else GRAY, 1 if lit else 0.32)
        d.text(pos, 925, f"{pc:02d}  {desc}", 26, ICE if lit else GRAY, "b" if lit else "m")
    d.alpha = a * fade(t, 21.66, 22.07)
    d.text(74, 74, "03   /   SPI OUTPUT", 24, AMBER, "b")
    d.text(71, 137, "Read JEDEC ID command", 50)
    d.text(74, 198, "Mode 0   /   12.5 Mbit/s", 26, WHITE, "m")
    d.alpha *= fade(t, 22.63, 22.96) * fade(t, 24.48, 24.15)
    for name, pin, net, col, xy, x, y in [
        ("MOSI", 0, MOSI, AMBER, (87.36, 710.14), 867, 594),
        ("SCK", 4, SCK, ICE, (72.0, 710.14), 1554, 555),
    ]:
        p = cam.project(*xy)
        mid = x + 106 if pin == 0 else x - 106
        d.line([(x, y + 32), (mid, y + 32), p], INK, 7)
        d.line([(x, y + 32), (mid, y + 32), p], col, 3)
        d.node(p, col, sim.bit(net, ps))
        d.box(x - 131, y - 33, 262, 48, INK, 0.89)
        d.text(x, y - 9, f"{name}  /  UIO {pin}", 26, col, "b", "m")

    # Horizontal axis is linear simulation time. Draw steps at their precise
    # timestamps even if a narrow pulse falls between two encoded video frames.
    d.alpha = a
    left, right = 872, 1819

    def sx(tick):
        return left + (right - left) * (tick - 110000) / 720000

    sample_ps = min(830000, ps)
    d.box(695, 844, 1150, 190, INK, 0.90)
    for u, b in sim.samples:
        x = sx(u)
        d.line([(x, 895), (x, 1016)], GRAY, 1, 0.31)
        d.text(x, 877, str(b) if u <= ps else "·", 30, AMBER if u <= ps else GRAY, "b", "m")
    d.text(726, 877, "0x9F" if ps >= sim.samples[-1][0] else "SPI", 28, AMBER, "b")
    for y, key, title, color in [(945, SCK, "SCK", ICE), (1007, MOSI, "MOSI", AMBER)]:
        d.text(726, y - 14, title, 23, color, "b")
        d.line([(left, y), (right, y)], GRAY, 1, 0.25)
        b = sim.bit(key, 110000)
        pts = [(left, y - 32 * b)]
        for tick, value in zip(*sim.series[key]):
            if 110000 < tick <= sample_ps:
                pts.append((sx(tick), y - 32 * b))
                b = int(value)
                pts.append((sx(tick), y - 32 * b))
        pts.append((sx(sample_ps), y - 32 * b))
        d.line(pts, color, 4)
        d.dot(*pts[-1], 5, color)
    for u, b in sim.samples:
        if u <= ps:
            d.dot(sx(u), 1007 - 32 * b, 6, WHITE)


def overlay(frame, t, cam, sim):
    usb = sim.protocol == "usb"
    tail = t - 7 if usb else t
    dim, wide = shade(*frame.size)
    weight = fade(t, 3.35, 4.55) * fade(t, 11.5, 10.4)
    mask = Image.fromarray(dim)
    if weight:
        mask = Image.blend(mask, Image.fromarray(wide), weight)
    scrim = Image.new("RGBA", frame.size, INK)
    scrim.putalpha(mask)
    base = Image.alpha_composite(frame, scrim)
    art = Image.new("RGBA", frame.size)
    d = Ink(art)
    scale(d, cam.span)
    d.alpha = max(fade(t, 3.72, 3.07), fade(tail, 26.06, 26.78))
    if d.alpha:
        for i, col in enumerate((AMBER, MINT, LILAC)):
            d.line([(80 + i * 20, 144), (98 + i * 20, 77)], col, 11)
        d.text(165, 114, "ProtoSeq", 83, WHITE, "h")
        sub = (
            "USB low-speed   /   The extra bit" if usb else "From a VLIW instruction to an SPI byte"
        )
        d.text(77, 199, sub, 34, WHITE, "r")
    d.alpha = fade(t, 2.95, 3.47) * fade(tail, 26.4, 25.64)
    d.text(1846, 74, "GATE-LEVEL REPLAY", 23, GRAY, "b", "r")
    stamp = f"+{cam.ps / 1e6:07.4f} µs" if usb and t >= 11 else f"+{cam.ps / 1000:07.3f} ns"
    d.text(1846, 128, stamp, 38, WHITE, "m", "r")
    issue(d, t, cam, sim)
    if usb:
        from usb_scene import usb_scope

        usb_scope(d, t, cam, sim)
    else:
        scope(d, t, cam, sim)
    return Image.alpha_composite(base, art)
