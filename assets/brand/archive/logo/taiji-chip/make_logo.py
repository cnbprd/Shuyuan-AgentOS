from PIL import Image, ImageDraw
from pathlib import Path

OUT = Path(r"F:\ShuyuanAgent OS\assets\brand\logo")
OUT.mkdir(parents=True, exist_ok=True)
S = 4  # supersampling
W = 1024
GOLD = "#D6A24A"
DARK = "#06181A"
WHITE = "#F5F7F2"


def canvas(bg):
    im = Image.new("RGBA", (W * S, W * S), bg)
    return im, ImageDraw.Draw(im)


def sc(v):
    return int(round(v * S))


def draw_mark(d, color, stroke=56, ring=320, pin_len=88, pad=44, eye=34):
    cx = cy = W // 2
    sw = sc(stroke)
    r = sc(ring)

    # outer ring
    d.ellipse((sc(cx - ring), sc(cy - ring), sc(cx + ring), sc(cy + ring)), outline=color, width=sw)

    # taiji S-curve: top half bulges right, bottom half bulges left
    half = ring // 2
    top_bbox = (sc(cx - half), sc(cy - ring), sc(cx + half), sc(cy))
    bot_bbox = (sc(cx - half), sc(cy), sc(cx + half), sc(cy + ring))
    d.arc(top_bbox, 270, 90, fill=color, width=sw)
    d.arc(bot_bbox, 90, 270, fill=color, width=sw)

    # round only the center joint; top/bottom should merge cleanly into the ring
    d.ellipse((sc(cx - stroke / 2), sc(cy - stroke / 2), sc(cx + stroke / 2), sc(cy + stroke / 2)), fill=color)

    # chip pins + pads at four cardinal points
    pin_w = sc(36)
    pad_s = 44
    pad_gap = 8
    # vertical
    for sign in (-1, 1):
        y0 = cy + sign * ring
        y1 = cy + sign * (ring + pin_len)
        d.line((sc(cx), sc(y0), sc(cx), sc(y1)), fill=color, width=pin_w)
        py = y1 + sign * (pad_gap + pad_s / 2)
        d.rectangle((sc(cx - pad_s / 2), sc(py - pad_s / 2), sc(cx + pad_s / 2), sc(py + pad_s / 2)), fill=color)
    # horizontal
    for sign in (-1, 1):
        x0 = cx + sign * ring
        x1 = cx + sign * (ring + pin_len)
        d.line((sc(x0), sc(cy), sc(x1), sc(cy)), fill=color, width=pin_w)
        px = x1 + sign * (pad_gap + pad_s / 2)
        d.rectangle((sc(px - pad_s / 2), sc(cy - pad_s / 2), sc(px + pad_s / 2), sc(cy + pad_s / 2)), fill=color)

    # two fish eyes as circuit pads (diamonds)
    for y in (cy - ring // 2, cy + ring // 2):
        d.polygon([(sc(cx), sc(y - eye)), (sc(cx + eye), sc(y)), (sc(cx), sc(y + eye)), (sc(cx - eye), sc(y))], fill=color)


def save(im, name, size):
    im = im.resize((size, size), Image.Resampling.LANCZOS)
    im.save(OUT / name, optimize=True)
    print(OUT / name)


# app icon: square dark cyan field, gold mark
app, d = canvas(DARK)
draw_mark(d, GOLD)
app = app.resize((W, W), Image.Resampling.LANCZOS)
app.save(OUT / "shuyuan-logo-taiji-chip-1024.png", optimize=True)
for size in (512, 128, 64, 32, 24):
    save(app, f"shuyuan-logo-taiji-chip-{size}.png", size)

# transparent mark: for overlays, no background
mark, d = canvas((0, 0, 0, 0))
draw_mark(d, GOLD)
mark = mark.resize((W, W), Image.Resampling.LANCZOS)
mark.save(OUT / "shuyuan-logo-taiji-chip-mark-1024.png", optimize=True)
save(mark, "shuyuan-logo-taiji-chip-mark-512.png", 512)

# white line version: terminal / Zhizhi authority context
white, d = canvas((0, 0, 0, 0))
draw_mark(d, WHITE)
white = white.resize((W, W), Image.Resampling.LANCZOS)
white.save(OUT / "shuyuan-logo-taiji-chip-white-1024.png", optimize=True)
save(white, "shuyuan-logo-taiji-chip-white-512.png", 512)

