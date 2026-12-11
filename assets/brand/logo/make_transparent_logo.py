# Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
# SPDX-License-Identifier: Apache-2.0
"""从 4096px 透明主标重导无黑边、无背景的 logo 资产。

原 `shuyuan-logo-primary-mark.png` 的透明区域 RGB 是 (0,0,0,0)；
直接缩放会把透明黑混进边缘，产生黑边。本脚本只取 alpha 通道，
再按目标颜色重新着色，从而消除黑边。
"""

from pathlib import Path

from PIL import Image, ImageDraw, ImageFont

ROOT = Path(__file__).resolve().parent
MASTER = ROOT / "shuyuan-logo-primary-mark.png"
SVG = ROOT / "shuyuan-logo-primary.svg"

WHITE = "#F5F7F2"
DARK = "#071C1E"
MUTED = "#8AA6A4"
FONT_PATH = r"C:\Windows\Fonts\msyh.ttc"


def load_alpha() -> Image.Image:
    image = Image.open(MASTER).convert("RGBA")
    return image.getchannel("A")


def render(alpha: Image.Image, color: str, size: int) -> Image.Image:
    mask = alpha.resize((size, size), Image.Resampling.LANCZOS)
    layer = Image.new("RGBA", (size, size), color)
    layer.putalpha(mask)
    return layer


def save_pngs(alpha: Image.Image) -> None:
    for color_name, color in (("white", WHITE), ("dark", DARK)):
        for size in (2048, 1024, 512, 256, 128, 64, 32, 24, 16):
            out = render(alpha, color, size)
            out.save(
                ROOT / f"shuyuan-logo-primary-transparent-{color_name}-{size}.png",
                optimize=True,
                compress_level=9,
            )


def save_svgs() -> None:
    source = SVG.read_text(encoding="utf-8")
    current = source.replace('fill="#F5F7F2"', 'fill="currentColor"')
    dark = source.replace('fill="#F5F7F2"', f'fill="{DARK}"')
    (ROOT / "shuyuan-logo-primary-transparent-currentcolor.svg").write_text(
        current, encoding="utf-8"
    )
    (ROOT / "shuyuan-logo-primary-transparent-dark.svg").write_text(
        dark, encoding="utf-8"
    )


def font(size: int) -> ImageFont.FreeTypeFont | ImageFont.ImageFont:
    try:
        return ImageFont.truetype(FONT_PATH, size)
    except OSError:
        return ImageFont.load_default()


def checkerboard(
    size: tuple[int, int],
    cell: int = 24,
    light: str = "#F4F6F2",
    dark: str = "#DDE4DE",
) -> Image.Image:
    board = Image.new("RGB", size, light)
    draw = ImageDraw.Draw(board)
    for y in range(0, size[1], cell):
        for x in range(0, size[0], cell):
            if (x // cell + y // cell) % 2:
                draw.rectangle((x, y, x + cell, y + cell), fill=dark)
    return board


def panel(
    canvas: Image.Image,
    box: tuple[int, int, int, int],
    fill: str | Image.Image,
    label: str,
    mark: Image.Image,
    label_color: str,
) -> None:
    x0, y0, x1, y1 = box
    draw = ImageDraw.Draw(canvas)
    if isinstance(fill, Image.Image):
        canvas.paste(fill, (x0, y0))
    else:
        draw.rounded_rectangle(box, radius=24, fill=fill)
    mx = x0 + (x1 - x0 - mark.width) // 2
    my = y0 + 84
    canvas.alpha_composite(mark, (mx, my))
    draw.text(
        ((x0 + x1) // 2, y1 - 58),
        label,
        fill=label_color,
        font=font(24),
        anchor="mm",
    )


def make_preview(alpha: Image.Image) -> None:
    width, height = 1800, 1080
    canvas = checkerboard((width, height)).convert("RGBA")
    draw = ImageDraw.Draw(canvas)
    draw.rounded_rectangle((40, 28, width - 40, height - 28), radius=30, fill="#071C1E")
    draw.text((84, 64), "枢元主标 · 透明底优化", fill=WHITE, font=font(38))
    draw.text(
        (84, 116),
        "保留 A3 几何；去掉黑色背景；按 alpha 重导，消除缩小时黑边",
        fill=MUTED,
        font=font(20),
    )

    white_mark = render(alpha, WHITE, 300)
    dark_mark = render(alpha, DARK, 300)
    transparent_panel = checkerboard((500, 620), 20, "#3C5959", "#4C6B6B")

    panel(canvas, (84, 190, 584, 810), "#0B2426", "深色底 / 白色标", white_mark, WHITE)
    panel(canvas, (650, 190, 1150, 810), transparent_panel, "透明底 / 白色标", white_mark, WHITE)
    panel(canvas, (1216, 190, 1716, 810), "#F4F6F2", "浅色底 / 深色标", dark_mark, DARK)

    # 小尺寸目检：16 / 24 / 32 / 64 px
    y = 866
    draw.text((84, y - 34), "小尺寸目检（左白右深）", fill=MUTED, font=font(18))
    x = 84
    for size in (16, 24, 32, 64):
        for color, mark_color in ((WHITE, WHITE), (DARK, DARK)):
            cell = checkerboard((96, 96), 12)
            canvas.paste(cell, (x, y))
            small = render(alpha, mark_color, size)
            canvas.alpha_composite(small, (x + (96 - size) // 2, y + (96 - size) // 2))
            x += 108
        draw.text((x - 190, y + 100), f"{size}px", fill=MUTED, font=font(14))
        x += 24

    canvas.convert("RGB").save(
        ROOT / "shuyuan-logo-transparent-preview.png",
        optimize=True,
        compress_level=9,
    )


def main() -> None:
    alpha = load_alpha()
    save_pngs(alpha)
    save_svgs()
    make_preview(alpha)
    print("transparent logo assets written")


if __name__ == "__main__":
    main()
