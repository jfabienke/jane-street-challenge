"""Regenerate the README logic-analyzer sweep from the RTL regression benches."""
from pathlib import Path
from tempfile import TemporaryDirectory

from PIL import Image, ImageDraw, ImageFont

from capture import ROOT, get_rows


SIZE = (1120, 604)
LEFT, RIGHT = 292, 1082
TOP, ROW_HEIGHT = 82, 78
GREEN, AMBER = "#92edb4", "#ffce86"
BRIGHT, MUTED = "#e2ece1", "#a9c2ae"


def font(size, bold=False):
    names = (["Arial Bold.ttf", "DejaVuSans-Bold.ttf"] if bold else
             ["Menlo.ttc", "DejaVuSansMono.ttf"])
    for name in names:
        try:
            return ImageFont.truetype(name, size)
        except OSError:
            continue
    return ImageFont.load_default(size=size)


def board(rows):
    panel = Image.new("RGB", SIZE, "#19241f")
    d = ImageDraw.Draw(panel)
    d.rounded_rectangle((5, 5, 1114, 598), radius=20, outline="#53685a", width=2)
    d.text((27, 19), "Protocol emulator", font=font(32, bold=True), fill=BRIGHT)
    d.ellipse((895, 36, 903, 44), fill=GREEN)
    d.text((914, 29), "RTL LOGIC CAPTURE", font=font(16), fill=BRIGHT)
    d.rounded_rectangle((18, TOP-8, 1101, TOP+6*ROW_HEIGHT), 12,
                        fill="#0e1e18", outline="#425d4b")
    small, scale, title = font(13), font(14), font(23, bold=True)
    for i, (name, caption, channels) in enumerate(rows):
        y = TOP + i * ROW_HEIGHT
        count = len(channels[0][1])
        if i:
            d.line((30, y-5, 1090, y-5), fill="#345040")
        d.text((33, y+5), name, font=title, fill=BRIGHT)
        d.text((33, y+40), caption, font=small, fill=MUTED)
        for tick in range(0, count, 16):
            x = LEFT + round((RIGHT-LEFT)*tick/count)
            color = "#385342" if tick % 64 == 0 else "#263b30"
            d.line((x, y+1, x, y+66), fill=color)
        d.text((RIGHT, y-1), f"{count} clk", anchor="rt", font=small, fill=MUTED)
        for j, (pin, _) in enumerate(channels):
            label_y = y + (21 + 25*j if len(channels) == 2 else 31)
            d.text((LEFT-15, label_y), pin, font=scale, anchor="rm",
                   fill=(GREEN, AMBER)[j])
        if name == "USB LS":
            # Window relative to SE0 is verified in capture.get_rows().
            start = LEFT + round((RIGHT-LEFT)*144/count)
            end = LEFT + round((RIGHT-LEFT)*176/count)
            d.rectangle((start, y+19, end-1, y+63), fill="#344134")
            d.text(((start+end)//2, y+2), "SE0", font=small, anchor="mt", fill=BRIGHT)
    d.text((33, 566), "Falling-edge samples", font=scale, fill=MUTED)
    d.text((RIGHT, 566), "Grid  16 core clocks/div   |   Independent time scale per row",
           font=scale, anchor="rt", fill=MUTED)
    return panel


def draw_traces(panel, rows):
    d = ImageDraw.Draw(panel)
    for i, (name, _, channels) in enumerate(rows):
        y = TOP + i*ROW_HEIGHT
        for j, (_, values) in enumerate(channels):
            if len(channels) == 1 or name == "USB LS":
                high, low = y+23, y+57
            else:
                high, low = y+14+j*29, y+32+j*29
            color = (GREEN, AMBER)[j]
            points = [(LEFT, (low, high)[values[0]])]
            for tick in range(1, len(values)):
                if values[tick] != values[tick-1]:
                    x = LEFT + round((RIGHT-LEFT)*tick/len(values))
                    points.extend([(x, points[-1][1]), (x, (low, high)[values[tick]])])
            points.append((RIGHT, points[-1][1]))
            d.line(points, fill=color, width=2)
            if name == "USB LS" and j == 1:
                # At SE0 the traces coincide. Show both colors on the same low rail.
                for tick, (dp, dm) in enumerate(zip(channels[0][1], values)):
                    if dp == dm == 0 and tick % 4 < 2:
                        x0 = LEFT + round((RIGHT-LEFT)*tick/len(values))
                        x1 = LEFT + round((RIGHT-LEFT)*(tick+1)/len(values))
                        d.line((x0, low, x1, low), fill=GREEN, width=2)


def render(rows, output):
    panel = board(rows)
    full = panel.copy()
    draw_traces(full, rows)
    ghost = Image.blend(panel, full, .30)
    palette = full.quantize(colors=128)
    frames = []

    def append(rgb):
        frames.append(rgb.quantize(palette=palette, dither=Image.Dither.NONE))

    # The first frame is also a readable still for clients that disable animation.
    append(full)
    for i in range(1, 7):
        append(Image.blend(full, ghost, i/6))
    for i in range(1, 73):
        edge = LEFT + round((RIGHT-LEFT)*i/72)
        frame = ghost.copy()
        box = (LEFT, TOP, edge+1, TOP+len(rows)*ROW_HEIGHT)
        frame.paste(full.crop(box), box[:2])
        if edge < RIGHT:
            ImageDraw.Draw(frame).line((edge, TOP, edge, box[3]-5), fill="#668d72")
        append(frame)

    with TemporaryDirectory(dir=output.parent) as temp:
        gif = Path(temp) / output.name
        frames[0].save(gif, save_all=True, append_images=frames[1:], loop=0,
                       duration=[1200]+[70]*6+[50]*72, disposal=1, optimize=False)
        gif.replace(output)


if __name__ == "__main__":
    target = ROOT / "docs/architecture/oscilloscope-sweep.gif"
    render(get_rows(), target)
    print(target)
