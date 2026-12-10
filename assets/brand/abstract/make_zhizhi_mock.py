from PIL import Image, ImageDraw, ImageFilter, ImageEnhance, ImageFont
from pathlib import Path

ROOT = Path(r"F:\ShuyuanAgent OS\assets\brand")
OUT = ROOT / "abstract"
OUT.mkdir(parents=True, exist_ok=True)

W, H = 1280, 720
base = Image.open(ROOT / "bootanimation" / "shuyuan-holo-sphere-1280x720.png").convert("RGB")
base = base.filter(ImageFilter.GaussianBlur(1.8))
base = ImageEnhance.Brightness(base).enhance(0.60).convert("RGBA")

# darken edges with a radial gradient
grad = Image.radial_gradient("L").resize((W, H), Image.Resampling.BILINEAR)
alpha = grad.point(lambda v: int(v * 0.62))
black = Image.new("RGBA", (W, H), (0, 0, 0, 0))
black.putalpha(alpha)
base.alpha_composite(black)

# soft "boundary" rings: outer near edge, inner closing in
ring = Image.new("RGBA", (W, H), (0, 0, 0, 0))
rd = ImageDraw.Draw(ring)
for i, inset in enumerate((0, 10, 20)):
    a = 42 - i * 12
    rd.ellipse((70 + inset, 18 + inset, 1210 - inset, 702 - inset), outline=(95, 224, 208, a), width=1)
for inset in (0, 8, 16, 24):
    rd.ellipse((286 + inset, 96 + inset, 994 - inset, 624 - inset), outline=(214, 162, 74, 38), width=1)
ring = ring.filter(ImageFilter.GaussianBlur(3.0))
base.alpha_composite(ring)

# crisp inner boundary
line = Image.new("RGBA", (W, H), (0, 0, 0, 0))
ld = ImageDraw.Draw(line)
ld.ellipse((286, 96, 994, 624), outline=(95, 224, 208, 95), width=2)
ld.ellipse((300, 110, 980, 610), outline=(214, 162, 74, 38), width=1)
# a single thin red warning edge at the very bottom, not a block
ld.line((420, 706, 860, 706), fill=(178, 84, 74, 110), width=1)
base.alpha_composite(line.filter(ImageFilter.GaussianBlur(1.2)))

# center decision panel: a light glass cutout, not a heavy modal box
panel = Image.new("RGBA", (W, H), (0, 0, 0, 0))
pd = ImageDraw.Draw(panel)
pd.rounded_rectangle((340, 214, 940, 526), radius=10, fill=(4, 12, 14, 96), outline=(74, 94, 90, 80), width=1)
# a thin top accent, not a full border
pd.line((376, 214, 640, 214), fill=(95, 224, 208, 150), width=1)
base.alpha_composite(panel)

# a short dark-red arc on the inner boundary, a warning edge rather than a block
warning = Image.new("RGBA", (W, H), (0, 0, 0, 0))
wd = ImageDraw.Draw(warning)
wd.arc((286, 96, 994, 624), 68, 112, fill=(178, 84, 74, 150), width=2)
base.alpha_composite(warning.filter(ImageFilter.GaussianBlur(0.8)))

d = ImageDraw.Draw(base)
font_path = r"C:\Windows\Fonts\msyh.ttc"
def f(size):
    try:
        return ImageFont.truetype(font_path, size)
    except Exception:
        return ImageFont.load_default()

def text(x, y, s, size, color, anchor="la"):
    d.text((x, y), s, font=f(size), fill=color, anchor=anchor)

text(376, 248, "知止 · 9905", 16, (95, 224, 208, 235))
text(376, 284, "终止 3 个任务？", 34, (245, 247, 242, 245))
text(376, 336, "此操作不可撤销，请确认。", 16, (138, 166, 164, 235))
d.line((376, 382, 496, 382), fill=(214, 162, 74, 160), width=1)

# thin-line buttons: stop is safe default
def button(x, y, w, h, label, color, hint=None):
    d.rounded_rectangle((x, y, x + w, y + h), radius=4, outline=color, width=1)
    tw = d.textlength(label, font=f(20))
    d.text((x + (w - tw) / 2, y + 12), label, font=f(20), fill=color)
    if hint:
        d.text((x + w / 2, y + h + 10), hint, font=f(12), fill=(120, 142, 140, 220), anchor="ma")

button(376, 420, 150, 50, "止", (214, 162, 74, 235), "Esc")
button(542, 420, 150, 50, "准", (178, 84, 74, 225))
# safe default focus marker
d.line((376, 476, 526, 476), fill=(214, 162, 74, 120), width=1)

text(724, 438, "默认不执行危险操作", 12, (120, 142, 140, 210))
text(40, 682, "方向示意 · 非最终 UI · 不代表已实现 ArkUI", 12, (90, 112, 110, 220))

base.convert("RGB").save(OUT / "zhizhi-jiejie-mock.png", optimize=True)
print(OUT / "zhizhi-jiejie-mock.png")
