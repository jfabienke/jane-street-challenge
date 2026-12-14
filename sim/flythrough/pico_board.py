"""Illustrative Pico carrier in the Ethernet wide shots. Units are scene coordinates."""

import math

from PIL import Image, ImageDraw


def add_pico(geo, box):
    from titles import font

    cx, cy = -4690, 355

    def part(x, y, z, w, h, depth, mat, r=2):
        box(cx + x, cy + y, z, w, h, depth, mat, r)

    def label(x, y, z, text, step, mat=26):
        # Silkscreen and laser markings are geometry, so they track the lens.
        face = font(17, "b")
        mask = Image.new("1", (round(face.getlength(text)) + 3, 24))
        ImageDraw.Draw(mask).text((0, 0), text, 1, font=face)
        for j in range(mask.height):
            start = None
            for i in range(mask.width):
                if mask.getpixel((i, j)):
                    if start is None:
                        start = i
                elif start is not None:
                    part(
                        x + (start + i - mask.width) * step / 2,
                        y + (11 - j) * step,
                        z,
                        (i - start) * step,
                        step + 0.1,
                        0.45,
                        mat,
                        0.05,
                    )
                    start = None

    # Green FR4, plated half holes, test points and a fan of masked tracks.
    part(0, 0, -134, 5610, 2310, 108, 25, 32)
    for sign in (-1, 1):
        for i in range(20):
            x = (i - 9.5) * 279
            part(x, sign * 1046, -78, 154, 217, 5, 27, 3)
            part(x, sign * 947, -78, 102, 40, 4, 27)
            for dx in (-20, 20):
                mid = sign * (490 + abs(i - 9.5) * 30)
                part(x + dx, (sign * 928 + mid) / 2, -79, 10, abs(sign * 928 - mid), 2, 28)
                end = (i - 9.5) * 41 + dx
                part((x + dx + end) / 2, mid, -79, abs(x + dx - end), 10, 2, 28)
                part(end, (mid + sign * 373) / 2, -79, 10, abs(mid - sign * 373), 2, 28)
            for dy in (0, 54):
                part(x + 105, sign * (830 + dy), -78, 20, 20, 4, 14)
            if i % 5 != 2:
                part(x, sign * 898, -77, 40, 7, 3, 26)
    # Micro USB receptacle with the tongue and contacts inside.
    part(-2500, 0, 66, 648, 830, 254, 15, 12)
    for s in (-1, 1):
        part(-2550, s * 405, 80, 765, 28, 312, 29, 6)
        part(-2480, s * 442, 0, 288, 68, 144, 14)
        part(-2560, 0, 84 + s * 154, 748, 810, 20, 29, 8)
        part(-2600, s * 163, 96, 730, 35, 58, 14)
        part(-2560, s * 136, 249, 178, 78, 3, 15)
    for j in range(5):
        part(-2180, (j - 2) * 84, -24, 216, 36, 102, 29)

    # RP2040 exposed-pad package, flash, crystal, BOOTSEL and LED.
    def ic(x, y, w, h, n):
        part(x, y, -14, w, h, 124, 15, 14)
        for i in range(n):
            for s in (-1, 1):
                q = (i - (n - 1) / 2) / n
                part(x + w * s * 0.5, y + q * h, -58, 54, h * 0.56 / n, 42, 29, 3)
                part(x + q * w, y + h * s * 0.5, -58, w * 0.56 / n, 54, 42, 29, 3)

    ic(0, 0, 778, 778, 14)
    part(-314, 312, 49, 42, 42, 2, 29)
    label(0, 55, 48.5, "RP2040", 8, 31)
    label(0, -95, 48.5, "PICO", 4, 31)
    ic(-935, 63, 345, 427, 4)
    part(794, -244, -21, 314, 238, 116, 29, 29)
    part(794, -244, 38, 243, 167, 6, 14, 24)
    label(1683, 374, -77, "PICO", 16)
    label(1660, 94, -77, "RP2040", 6)
    part(-1660, -347, 8, 388, 332, 157, 29, 8)
    part(-1660, -347, 99, 295, 270, 53, 15)
    part(-1660, -347, 166, 200, 192, 109, 26, 40)
    label(-1650, -634, -77, "BOOTSEL", 6)
    part(-2134, 714, -16, 184, 96, 100, 29)
    part(-2134, 714, 43, 99, 94, 23, 30)
    ic(-1620, 418, 272, 228, 3)
    for x, y, n in [
        (-1040, 590, 4),
        (-1040, -530, 3),
        (-405, 544, 6),
        (-351, -575, 5),
        (610, 358, 3),
        (601, -562, 5),
        (1272, -410, 6),
        (2200, -136, 3),
        (-2020, 134, 3),
    ]:
        for i in range(n):
            a = x + i * 136
            part(a, y, -30, 73, 137, 80, 24 if i % 3 else 15, 6)
            for s in (-1, 1):
                part(a, y + 62 * s, -36, 79, 43, 91, 29, 7)
    for x in [1730, 2040, 2360]:
        part(x, -694, -77, 134, 114, 4, 14)
    # The illustrative ribbon fans out from the board edge. Lane colors follow
    # the sixteen bus levels, sorted by ASIC pin, not physical header position.
    for i in range(16):
        y = (i - 7.5) * 89
        part(2590, y, -65, 399, 58, 28, 14)
        part(2626, y, -20, 246, 64, 76, 15)

        def point(u, y=y):
            return cx + 2676 + 1212 * u, cy + y, 16 + math.sin(math.pi * u) * 197 - 84 * u

        for k in range(14):
            geo.append((*point(k / 14), 32 + i, *point((k + 1) / 14), 22))
        box(-720, cy + y, -87, 160, 52, 80, 19)
