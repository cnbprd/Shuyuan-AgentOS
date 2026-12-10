from PIL import Image, ImageDraw, ImageFont
from pathlib import Path

ROOT = Path(r"F:\ShuyuanAgent OS\assets\brand\logo")
icon = Image.open(ROOT / "shuyuan-logo-taiji-chip-1024.png").convert("RGB")

font_path = r"C:\Windows\Fonts\msyh.ttc"
def f(size, bold=False):
    try:
        return ImageFont.truetype(font_path, size)
    except Exception:
        return ImageFont.load_default()

# size ladder
sizes = [128, 64, 32, 24, 16]
pad = 28
row_h = 180
canvas_w = pad * 2 + sum(sizes) + pad * (len(sizes) - 1)
canvas_h = 260
im = Image.new("RGB", (canvas_w, canvas_h), "#071C1E")
d = ImageDraw.Draw(im)
d.text((pad, 18), "枢元 OS 主 Logo · 尺寸识别测试", fill="#E8D3A4", font=f(20))
x = pad
for s in sizes:
    thumb = icon.resize((s, s), Image.Resampling.LANCZOS)
    im.paste(thumb, (x, 72))
    d.text((x, 72 + 132), f"{s}px", fill="#8AA6A4", font=f(14))
    x += s + pad
im.save(ROOT / "shuyuan-logo-size-test-final.png", optimize=True)

# tianxiang tile mock, logo at actual 24px
W, H = 760, 280
mock = Image.new("RGB", (W, H), "#041214")
d = ImageDraw.Draw(mock)
# tile
d.rounded_rectangle((64, 56, 696, 200), radius=20, fill="#0A2022", outline="#1E3A3A", width=1)
# logo at 24px
logo24 = icon.resize((24, 24), Image.Resampling.LANCZOS)
mock.paste(logo24, (92, 102))
# text
d.text((132, 78), "09:41", fill="#F5F7F2", font=f(40))
d.text((134, 132), "天象 · 灵台统御", fill="#8AA6A4", font=f(15))
d.text((532, 84), "12月10日", fill="#D6A24A", font=f(16))
d.text((532, 112), "星期四", fill="#8AA6A4", font=f(14))
d.text((532, 146), "算力 42%", fill="#5FE0D0", font=f(14))
# annotation
d.text((64, 224), "24px 实际尺寸预览：磁贴左上角徽记", fill="#5A7373", font=f(13))
mock.save(ROOT / "shuyuan-logo-tianxiang-mock.png", optimize=True)
print("done")
