"""Build the full field from GDS masks and a deeply zoomable cutaway at TX."""

import argparse
import math
from itertools import pairwise
from pathlib import Path

import gdstk
import numpy as np
from PIL import Image, ImageDraw
from routing import SUB

# Metal 3 centreline and via locations from the two DEF nets.
CUTAWAYS = {
    "spi": (317.52, (547.68, 564.0)),  # tx_serial_out
    "eth": (317.52, (547.68, 564.0)),  # same serializer drives Manchester
    "usb": (332.22, (533.28, 538.08, 539.52)),  # SBB-02 nrzi_q
}
# Bottom and top in um. Vertical dimensions from IHP's SG13CMOS5L
# sg13cmos5l_for_EM.xs. Contacts and active are simplified below Metal1.
STACK = {
    1: (0, 0.40, 10),
    6: (0.40, 1.04, 11),
    8: (1.04, 1.46, 1),
    19: (1.46, 2.0, 5),
    10: (2.0, 2.49, 2),
    29: (2.49, 3.03, 6),
    30: (3.03, 3.52, 3),
    49: (3.52, 4.06, 7),
    50: (4.06, 4.55, 4),
}


def boxes(p):
    """Split an orthogonal polygon into horizontal slabs, preserving holes."""
    if len(p.points) == 4:
        (x, y), (u, v) = p.bounding_box()
        yield x, y, u, v
        return
    edges = list(zip(p.points, np.roll(p.points, -1, axis=0)))
    ys = sorted(set(p.points[:, 1]))
    for y, v in pairwise(ys):
        mid = (y + v) / 2
        cross = sorted(a for (a, b), (c, d) in edges if min(b, d) < mid < max(b, d))
        for x, u in zip(cross[::2], cross[1::2]):
            if u > x:
                yield x, y, u, v


def gds(work, protocol):
    cy, vias = CUTAWAYS[protocol]
    cx = 536.4 if protocol == "usb" else 555.0
    chip = gdstk.read_gds(next(SUB.glob("*.gds"))).top_level()[0]
    assert np.allclose(chip.bounding_box(), ((0, 0), (854.4, 710.64)))
    local = set()
    atlas = np.zeros((7168, 8192, 4), np.uint8)
    for layer, (z, w, mat) in STACK.items():
        draw = None
        if mat <= 4:
            mask = Image.new("L", (16384, 14336))
            draw = ImageDraw.Draw(mask)
        for p in chip.get_polygons(layer=layer, datatype=0):
            (x, y), (u, v) = p.bounding_box()
            if draw:
                if len(p.points) == 4:
                    draw.rectangle((x * 19, y * 19, u * 19, v * 19), 255)
                else:
                    draw.polygon((p.points * 19).ravel().tolist(), 255)
            if u < cx - 38 or x > cx + 38 or v < cy - 36 or y > cy + 36:
                continue
            for a, b, c, d in boxes(p):
                a, b = max(a, cx - 41), max(b, cy - 39)
                c, d = min(c, cx + 41), min(d, cy + 39)
                if c - a < 0.001 or d - b < 0.001:
                    continue
                m = mat
                # Include the landing pads on the same net.
                if (
                    mat == 3
                    and abs((b + d) * 0.5 - cy) < 0.001
                    and a > vias[0] - 0.2
                    and c < vias[-1] + 0.2
                ):
                    m = 8
                if (
                    mat == 6
                    and abs((b + d) * 0.5 - cy) < 0.001
                    and min(abs((a + c) * 0.5 - t) for t in vias) < 0.01
                ):
                    m = 9
                local.add((a, b, z, m, c, d, w, 0.015 if mat <= 4 or m == 8 else 0.025))
        if draw:
            atlas[:, :, mat - 1] = np.asarray(mask.resize((8192, 7168), Image.Resampling.BOX))
            del draw, mask
        print(f"GDS {layer}/0, {len(local)} local prisms so far", flush=True)
    atlas.tofile(work / "chip.bin")
    assert sum(p[3] == 9 for p in local) == len(vias)
    for x1, x2 in pairwise(vias):
        assert any(p[3] == 8 and p[0] <= x1 and p[4] >= x2 for p in local)
    bvh(sorted(local), work / "micro.bin")


def bvh(geo, path):
    # Preorder stackless traversal. Each internal node points past its own subtree.
    p = np.asarray(geo, np.float32)
    lo, hi = p[:, :3].copy(), p[:, 4:7].copy()
    wires = (p[:, 3] == 21) | (p[:, 3] >= 32)
    lo[wires] = np.minimum(p[wires, :3], p[wires, 4:7]) - p[wires, 7:8]
    hi[wires] = np.maximum(p[wires, :3], p[wires, 4:7]) + p[wires, 7:8]
    mid = (lo + hi) * 0.5
    nodes = []

    def visit(ids):
        if len(ids) == 1:
            index = ids[0]
            nodes.append(p[index].tolist())
            return
        a, b = lo[ids].min(axis=0), hi[ids].max(axis=0)
        axis = np.ptp(mid[ids], axis=0).argmax()
        # Isolate large planes so that long power rails don't bloat leaf boxes.
        big = (hi[ids, axis] - lo[ids, axis]) > (b[axis] - a[axis]) * 0.55
        if big.any() and not big.all():
            left, right = ids[big], ids[~big]
        else:
            ids = ids[np.argsort(mid[ids, axis])]
            left, right = np.split(ids, [len(ids) // 2])
        node = [*a, 0, *b, 0]
        nodes.append(node)
        visit(left)
        visit(right)
        node[7] = len(nodes)

    visit(np.arange(len(p)))
    np.array(nodes, "<f4").tofile(path)


def package(work, protocol="spi"):
    # Illustrative wire-bonded carrier around one actual macro, not a shuttle map.
    geo = []

    def box(x, y, z, dx, dy, dz, mat, r=1.0):
        geo.append((x - dx / 2, y - dy / 2, z - dz / 2, mat, x + dx / 2, y + dy / 2, z + dz / 2, r))

    x0, y0 = 427.2, 355.32
    box(x0, y0, -146, 2460, 2270, 85, 13, 35)
    box(x0, y0, -98, 1190, 1040, 10, 14, 4)
    box(x0, y0, -45, 1040, 896, 94, 15, 3)
    box(x0, y0, 2.50, 1037, 893, 1, 16, 0.20)
    box(x0, y0, 3.77, 854.4, 710.64, 1.56, 17, 0.15)
    for i in [0, 1]:
        for sign in [-1, 1]:

            def orient(a, b, i=i, sign=sign):
                return (x0 + b, y0 + sign * a) if i else (x0 + sign * a, y0 + b)

            def pad(a, b, z, dx, dy, h, m, r, i=i, orient=orient):
                box(*orient(a, b), z, dy if i else dx, dx if i else dy, h, m, r)

            side = 448 if i else 520
            for j in range(5):
                pad(
                    side - 62 - j * 2.7,
                    0,
                    3.22,
                    0.95,
                    2 * (966 - side - 62),
                    0.44,
                    14 if j % 2 == 0 else 20,
                    0.22,
                )
            for k in range(14):
                b = (k - 6.5) * (64 if i else 54)
                f = (k - 6.5) * 130
                pad(side - 32, b, 3.3, 44, 40, 1.4, 14, 0.62)
                pad(side - 32, b, 4.1, 37, 34, 1.2, 20, 0.50)
                for z, diam, h in [
                    (5, 26, 2),
                    (7.7, 25, 4),
                    (10.2, 22, 1.8),
                    (11.8, 19, 1.6),
                    (13.3, 16, 1.4),
                ]:
                    pad(side - 32, b, z, diam, diam, h, 22, 0.95)
                pad(side + 480, f, -90, 361, 72, 25, 19, 5)
                pad(side + 385, f, -73, 130, 67, 10, 20, 4)
                start = side - 32

                def point(t, b=b, f=f, start=start, orient=orient):
                    a = start + 418 * t**1.65
                    d = b + (f - b) * t * t * (3 - 2 * t)
                    z = 14 + 177 * math.sin(math.pi * t * 0.97) ** 0.86 - 95 * t * t
                    return (*orient(a, d), z)

                for j in range(42):
                    geo.append((*point(j / 42.0), 21, *point((j + 1) / 42.0), 4.7))
                pad(side + 386, f, -62, 65, 21, 10, 20, 4)
                pad(side + 650, f, -137, 108, 76, 108, 19, 6)
                pad(side + 660, f, -185, 154, 90, 8, 14, 3)
                pad(side + 930, f, -191, 460, 17, 3, 18, 1)
                pad(side + 1160, f, -191, 48, 48, 3, 23, 1)
            for j in range(-2, 3):
                a = side + 1110 + 125 * (abs(j) % 2)
                for sign2 in (-1, 1):
                    pad(a + sign2 * 109, 565 * j - 130, -179, 100, 157, 24, 14, 10)
                    pad(a + sign2 * 104, 565 * j - 130, -117, 54, 151, 131, 14, 12)
                pad(a, 565 * j - 130, -114, 156, 141, 120, 24, 8)
    if protocol == "eth":
        from pico_board import add_pico

        add_pico(geo, box)
    bvh(geo, work / "carrier.bin")


if __name__ == "__main__":
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("work", type=Path)
    cli.add_argument("--protocol", choices=CUTAWAYS, default="spi")
    args = cli.parse_args()
    args.work.mkdir(exist_ok=True, parents=True)
    package(args.work, args.protocol)
    gds(args.work, args.protocol)
    (args.work / "cutaway.txt").write_text(args.protocol)
