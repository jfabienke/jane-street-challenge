"""Render the USB host illustrated replay. Requires Pillow and ffmpeg with libx264."""
from functools import lru_cache
from pathlib import Path
import subprocess
import sys

from PIL import Image, ImageDraw, ImageFont

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts"))
from demo_usb_fs_hub_kbd_hardware import LED_CHASE_PATTERN  # noqa: E402

OUT = ROOT / "docs/architecture/usb-host"
FPS = 24
LENGTH = 30
WHITE, DIM, GOLD, MINT, BLUE = "#f3f5ef", "#a3b6c8", "#ffc470", "#70edbd", "#7bbaff"
EDGE, BG, PANEL = "#2b4257", "#081421", "#102235"


@lru_cache(None)
def font(size, style):
    paths = {
        "text": ("Supplemental/Arial.ttf", "DejaVuSans.ttf"),
        "bold": ("Supplemental/Arial Bold.ttf", "DejaVuSans-Bold.ttf"),
        "mono": ("Menlo.ttc", "DejaVuSansMono.ttf"),
    }
    mac, linux = paths[style]
    local = Path("/System/Library/Fonts") / mac
    return ImageFont.truetype(str(local) if local.exists() else linux, size)


def frame(t):
    img = Image.new("RGB", (1280, 720), BG)
    d = ImageDraw.Draw(img)

    def label(x, y, s, size=20, color=WHITE, style="text", anchor="lm"):
        d.text((x, y), s, font=font(size, style), fill=color, anchor=anchor)

    def box(x, y, w, h, color=PANEL, border=EDGE, r=12):
        d.rounded_rectangle((x, y, x+w, y+h), r, fill=color, outline=border, width=2)

    def dot(x, y, color, radius=5):
        d.ellipse((x-radius, y-radius, x+radius, y+radius), fill=color)

    stage = sum(t >= time for time in (5, 10, 15, 23))
    accent = BLUE if stage < 2 else GOLD if stage < 4 else MINT
    label(55, 47, "ProtoSeq", 28, WHITE, "bold")
    label(214, 48, "USB HOST   /   TANG NANO 20K   ·   60 MHz", 18, DIM, "mono")
    label(1225, 48, "ILLUSTRATED REPLAY", 17, MINT, "mono", "rm")
    title, summary, caption, field = [
        ("First, the FPGA becomes a USB host", "A 51 ms bus reset brings the keyboard’s built-in hub up at full speed.",
         "PROGRAM 01    /    253 OF 256 WORDS", "Reset  →  GET_DESCRIPTOR"),
        ("The hub reveals a keyboard on port 1", "ProtoSeq powers four ports and resets the keyboard port. A mouse is detected on port 2.",
         "HUB    /    05E3:0610", "Address 2   ·   Configuration 1"),
        ("A new program changes the wire speed", "A full-speed PRE packet tells the hub to forward the next transaction at low speed.",
         "PROGRAM 02    /    252 OF 256 WORDS", "PRE 0x3C   →   1.5 Mbit/s"),
        ("The keyboard lights up", "Each HID SET_REPORT selects a combination of lock LEDs. The keyboard acknowledges the transfer.",
         "LED MASKS    /    DEMO RUNNER", "SET_REPORT"),
        ("The keyboard talks back", "The host polls endpoint 1. A NAK means the keyboard has no new report ready.",
         "RECORDED POLLING TOTALS", "5 reports   ·   8 NAKs"),
    ][stage]
    label(55, 123, title, 44, WHITE, "bold")
    label(55, 175, summary, 23, DIM)
    for x in range(56, 1225, 22):
        for y in range(225, 490, 22):
            dot(x, y, "#172d41", 1)
    # Fixed topology. Motion indicates direction only, never packet timestamps.
    for a, b, text, enabled in ((300, 490, "12 Mbit/s" if stage < 2 else "PRE → LS", True), (730, 915, "1.5 Mbit/s", stage >= 2)):
        color = (BLUE if a == 300 and stage < 2 else accent) if enabled else EDGE
        d.line((a, 362, b, 362), color, 3)
        label((a+b)//2, 331, text, 19, color if enabled else DIM, "mono", "mm")
        if enabled:
            phase = (t * 0.9) % 1
            if stage == 4:
                phase = 1 - phase
            for i in range(3):
                dot(a + (b-a)*((phase-i*.05) % 1), 362, [WHITE, color, color][i], 5-i)
    box(55, 253, 245, 215, border=accent)
    label(78, 287, "FPGA HOST", 18, accent, "mono")
    label(78, 326, "VLIW sequencer", 23, WHITE, "bold")
    for j in range(7):
        x = 78 + 29*j
        box(x, 355, 22, 38, accent if j == int(t*6) % 7 else EDGE, EDGE, 4)
    label(78, 430, "7 engine-lets", 20, DIM)
    box(490, 253, 240, 215, border=BLUE if stage < 2 else EDGE)
    label(514, 287, "GL850G HUB", 18, BLUE, "mono")
    label(514, 326, "4 downstream ports", 20, WHITE, "bold")
    for j in range(4):
        color = [GOLD, BLUE, DIM, DIM][j] if stage else DIM
        box(513+51*j, 352, 41, 44, BG, color, 5)
        label(534+51*j, 373, str(j+1), 20, color, "mono", "mm")
    label(514, 430, "05E3:0610", 19, DIM, "mono")
    box(915, 253, 310, 215, border=accent if stage >= 2 else EDGE)
    label(936, 286, "HOLTEK   04D9:0006", 18, MINT if stage == 4 else GOLD, "mono")
    index = min(int(max(t-15, 0) * len(LED_CHASE_PATTERN)/8), len(LED_CHASE_PATTERN)-1)
    mask = LED_CHASE_PATTERN[index][0] if stage == 3 else 0
    for j, name in enumerate(("NUM", "CAPS", "SCROLL")):
        x = 944 + 85*j
        active = mask & (1 << j)
        dot(x, 330, "#255e50" if active else EDGE, 9)
        dot(x, 330, MINT if active else BG)
        label(x+15, 330, name, 15, WHITE if active else DIM, "mono")
    for row in range(3):
        for col in range(10):
            box(936+27*col, 360+22*row, 22, 16, "#293f55", EDGE, 3)
    box(984, 427, 167, 15, "#344c62", EDGE, 3)
    box(55, 504, 1170, 105, "#0e2031")
    label(80, 538, caption, 17, accent, "mono")
    if stage == 3:
        field += f"   0x{mask:02X}"
    label(80, 577, field, 26, WHITE, "bold")
    label(1197, 539, "SAME FPGA BITSTREAM" if stage < 4 else "8 BYTES PER REPORT", 17, DIM, "mono", "rm")
    label(1197, 578, ["SE0    /    51 ms", "PORT 1    /    ENABLED", "KEYBOARD    /    ADDR 3",
                       "NUM 01    CAPS 02    SCROLL 04", "DATA0    /    DATA1"][stage],
          20, accent, "mono", "rm")
    for j, (name, start, end) in enumerate(zip(("Reset", "Hub", "Speed change", "LED chase", "Polling"),
                                                (0, 5, 10, 15, 23), (5, 10, 15, 23, LENGTH))):
        x = 56 + j*236
        label(x, 650, f"0{j+1}   {name}", 18, WHITE if stage == j else DIM, "bold")
        d.line((x, 677, x+222, 677), EDGE, 4)
        if t >= start:
            d.line((x, 677, x + 222*min(1, (t-start)/(end-start)), 677), accent, 4)
    return img


if __name__ == "__main__":
    frame(20.1).save(OUT.with_suffix(".png"))
    with subprocess.Popen(["ffmpeg", "-v", "error", "-y", "-f", "rawvideo", "-pix_fmt", "rgb24",
                           "-s", "1280x720", "-r", str(FPS), "-i", "-", "-c:v", "libx264",
                           "-crf", "17", "-pix_fmt", "yuv420p", "-movflags", "+faststart",
                           str(OUT.with_suffix(".mp4"))], stdin=subprocess.PIPE) as encoder:
        for i in range(FPS*LENGTH):
            encoder.stdin.write(frame(i/FPS).tobytes())
        encoder.stdin.close()
        sys.exit(encoder.wait())
