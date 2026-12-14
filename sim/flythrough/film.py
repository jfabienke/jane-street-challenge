"""Render the ProtoSeq instruction flythrough using Apple Metal and FFmpeg."""

import argparse
import ctypes as ct
import os
import subprocess as sp
from math import cos, exp, log, radians, sin
from pathlib import Path
from time import perf_counter

import numpy as np
from PIL import Image
from signals import Replay

LENS = 1.15


def ease(a, b, t):
    v = min(1.0, max(0.0, (t - a) / (b - a)))
    return v * v * (3.0 - 2.0 * v)


def curve(t, keys):
    """Shape-preserving cubic, with zero speed at stops and direction changes."""
    k = next((i for i in range(len(keys) - 1) if t <= keys[i + 1][0]), len(keys) - 2)

    def rate(i):
        if i < 0 or i >= len(keys) - 1:
            return 0
        return (keys[i + 1][1] - keys[i][1]) / (keys[i + 1][0] - keys[i][0])

    def tangent(i):
        p, q = rate(i - 1), rate(i)
        return 2 * p * q / (p + q) if p * q > 0 else 0

    a, x = keys[k]
    b, y = keys[k + 1]
    u = min(1, max(0, (t - a) / (b - a)))
    return (
        x
        + (y - x) * u * u * (3 - 2 * u)
        + (b - a) * u * (1 - u) * ((1 - u) * tangent(k) - u * tangent(k + 1))
    )


# Optical target x,y,z (um), width of focal plane, yaw, elevation, bank.
# The z=3.8 pass fits between the top of Metal3 and bottom of Metal4.
KEYS = [
    (0, 427.2, 355.32, 4, 4980, -33, 36, 0),
    (2, 427.2, 355.32, 4, 3100, -22, 43, -2),
    (4, 427.2, 355.32, 4, 1570, -9, 59, -1),
    (6, 427.2, 355.32, 4, 1360, -4, 69, 0),
    (9, 427.2, 355.32, 4, 1260, 3, 76, 0),
    (10.4, 430, 352, 4, 1240, 8, 77, 0),
    (11.4, 535, 323, 4, 490, 30, 72, -5),
    (12.45, 559, 317.52, 3.8, 43, 64, 69, -4),
    (12.95, 559.1, 317.52, 3.52, 12, 78, 56, 1),
    (13.7, 559.1, 317.52, 3.51, 2.4, 89, 16, 5),
    (14.5, 558, 317.52, 3.61, 1.84, 90, 6.6, 2),
    (15.8, 555.2, 317.52, 3.64, 1.89, 90, 5, -4),
    (17.2, 551.5, 317.52, 3.63, 2.2, 90, 5, 0),
    (18.7, 548.35, 317.52, 3.60, 1.86, 90, 6.6, 4),
    (19.15, 548.05, 317.52, 3.52, 1.66, 91, 13, 5),
    (19.7, 548.35, 317.52, 3.47, 2.5, 108, 58, 0),
    (20.3, 549, 317.52, 3.55, 11, 138, 76, -4),
    (20.95, 549, 317.52, 3.85, 57, 152, 78, -2),
    (21.9, 350, 455, 4, 365, 170, 75, 0),
    (22.91, 165, 657, 4, 580, 182, 63, 0),
    (24.3, 230, 587, 4, 1190, 206, 51, 2),
    (25.8, 427.2, 355.32, 4, 2470, 260, 36, 4),
    (28, 427.2, 355.32, 4, 4980, 327, 36, 0),
]
# The simulation is monotone. Slow down around the active core edge and
# speed up for the autonomous byte transfer. Never interpolate digital levels.
CLOCK = [
    (0, 0),
    (3, 48),
    (4.5, 89),
    (5.4, 102),
    (6.1, 107),
    (7.25, 116),
    (7.9, 120),
    (8.64, 122),
    (10.7, 125),
    (11.5, 139),
    (13.5, 181),
    (15.1, 231),
    (17.8, 379),
    (20, 505),
    (22.5, 664),
    (24, 769),
    (25.6, 856),
    (28, 990),
]


class Camera:
    def __init__(self, t, keys=KEYS, clock=CLOCK):
        self.ps = round(1000 * curve(t, clock))
        args = [
            curve(t, [(k[0], log(k[j]) if j == 4 else k[j]) for k in keys]) for j in range(1, 8)
        ]
        x, y, z, log_span, yaw, el, bank = args
        a, e, b = map(radians, (yaw, el, bank))
        self.span = exp(log_span)
        self.focus = self.span / LENS
        self.fwd = np.array([-sin(a) * cos(e), cos(a) * cos(e), -sin(e)])
        side = np.array([cos(a), sin(a), 0])
        up = np.cross(side, self.fwd)
        self.side = side * cos(b) + up * sin(b)
        self.up = up * cos(b) - side * sin(b)
        self.eye = np.array([x, y, z]) - self.fwd * self.focus
        self.micro = ease(36, 15, self.span)
        self.activity = (
            ease(2.8, 4.7, t) * ease(keys[-1][0] - 1.5, keys[-1][0] - 4, t) * (1 - self.micro)
        )
        self.aperture = self.focus * (0.003 + 0.003 * (1 - self.activity))

    def project(self, x, y, z=4.55):
        v = np.array([x, y, z]) - self.eye
        k = 1920 / LENS / np.dot(self.fwd, v)
        return 960 + k * np.dot(self.side, v), 540 - k * np.dot(self.up, v)


def run(opt):
    w, h = opt.width, opt.width * 9 // 16
    work = opt.work.resolve()
    usb = opt.protocol == "usb"
    eth = opt.protocol == "eth"
    marker = work / "cutaway.txt"
    if (marker.read_text().strip() if marker.exists() else "spi") != opt.protocol:
        raise ValueError(f"Run geometry.py --protocol {opt.protocol} in this work directory first")
    if eth:
        from eth import EthernetReplay
        from eth_scene import KEYS as eth_keys

        sim = EthernetReplay()
        keys, clock = eth_keys, sim.clock()
    elif usb:
        from usb import USBReplay
        from usb_scene import KEYS as usb_keys

        sim = USBReplay()
        keys, clock = usb_keys, sim.clock()
    else:
        sim = Replay()
        keys, clock = KEYS, CLOCK
    lib = ct.CDLL(str(work / "ray.dylib"))
    lib.prepare.argtypes = [ct.c_char_p, ct.c_char_p, ct.c_int, ct.c_int]
    lib.render.argtypes = [ct.c_void_p, ct.c_char_p, ct.c_void_p]
    if lib.prepare(os.fsencode(Path(__file__).with_name("fly.metal")), os.fsencode(work), w, h):
        raise RuntimeError("Metal initialization failed")
    buffer = np.empty((h, w, 4), np.uint8)
    if not opt.clean:
        if eth:
            from eth_scene import overlay
        else:
            from titles import overlay
    times = opt.still or [i / opt.fps for i in range(opt.fps * keys[-1][0])]
    movie = None
    if not opt.still:
        movie = sp.Popen(
            [
                "ffmpeg",
                "-v",
                "error",
                "-y",
                "-f",
                "rawvideo",
                "-pix_fmt",
                "rgba",
                "-s",
                f"{w}x{h}",
                "-framerate",
                str(opt.fps),
                "-i",
                "pipe:0",
                "-c:v",
                "libx264",
                "-preset",
                "medium" if usb or eth else "fast",
                "-threads",
                "8",
                "-crf",
                "21" if usb or eth else "17",
                "-pix_fmt",
                "yuv420p",
                "-movflags",
                "+faststart",
                "-an",
                opt.output
                or (
                    "protoseq-ethernet.mp4"
                    if eth
                    else "protoseq-usb.mp4"
                    if usb
                    else "protoseq-silicon.mp4"
                ),
            ],
            stdin=sp.PIPE,
        )
    start = perf_counter()
    try:
        for i, t in enumerate(times):
            cam = Camera(t, keys, clock)
            if eth:
                cam.activity *= ease(15, 18, t) * ease(41.8, 41, t)
            frames = sim.map(cam.ps) if cam.activity > 0.001 else None
            args = np.array(
                [
                    *cam.eye,
                    LENS,
                    *cam.fwd,
                    cam.focus,
                    *cam.side,
                    cam.aperture,
                    *cam.up,
                    opt.samples,
                    cam.micro,
                    sim.bit(sim.hero, cam.ps),
                    cam.activity,
                    sim.levels(t, cam) if eth else float(usb),
                    w,
                    h,
                    0.84,
                    0,
                ],
                np.float32,
            )
            if lib.render(args.ctypes.data, frames, buffer.ctypes.data):
                raise RuntimeError(f"Render failed at {t}s")
            frame = Image.fromarray(buffer)
            if not opt.clean:
                frame = overlay(frame, t, cam, sim)
            if movie:
                movie.stdin.write(frame.tobytes())
            else:
                frame.convert("RGB").save(work / f"preview{t:g}.jpg", quality=95)
            if not movie or i % 24 == 0:
                print(
                    f"{i + 1}/{len(times)}   {t:5.2f}s   {cam.ps / 1000:7.3f}ns   "
                    f"{perf_counter() - start:.2f}s elapsed",
                    flush=True,
                )
    finally:
        if movie:
            movie.stdin.close()
            if movie.wait():
                raise RuntimeError("Encoder failed")


if __name__ == "__main__":
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("work", type=Path)
    p.add_argument("--protocol", choices=["spi", "usb", "eth"], default="spi")
    p.add_argument("--width", type=int, default=1920)
    p.add_argument("--samples", type=int, default=16)
    p.add_argument("--fps", type=int, default=30)
    p.add_argument("--still", nargs="+", type=float)
    p.add_argument("--clean", action="store_true", help="Omit labels and trace scope")
    p.add_argument("--output")
    run(p.parse_args())
