from PIL import Image, ImageDraw, ImageFont
from pathlib import Path
import math

ROOT = Path(r"F:\ShuyuanAgent OS\assets\brand\logo")
S = 4
N = 1024
W = N * S
BG = "#071C1E"
FG = "#F5F7F2"
GOLD = "#D6A24A"
MUTED = "#8AA6A4"

FONT = r"C:\Windows\Fonts\msyh.ttc"
def font(size):
    try:
        return ImageFont.truetype(FONT, size)
    except Exception:
        return ImageFont.load_default()

def cubic(p0, p1, p2, p3, n=240):
    pts = []
    for i in range(n + 1):
        t = i / n
        u = 1 - t
        x = u*u*u*p0[0] + 3*u*u*t*p1[0] + 3*u*t*t*p2[0] + t*t*t*p3[0]
        y = u*u*u*p0[1] + 3*u*u*t*p1[1] + 3*u*t*t*p2[1] + t*t*t*p3[1]
        pts.append((x, y))
    return pts

def s_points():
    # 1024-space S cut: top edge to bottom edge, asymmetric
    return cubic((330, 112), (330, 390), (512, 390), (512, 512)) + \
           cubic((512, 512), (512, 634), (694, 634), (694, 912))[1:]

def s_points_smooth():
    # softer S: less bulge at the center, more continuous rotation
    return cubic((330, 112), (330, 320), (512, 340), (512, 512)) + \
           cubic((512, 512), (512, 684), (694, 704), (694, 912))[1:]

def trefoil_points(n=900):
    pts = []
    for i in range(n + 1):
        t = 2 * math.pi * i / n
        x = 512 + 150 * (math.sin(t) + 2 * math.sin(2 * t))
        y = 512 + 150 * (math.cos(t) - 2 * math.cos(2 * t))
        pts.append((x, y))
    return pts

def spiral_points():
    # rounded square spiral, 2.25 turns, 1024-space
    return [
        (176,176),(848,176),(848,848),(176,848),
        (176,384),(640,384),(640,640),(384,640),
        (384,512),(512,512)
    ]

def draw_polyline(draw, pts, fill, width, joint="curve"):
    draw.line([(x*S, y*S) for x, y in pts], fill=fill, width=int(width*S), joint=joint)

def band_polygon(pts, width, closed=False):
    """Build a clean constant-width band around a centerline (avoids Pillow line gaps)."""
    pts = [(float(x), float(y)) for x, y in pts]
    n = len(pts)
    left, right = [], []
    half = width / 2.0
    for i, p in enumerate(pts):
        if closed:
            prev = pts[(i - 1) % n]
            nxt = pts[(i + 1) % n]
        else:
            prev = pts[max(0, i - 1)]
            nxt = pts[min(n - 1, i + 1)]
        tx, ty = nxt[0] - prev[0], nxt[1] - prev[1]
        ln = math.hypot(tx, ty) or 1.0
        nx, ny = -ty / ln, tx / ln
        left.append((p[0] + nx * half, p[1] + ny * half))
        right.append((p[0] - nx * half, p[1] - ny * half))
    return left + list(reversed(right))

def draw_band(draw, pts, fill, width, closed=False):
    poly = band_polygon(pts, width, closed)
    draw.polygon([(x * S, y * S) for x, y in poly], fill=fill)

def render_a(color=FG, bg=None, pts=None, width=140):
    mask = Image.new("L", (W, W), 0)
    md = ImageDraw.Draw(mask)
    md.rounded_rectangle((112*S,112*S,912*S,912*S), radius=200*S, fill=255)
    draw_band(md, pts or s_points(), 0, width)
    layer = Image.new("RGBA", (W, W), (0,0,0,0))
    solid = Image.new("RGBA", (W, W), color)
    layer.paste(solid, (0,0), mask)
    if bg:
        out = Image.new("RGBA", (W, W), bg)
        out.alpha_composite(layer)
        return out.convert("RGB")
    return layer

def render_a3(color=FG, bg=None):
    return render_a(color, bg, pts=s_points_smooth(), width=128)

def render_b(color=FG, bg=None):
    layer = Image.new("RGBA", (W, W), (0,0,0,0))
    d = ImageDraw.Draw(layer)
    draw_band(d, trefoil_points(), color, 92, closed=True)
    if bg:
        out = Image.new("RGBA", (W, W), bg)
        out.alpha_composite(layer)
        return out.convert("RGB")
    return layer

def render_c(color=FG, bg=None):
    layer = Image.new("RGBA", (W, W), (0,0,0,0))
    d = ImageDraw.Draw(layer)
    # draw each segment with round joints; Pillow's line joint=curve rounds corners
    draw_polyline(d, spiral_points(), color, 104, joint="curve")
    if bg:
        out = Image.new("RGBA", (W, W), bg)
        out.alpha_composite(layer)
        return out.convert("RGB")
    return layer

def save_variants(name, render):
    # transparent master + dark/light previews
    layer = render(FG, None)
    layer.save(ROOT / f"{name}-mark.png", optimize=True)
    render(FG, BG).save(ROOT / f"{name}-dark.png", optimize=True)
    render("#111111", "#FFFFFF").save(ROOT / f"{name}-light.png", optimize=True)
    # 1024 export from 4096
    render(FG, BG).resize((N, N), Image.Resampling.LANCZOS).save(ROOT / f"{name}-1024.png", optimize=True)
    # exact small sizes for review
    for s in (128, 32, 24, 16):
        render(FG, BG).resize((s, s), Image.Resampling.LANCZOS).save(ROOT / f"{name}-{s}.png", optimize=True)

def s_path_d(smooth=True):
    if smooth:
        return "M 330 112 C 330 320 512 340 512 512 C 512 684 694 704 694 912"
    return "M 330 112 C 330 390 512 390 512 512 C 512 634 694 634 694 912"

def svg_a(pts=None, width=140, smooth=False):
    d = s_path_d(smooth)
    return f'''<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1024 1024">
  <defs>
    <mask id="cut">
      <rect width="1024" height="1024" fill="black"/>
      <rect x="112" y="112" width="800" height="800" rx="200" fill="white"/>
      <path d="{d}" fill="none" stroke="black" stroke-width="{width}" stroke-linecap="butt"/>
    </mask>
  </defs>
  <rect x="112" y="112" width="800" height="800" rx="200" fill="#F5F7F2" mask="url(#cut)"/>
</svg>
'''

def svg_line(name, pts, width, closed=True):
    d = "M " + " L ".join(f"{x:.2f} {y:.2f}" for x, y in pts) + (" Z" if closed else "")
    return f'''<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1024 1024">
  <path d="{d}" fill="none" stroke="#F5F7F2" stroke-width="{width}" stroke-linecap="round" stroke-linejoin="round"/>
</svg>
'''

# comparison board
def mark(kind, size, color=FG, bg=BG):
    render = {"a": render_a, "a3": render_a3, "b": render_b, "c": render_c}[kind]
    return render(color, bg).resize((size, size), Image.Resampling.LANCZOS)

def board():
    cell_w, cell_h = 600, 500
    Wb, Hb = cell_w * 2, cell_h * 2
    im = Image.new("RGB", (Wb, Hb), "#041214")
    d = ImageDraw.Draw(im)
    items = [
        ("a", "A · 负空间方环（粗切）", ["140 线宽的强对比版；", "16px 更醒目，中心略重。"]),
        ("a3", "A3 · 精修负空间（推荐）", ["128 线宽 + 柔和 S；", "16px 仍清晰，大尺寸更克制。"]),
        ("b", "B · 光丝拓扑结", ["单线三叶结；大尺寸优雅，", "小尺寸偏通用三环。"]),
        ("c", "C · 一画回形", ["一笔回形螺旋；像芯片走线，", "但太极暗示最弱。"]),
    ]
    for idx, (kind, title, subs) in enumerate(items):
        x0 = (idx % 2) * cell_w
        y0 = (idx // 2) * cell_h
        im.paste(mark(kind, 300), (x0 + 150, y0 + 28))
        d.text((x0 + 40, y0 + 348), title, fill="#F5F7F2", font=font(21))
        y = y0 + 382
        for line in subs:
            d.text((x0 + 40, y), line, fill=MUTED, font=font(13))
            y += 21
        for j, s in enumerate((16, 24, 32)):
            im.paste(mark(kind, s), (x0 + 40 + j * 46, y0 + 440))
            d.text((x0 + 40 + j * 46, y0 + 474), f"{s}", fill="#5A7373", font=font(10))
        d.line((x0 + cell_w - 1, y0 + 30, x0 + cell_w - 1, y0 + cell_h - 30), fill="#123033", width=1)
        if idx < 2:
            d.line((x0 + 40, y0 + cell_h - 1, x0 + cell_w - 40, y0 + cell_h - 1), fill="#123033", width=1)
    im.save(ROOT / "logo-concepts-v2.png", optimize=True)

def size_sheet(dark=True):
    sizes = (16, 24, 32, 64, 128)
    row_h = 150
    Ws, Hs = 1000, 90 + row_h * 3
    bg = "#041214" if dark else "#FFFFFF"
    fg = "#F5F7F2" if dark else "#111111"
    muted = "#8AA6A4" if dark else "#666666"
    im = Image.new("RGB", (Ws, Hs), bg)
    d = ImageDraw.Draw(im)
    d.text((40, 28), "主标尺寸识别测试 · 16 / 24 / 32 / 64 / 128px", fill=fg, font=font(22))
    x0 = 250
    for j, s in enumerate(sizes):
        d.text((x0 + j * 145, 72), f"{s}px", fill=muted, font=font(13))
    rows = [("a3", "A3 · 精修负空间"), ("b", "B · 光丝拓扑结"), ("c", "C · 一画回形")]
    for i, (kind, label) in enumerate(rows):
        y = 105 + i * row_h
        d.text((40, y + 40), label, fill=fg, font=font(16))
        for j, s in enumerate(sizes):
            im.paste(mark(kind, s, fg, bg), (x0 + j * 145, y + 10))
    im.save(ROOT / ("logo-size-test-v2.png" if dark else "logo-size-test-v2-light.png"), optimize=True)

def tianxiang_mock():
    Wm, Hm = 760, 280
    im = Image.new("RGB", (Wm, Hm), "#041214")
    d = ImageDraw.Draw(im)
    d.rounded_rectangle((64, 56, 696, 200), radius=20, fill="#0A2022", outline="#1E3A3A", width=1)
    im.paste(mark("a3", 24), (92, 102))
    d.text((132, 78), "09:41", fill="#F5F7F2", font=font(40))
    d.text((134, 132), "天象 · 灵台统御", fill="#8AA6A4", font=font(15))
    d.text((532, 84), "12月10日", fill="#D6A24A", font=font(16))
    d.text((532, 112), "星期四", fill="#8AA6A4", font=font(14))
    d.text((532, 146), "算力 42%", fill="#5FE0D0", font=font(14))
    d.text((64, 224), "A3 在 24px 天象磁贴中的实际尺寸预览；不是最终 UI", fill="#5A7373", font=font(13))
    im.save(ROOT / "concept-a3-tianxiang-mock.png", optimize=True)

if __name__ == "__main__":
    save_variants("concept-a-negative-space", render_a)
    save_variants("concept-a3-refined128", render_a3)
    save_variants("concept-b-light-knot", render_b)
    save_variants("concept-c-one-stroke", render_c)
    (ROOT / "concept-a-negative-space.svg").write_text(svg_a(width=140, smooth=False), encoding="utf-8")
    (ROOT / "concept-a3-refined128.svg").write_text(svg_a(width=128, smooth=True), encoding="utf-8")
    (ROOT / "concept-b-light-knot.svg").write_text(svg_line("b", trefoil_points(), 92), encoding="utf-8")
    (ROOT / "concept-c-one-stroke.svg").write_text(svg_line("c", spiral_points(), 104, closed=False), encoding="utf-8")
    board()
    size_sheet(True)
    size_sheet(False)
    tianxiang_mock()
    print("done")
