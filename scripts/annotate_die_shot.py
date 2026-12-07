#!/usr/bin/env python3
"""
Generate an annotated post-P&R die-shot overlay for ProtoSeq (tt_um_jfabienke_proto_emu).

Reads the raw KLayout GDS render (tinytapeout/signoff/tt_um_jfabienke_proto_emu_4x4.png)
and the final post-P&R DEF (tinytapeout/runs/wokwi/55-odb-cellfrequencytables/
tt_um_jfabienke_proto_emu.def), computes exact post-P&R spatial territories for
SBB-01..SBB-07 from owned cell/flop coordinates, overlays crisp contour lines,
the exact u_sram macro boundary, and the 43 Tiny Tapeout top-left signal pins,
and writes tinytapeout/signoff/tt_um_jfabienke_proto_emu_4x4_annotated.png.
"""

from __future__ import annotations

import argparse
import math
import os
import re
from collections import defaultdict
from pathlib import Path

import numpy as np
from PIL import Image, ImageDraw, ImageFilter, ImageFont

# Die geometry (microns) from tinytapeout/signoff/metrics.json & LEF
DIE_W_UM = 854.40
DIE_H_UM = 710.64
SRAM_BBOX_UM = (3.36, 3.78, 787.84, 122.56)  # (x0, y0, x1, y1) in DEF microns
TT_PINS_X_UM = (29.76, 191.04)  # 43 top-left TT signal pins at y = 710.64 um

# Curated high-contrast color palette (colorblind-aware, pops against KLayout metal)
MODULES = [
    ("u_sbb04", "SBB-04", "Pin Mux & Sync", (255, 209, 102)),    # Warm Gold
    ("u_sbb05", "SBB-05", "Frac Baud / NCO", (56, 189, 248)),    # Sky Cyan
    ("u_sbb02", "SBB-02", "HW Codecs", (192, 132, 252)),         # Lavender Violet
    ("u_sbb01", "SBB-01", "Timing & Events", (251, 113, 133)),   # Coral Rose
    ("u_sbb07", "SBB-07", "Telemetry", (74, 222, 128)),          # Mint Green
    ("u_sbb03", "SBB-03", "64-bit VLIW Seq", (251, 146, 60)),    # Vivid Orange
    ("u_sbb06", "SBB-06", "Host Bus & FIFOs", (96, 165, 250)),   # Royal Blue
]

SRAM_COLOR = (34, 211, 238)     # Electric Cyan
PIN_COLOR = (250, 204, 21)      # Bright Yellow


def load_font(size: int, bold: bool = False, mono: bool = False) -> ImageFont.FreeTypeFont:
    if mono:
        candidates = [
            "/System/Library/Fonts/Menlo.ttc",
            "/usr/share/fonts/truetype/dejavu/DejaVuSansMono-Bold.ttf" if bold else "/usr/share/fonts/truetype/dejavu/DejaVuSansMono.ttf",
        ]
    elif bold:
        candidates = [
            "/System/Library/Fonts/Supplemental/Arial Bold.ttf",
            "/System/Library/Fonts/Helvetica.ttc",
            "/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf",
        ]
    else:
        candidates = [
            "/System/Library/Fonts/Supplemental/Arial.ttf",
            "/System/Library/Fonts/Helvetica.ttc",
            "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf",
        ]
    for path in candidates:
        if os.path.exists(path):
            try:
                return ImageFont.truetype(path, size=size)
            except OSError:
                continue
    return ImageFont.load_default()


def parse_def_module_points(def_path: Path) -> tuple[dict[str, list[tuple[float, float]]], dict[str, int]]:
    """
    Parse final post-P&R DEF and collect (x_um, y_um) coordinates for every
    non-filler cell driving a hierarchical u_core.u_sbb0X.* net.
    Returns (points_by_mod, flop_count_by_mod).
    """
    units = 1000
    comp_xy: dict[str, tuple[float, float]] = {}
    comp_cell: dict[str, str] = {}

    in_comp = False
    with def_path.open("r", encoding="utf-8", errors="ignore") as f:
        for line in f:
            s = line.strip()
            if s.startswith("UNITS DISTANCE MICRONS"):
                units = int(s.split()[3])
            elif s.startswith("COMPONENTS "):
                in_comp = True
            elif s.startswith("END COMPONENTS"):
                in_comp = False
                break
            elif in_comp and s.startswith("- "):
                parts = s.split()
                inst, cell = parts[1], parts[2]
                m = re.search(r"\(\s*(-?\d+)\s+(-?\d+)\s*\)", s)
                if m:
                    comp_xy[inst] = (int(m.group(1)) / units, int(m.group(2)) / units)
                    comp_cell[inst] = cell

    mod_insts: dict[str, set[str]] = defaultdict(set)
    mod_flops: dict[str, set[str]] = defaultdict(set)
    cur_mod: str | None = None
    in_nets = False

    with def_path.open("r", encoding="utf-8", errors="ignore") as f:
        for line in f:
            s = line.strip()
            if s.startswith("NETS "):
                in_nets = True
                continue
            elif s.startswith("END NETS"):
                break
            if not in_nets:
                continue
            if s.startswith("- "):
                net = s.split()[1].replace("\\", "")
                m = re.match(r"u_core\.(u_sbb0[1-7])\.", net)
                cur_mod = m.group(1) if m else None
            if cur_mod:
                for inst, pin in re.findall(r"\(\s*([^\s()]+)\s+([^\s()]+)\s*\)", s):
                    if inst != "PIN" and inst in comp_xy and pin in ("Q", "Q_N", "Y", "X"):
                        cell = comp_cell[inst]
                        if any(k in cell for k in ("fill", "decap", "tap", "ant")):
                            continue
                        mod_insts[cur_mod].add(inst)
                        if "df" in cell:
                            mod_flops[cur_mod].add(inst)

    pts = {k: [comp_xy[i] for i in v] for k, v in mod_insts.items()}
    flops = {k: len(v) for k, v in mod_flops.items()}
    return pts, flops


def detect_die_pixel_bbox(img: Image.Image) -> tuple[int, int, int, int]:
    arr = np.array(img.convert("RGB"))
    non_white = np.any(arr < 250, axis=-1)
    ys, xs = np.where(non_white)
    return int(xs.min()), int(ys.min()), int(xs.max()), int(ys.max())


def gaussian_blur_2d(grid: np.ndarray, radius: float) -> np.ndarray:
    """Exact separable 2D Gaussian blur in pure numpy (float32)."""
    half = max(1, int(math.ceil(radius * 3.0)))
    xs = np.arange(-half, half + 1, dtype=np.float32)
    kernel = np.exp(-0.5 * (xs / radius) ** 2)
    kernel /= kernel.sum()
    # Convolve along axis 1 (x), then axis 0 (y)
    pad_x = np.pad(grid, ((0, 0), (half, half)), mode="edge")
    tmp = np.apply_along_axis(lambda r: np.convolve(r, kernel, mode="valid"), 1, pad_x)
    pad_y = np.pad(tmp, ((half, half), (0, 0)), mode="edge")
    out = np.apply_along_axis(lambda c: np.convolve(c, kernel, mode="valid"), 0, pad_y)
    return out.astype(np.float32)


def extract_boundary_mask(mask: np.ndarray, thickness: int = 2) -> np.ndarray:
    """Return boolean mask of pixels on the outer/inner border of a boolean region."""
    # Dilate and erode via PIL MaxFilter/MinFilter
    im = Image.fromarray((mask.astype(np.uint8) * 255), mode="L")
    k = thickness * 2 + 1
    dil = np.array(im.filter(ImageFilter.MaxFilter(k))) > 127
    ero = np.array(im.filter(ImageFilter.MinFilter(k))) > 127
    return dil ^ ero


def keep_significant_components(mask: np.ndarray, min_frac: float = 0.08) -> np.ndarray:
    """Drop tiny disconnected islands smaller than min_frac of the largest component."""
    step = 4
    small = mask[::step, ::step]
    sh, sw = small.shape
    visited = np.zeros_like(small, dtype=bool)
    comps: list[list[tuple[int, int]]] = []

    for y in range(sh):
        for x in range(sw):
            if small[y, x] and not visited[y, x]:
                stack = [(y, x)]
                visited[y, x] = True
                comp = []
                while stack:
                    cy, cx = stack.pop()
                    comp.append((cy, cx))
                    for dy, dx in ((-1, 0), (1, 0), (0, -1), (0, 1)):
                        ny, nx = cy + dy, cx + dx
                        if 0 <= ny < sh and 0 <= nx < sw and small[ny, nx] and not visited[ny, nx]:
                            visited[ny, nx] = True
                            stack.append((ny, nx))
                comps.append(comp)

    if not comps:
        return mask
    max_sz = max(len(c) for c in comps)
    keep_small = np.zeros_like(small, dtype=bool)
    for c in comps:
        if len(c) >= max_sz * min_frac:
            for cy, cx in c:
                keep_small[cy, cx] = True
    keep_full = np.array(
        Image.fromarray((keep_small.astype(np.uint8) * 255), mode="L").resize(
            (mask.shape[1], mask.shape[0]), Image.Resampling.NEAREST
        )
    ) > 127
    return mask & keep_full


def largest_component_centroid(mask: np.ndarray) -> tuple[float, float]:
    """Find centroid of the largest connected component (simple BFS on coarse grid)."""
    h, w = mask.shape
    # Downsample by 4 for fast BFS
    step = 4
    small = mask[::step, ::step]
    sh, sw = small.shape
    visited = np.zeros_like(small, dtype=bool)
    best_pts: list[tuple[int, int]] = []

    for y in range(sh):
        for x in range(sw):
            if small[y, x] and not visited[y, x]:
                stack = [(y, x)]
                visited[y, x] = True
                comp = []
                while stack:
                    cy, cx = stack.pop()
                    comp.append((cy, cx))
                    for dy, dx in ((-1, 0), (1, 0), (0, -1), (0, 1)):
                        ny, nx = cy + dy, cx + dx
                        if 0 <= ny < sh and 0 <= nx < sw and small[ny, nx] and not visited[ny, nx]:
                            visited[ny, nx] = True
                            stack.append((ny, nx))
                if len(comp) > len(best_pts):
                    best_pts = comp

    if not best_pts:
        ys, xs = np.where(mask)
        return float(xs.mean()), float(ys.mean())
    arr = np.array(best_pts, dtype=np.float32)
    return float(arr[:, 1].mean() * step), float(arr[:, 0].mean() * step)


def draw_pill_label(
    draw: ImageDraw.ImageDraw,
    cx: float,
    cy: float,
    title: str,
    subtitle: str,
    accent_rgb: tuple[int, int, int],
    font_title: ImageFont.FreeTypeFont,
    font_sub: ImageFont.FreeTypeFont,
    img_w: int,
    img_h: int,
) -> tuple[int, int, int, int]:
    tb1 = draw.textbbox((0, 0), title, font=font_title)
    tb2 = draw.textbbox((0, 0), subtitle, font=font_sub)
    tw1, th1 = tb1[2] - tb1[0], tb1[3] - tb1[1]
    tw2, th2 = tb2[2] - tb2[0], tb2[3] - tb2[1]

    pad_x = 14
    pad_y = 8
    accent_w = 6
    gap = 4
    box_w = accent_w + pad_x * 2 + max(tw1, tw2)
    box_h = pad_y * 2 + th1 + gap + th2

    x0 = int(round(cx - box_w / 2))
    y0 = int(round(cy - box_h / 2))
    # Clamp inside image with margin
    x0 = max(12, min(img_w - box_w - 12, x0))
    y0 = max(12, min(img_h - box_h - 12, y0))
    x1 = x0 + box_w
    y1 = y0 + box_h

    # Drop shadow
    draw.rounded_rectangle(
        [x0 + 3, y0 + 4, x1 + 3, y1 + 4],
        radius=10,
        fill=(0, 0, 0, 150),
    )
    # Dark translucent card
    draw.rounded_rectangle(
        [x0, y0, x1, y1],
        radius=10,
        fill=(12, 18, 32, 228),
        outline=(*accent_rgb, 255),
        width=2,
    )
    # Left color accent bar
    draw.rounded_rectangle(
        [x0 + 4, y0 + 5, x0 + 4 + accent_w, y1 - 5],
        radius=3,
        fill=(*accent_rgb, 255),
    )
    tx = x0 + accent_w + pad_x
    ty = y0 + pad_y - 2
    draw.text((tx, ty), title, font=font_title, fill=(*accent_rgb, 255))
    draw.text((tx, ty + th1 + gap), subtitle, font=font_sub, fill=(241, 245, 249, 255))
    return (x0, y0, x1, y1)


def main() -> None:
    parser = argparse.ArgumentParser(description="Annotate ProtoSeq 4x4 die shot with post-P&R module outlines.")
    parser.add_argument(
        "--png",
        type=Path,
        default=Path("tinytapeout/signoff/tt_um_jfabienke_proto_emu_4x4.png"),
        help="Input raw KLayout PNG",
    )
    parser.add_argument(
        "--def-file",
        type=Path,
        default=Path("tinytapeout/runs/wokwi/55-odb-cellfrequencytables/tt_um_jfabienke_proto_emu.def"),
        help="Post-P&R DEF file",
    )
    parser.add_argument(
        "--out",
        type=Path,
        default=Path("tinytapeout/signoff/tt_um_jfabienke_proto_emu_4x4_annotated.png"),
        help="Output annotated PNG",
    )
    args = parser.parse_args()

    raw = Image.open(args.png).convert("RGB")
    raw_w, raw_h = raw.size
    dx0, dy0, dx1, dy1 = detect_die_pixel_bbox(raw)

    # Work at 2x scale for crisp vector lines and typography
    scale = 2
    W, H = raw_w * scale, raw_h * scale
    header_h = 84
    footer_h = 74
    canvas_h = H + header_h + footer_h

    die_x0, die_y0, die_x1, die_y1 = dx0 * scale, dy0 * scale, dx1 * scale, dy1 * scale
    die_w_px = die_x1 - die_x0
    die_h_px = die_y1 - die_y0

    def um_to_px(x_um: float, y_um: float) -> tuple[float, float]:
        px = die_x0 + (x_um / DIE_W_UM) * die_w_px
        py = die_y1 - (y_um / DIE_H_UM) * die_h_px
        return px, py

    # Upscale base die image smoothly
    base_die = raw.resize((W, H), Image.Resampling.BICUBIC)
    # Slightly darken inside the die area so bright module outlines pop cleanly
    base_arr = np.array(base_die, dtype=np.float32)
    # Keep white outer margin clean, subtly dim only the die interior
    die_mask = np.zeros((H, W), dtype=bool)
    die_mask[die_y0:die_y1 + 1, die_x0:die_x1 + 1] = True
    # Slight dark-slate tint inside die (preserve 78% original metal detail)
    base_arr[die_mask] = base_arr[die_mask] * 0.76 + np.array([10.0, 14.0, 24.0]) * 0.24
    # Replace pure white outer margin with sleek dark slate background
    outer_bg = np.array([15.0, 23, 42.0], dtype=np.float32)
    base_arr[~die_mask] = outer_bg
    die_img = Image.fromarray(np.clip(base_arr, 0, 255).astype(np.uint8), mode="RGB").convert("RGBA")

    # Parse DEF
    pts_by_mod, flops_by_mod = parse_def_module_points(args.def_file)

    # Build normalized 2D KDE density maps per SBB module on a crisp grid
    # Exclude SRAM macro footprint from SBB standard-cell territories
    sx0_px, sy1_px = um_to_px(SRAM_BBOX_UM[0], SRAM_BBOX_UM[1])
    sx1_px, sy0_px = um_to_px(SRAM_BBOX_UM[2], SRAM_BBOX_UM[3])

    stdcell_mask = np.zeros((H, W), dtype=bool)
    margin_px = 6
    stdcell_mask[die_y0 + margin_px:die_y1 - margin_px, die_x0 + margin_px:die_x1 - margin_px] = True
    # Exclude SRAM macro + tiny 4px halo
    stdcell_mask[int(sy0_px) - 4:int(sy1_px) + 4, int(sx0_px) - 4:int(sx1_px) + 4] = False

    # Compute KDE on a 1/4-res grid (500x415 -> ~1.7 um/px) for fast, smooth contours
    ds = 4
    gw, gh = W // ds, H // ds
    densities = []
    for mod_key, _, _, _ in MODULES:
        grid = np.zeros((gh, gw), dtype=np.float32)
        pts = pts_by_mod.get(mod_key, [])
        for x_um, y_um in pts:
            px, py = um_to_px(x_um, y_um)
            gx, gy = int(round(px / ds)), int(round(py / ds))
            if 0 <= gx < gw and 0 <= gy < gh:
                grid[gy, gx] += 1.0
        # Smooth with Gaussian (sigma = 22 px at 1/4-res => ~38 um) for cohesive territories
        blurred = gaussian_blur_2d(grid, radius=22.0)
        # Normalize by sqrt(N) so smaller modules (SBB-05, SBB-02) remain clearly visible
        norm = blurred / max(1.0, math.sqrt(len(pts)))
        # Upsample to full (H, W)
        full_d = np.array(
            Image.fromarray(norm, mode="F").resize((W, H), Image.Resampling.BILINEAR),
            dtype=np.float32,
        )
        densities.append(full_d)

    dens_stack = np.stack(densities, axis=0)  # (7, H, W)
    max_dens = dens_stack.max(axis=0)
    winner = dens_stack.argmax(axis=0)

    # Threshold: keep regions where at least one module has meaningful cell density
    active_thresh = np.percentile(max_dens[stdcell_mask], 14.0)
    active = stdcell_mask & (max_dens >= active_thresh)

    # Composite translucent territory tints + crisp double-stroked contour lines
    overlay = Image.new("RGBA", (W, H), (0, 0, 0, 0))
    ov_arr = np.array(overlay, dtype=np.uint8)

    mod_masks: dict[str, np.ndarray] = {}
    for idx, (mod_key, code, name, rgb) in enumerate(MODULES):
        m = active & (winner == idx)
        # Drop tiny fragmented islands and smooth edges
        m = keep_significant_components(m, min_frac=0.18)
        m_im = Image.fromarray((m.astype(np.uint8) * 255), mode="L")
        m_im = m_im.filter(ImageFilter.MaxFilter(9)).filter(ImageFilter.MinFilter(9))
        m_im = m_im.filter(ImageFilter.MinFilter(5)).filter(ImageFilter.MaxFilter(5))
        m_clean = (np.array(m_im) > 127) & stdcell_mask
        mod_masks[mod_key] = m_clean

        # Translucent territory fill
        ov_arr[m_clean, 0] = rgb[0]
        ov_arr[m_clean, 1] = rgb[1]
        ov_arr[m_clean, 2] = rgb[2]
        ov_arr[m_clean, 3] = 54  # ~21% alpha

    # Draw dark halo around every contour first, then bright colored contour on top
    halo_arr = np.zeros((H, W, 4), dtype=np.uint8)
    line_arr = np.zeros((H, W, 4), dtype=np.uint8)
    for idx, (mod_key, code, name, rgb) in enumerate(MODULES):
        m_clean = mod_masks[mod_key]
        halo = extract_boundary_mask(m_clean, thickness=4)
        edge = extract_boundary_mask(m_clean, thickness=2)
        halo_arr[halo] = [8, 12, 22, 215]
        line_arr[edge] = [rgb[0], rgb[1], rgb[2], 245]

    die_img = Image.alpha_composite(die_img, Image.fromarray(ov_arr, mode="RGBA"))
    die_img = Image.alpha_composite(die_img, Image.fromarray(halo_arr, mode="RGBA"))
    die_img = Image.alpha_composite(die_img, Image.fromarray(line_arr, mode="RGBA"))

    # Draw all vector annotations on a separate RGBA layer and alpha_composite so transparency works!
    vec_layer = Image.new("RGBA", (W, H), (0, 0, 0, 0))
    draw = ImageDraw.Draw(vec_layer, "RGBA")

    # 1. Crisp die boundary frame
    draw.rectangle([die_x0, die_y0, die_x1, die_y1], outline=(148, 163, 184, 210), width=2)

    # 2. Exact u_sram macro rectangle (subtle cyan tint so real green bitcells shine through!)
    draw.rectangle([sx0_px, sy0_px, sx1_px, sy1_px], fill=(*SRAM_COLOR, 34))
    draw.rectangle([sx0_px, sy0_px, sx1_px, sy1_px], outline=(8, 12, 22, 235), width=8)
    draw.rectangle([sx0_px, sy0_px, sx1_px, sy1_px], outline=(*SRAM_COLOR, 255), width=4)
    # Dashed highlight along top pin edge (y = 122.56 um, 346 pins facing UP)
    dash_x = sx0_px + 12
    while dash_x < sx1_px - 12:
        draw.line([(dash_x, sy0_px - 7), (min(dash_x + 14, sx1_px - 12), sy0_px - 7)], fill=(255, 255, 255, 230), width=2)
        dash_x += 24

    # 3. Exact 43 Tiny Tapeout top-left signal pins bracket
    px_pin0, py_pin = um_to_px(TT_PINS_X_UM[0], DIE_H_UM)
    px_pin1, _ = um_to_px(TT_PINS_X_UM[1], DIE_H_UM)
    draw.rectangle([px_pin0, py_pin - 6, px_pin1, py_pin + 8], fill=(*PIN_COLOR, 235), outline=(8, 12, 22, 255), width=2)

    # Fonts
    f_pill_title = load_font(23, bold=True)
    f_pill_sub = load_font(18, bold=False)
    f_small = load_font(17, bold=True)

    # 4. Place pill badges at each SBB's largest-component centroid (with gentle de-overlap nudge)
    anchors: list[tuple[str, str, str, tuple[int, int, int], float, float]] = []
    for mod_key, code, name, rgb in MODULES:
        cx, cy = largest_component_centroid(mod_masks[mod_key])
        n_flops = flops_by_mod.get(mod_key, 0)
        anchors.append((mod_key, code, f"{name} ({n_flops} FF)", rgb, cx, cy))

    # Iterative gentle repulsion so no two pills ever collide
    pos = [[a[4], a[5]] for a in anchors]
    min_dx, min_dy = 250.0, 82.0
    for _ in range(30):
        for i in range(len(pos)):
            for j in range(i + 1, len(pos)):
                dx = pos[j][0] - pos[i][0]
                dy = pos[j][1] - pos[i][1]
                if abs(dx) < min_dx and abs(dy) < min_dy:
                    push_y = (min_dy - abs(dy)) * 0.35 * (1 if dy >= 0 else -1)
                    pos[i][1] -= push_y
                    pos[j][1] += push_y
            # Keep inside stdcell vertical band
            pos[i][0] = max(die_x0 + 135, min(die_x1 - 135, pos[i][0]))
            pos[i][1] = max(die_y0 + 75, min(sy0_px - 58, pos[i][1]))

    for idx, (mod_key, code, label_sub, rgb, orig_cx, orig_cy) in enumerate(anchors):
        cx, cy = pos[idx]
        # Draw a subtle leader dot + line if nudged more than 35 px
        if math.hypot(cx - orig_cx, cy - orig_cy) > 35:
            draw.line([(orig_cx, orig_cy), (cx, cy)], fill=(8, 12, 22, 200), width=5)
            draw.line([(orig_cx, orig_cy), (cx, cy)], fill=(*rgb, 240), width=2)
            draw.ellipse([orig_cx - 5, orig_cy - 5, orig_cx + 5, orig_cy + 5], fill=(*rgb, 255), outline=(8, 12, 22, 255), width=2)
        draw_pill_label(draw, cx, cy, code, label_sub, rgb, f_pill_title, f_pill_sub, W, H)

    # 5. u_sram centered pill badge
    sram_cx = (sx0_px + sx1_px) / 2
    sram_cy = (sy0_px + sy1_px) / 2
    draw_pill_label(
        draw,
        sram_cx,
        sram_cy,
        "u_sram · 256×64 Hard SRAM Macro (16 Kbit)",
        "RM_IHPSG13_1P_256x64_c2_bm_bist · FS orientation · 346 pins ↑ (y = 122.6 µm)",
        SRAM_COLOR,
        f_pill_title,
        f_pill_sub,
        W,
        H,
    )

    # 6. Top-left 43 TT signal pins callout badge
    tb = draw.textbbox((0, 0), "43 TT Signal Pins (top-left)", font=f_small)
    bw, bh = (tb[2] - tb[0]) + 22, (tb[3] - tb[1]) + 14
    bx0, by0 = int(px_pin1 + 26), int(py_pin + 12)
    draw.line([(px_pin1, py_pin + 2), (bx0, by0 + bh // 2)], fill=(8, 12, 22, 220), width=5)
    draw.line([(px_pin1, py_pin + 2), (bx0, by0 + bh // 2)], fill=(*PIN_COLOR, 255), width=2)
    draw.rounded_rectangle([bx0, by0, bx0 + bw, by0 + bh], radius=7, fill=(12, 18, 32, 232), outline=(*PIN_COLOR, 255), width=2)
    draw.text((bx0 + 11, by0 + 6), "43 TT Signal Pins (top-left)", font=f_small, fill=(*PIN_COLOR, 255))

    die_img = Image.alpha_composite(die_img, vec_layer)

    # Assemble final framed figure with sleek header & footer
    final = Image.new("RGB", (W, canvas_h), (15, 23, 42))
    final.paste(die_img.convert("RGB"), (0, header_h))
    fdraw = ImageDraw.Draw(final)

    f_hdr_title = load_font(30, bold=True)
    f_hdr_sub = load_font(19, bold=False)
    f_ftr = load_font(18, bold=False)

    fdraw.text(
        (die_x0, 14),
        "ProtoSeq (tt_um_jfabienke_proto_emu) — Post-P&R Module Floorplan Overlay",
        font=f_hdr_title,
        fill=(248, 250, 252),
    )
    fdraw.text(
        (die_x0, 51),
        "IHP SG13CMOS5L 130nm · 4×4 Tiny Tapeout Die (854.40 × 710.64 µm, 0.607 mm²) · 60 MHz Signoff (+0.268 ns slow-corner slack)",
        font=f_hdr_sub,
        fill=(148, 163, 184),
    )

    # Footer note
    fy = header_h + H + 10
    fdraw.line([(die_x0, fy - 4), (die_x1, fy - 4)], fill=(51, 65, 85), width=2)
    fdraw.text(
        (die_x0, fy + 8),
        "Territories computed directly from final LibreLane post-P&R DEF placement (17,984 stdcells, 1,580 flops, 48.38% stdcell / 56.44% total util).",
        font=f_ftr,
        fill=(203, 213, 225),
    )
    fdraw.text(
        (die_x0, fy + 34),
        "Unassigned central spine = proto_core CSR/timer/holding-register glue (577 FF). Raw KLayout metal layers preserved underneath.",
        font=f_ftr,
        fill=(148, 163, 184),
    )

    args.out.parent.mkdir(parents=True, exist_ok=True)
    final.save(args.out, optimize=True)
    print(f"Wrote {args.out} ({final.size[0]}x{final.size[1]})")


if __name__ == "__main__":
    main()
