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


def save_hero_pngs(alpha: Image.Image) -> None:
    """玄青底成片：保留“中间黑 S、左右白瓣”的观感，用于头像/图标/深底海报。"""
    for size in (2048, 1024, 512, 256, 128, 64, 32, 16):
        tile = Image.new("RGBA", (size, size), DARK)
        tile.alpha_composite(render(alpha, WHITE, size))
        tile.convert("RGB").save(
            ROOT / f"shuyuan-logo-primary-hero-dark-{size}.png",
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
    outline: str | None = None,
) -> None:
    x0, y0, x1, y1 = box
    draw = ImageDraw.Draw(canvas)
    if isinstance(fill, Image.Image):
        mask = Image.new("L", fill.size, 0)
        ImageDraw.Draw(mask).rounded_rectangle(
            (0, 0, fill.width - 1, fill.height - 1), radius=24, fill=255
        )
        canvas.paste(fill, (x0, y0), mask)
    else:
        draw.rounded_rectangle(
            box,
            radius=24,
            fill=fill,
            outline=outline,
            width=2 if outline else 0,
        )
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
    canvas = Image.new("RGBA", (width, height), "#E7ECE6")
    draw = ImageDraw.Draw(canvas)
    draw.rounded_rectangle(
        (40, 28, width - 40, height - 28),
        radius=30,
        fill="#F6F8F3",
        outline="#D6DED7",
        width=2,
    )
    draw.text((84, 64), "枢元主标 · 透明底定稿", fill=DARK, font=font(38))
    draw.text(
        (84, 116),
        "几何不变；去掉烘焙底色；按 alpha 重着色，缩小时无黑边",
        fill="#5C6C69",
        font=font(20),
    )

    white_mark = render(alpha, WHITE, 300)
    dark_mark = render(alpha, DARK, 300)
    transparent_panel = checkerboard((500, 620), 20, "#3C5959", "#4C6B6B")

    panel(canvas, (84, 190, 584, 810), DARK, "玄青底 / 白色标", white_mark, WHITE)
    panel(canvas, (650, 190, 1150, 810), transparent_panel, "透明底 / 白色标", white_mark, WHITE)
    panel(
        canvas,
        (1216, 190, 1716, 810),
        "#F4F6F2",
        "浅色底 / 深色标",
        dark_mark,
        DARK,
        outline="#D6DED7",
    )

    # 小尺寸目检：16 / 24 / 32 / 64 px
    y = 866
    draw.text(
        (84, y - 34),
        "小尺寸目检（左暗底白标 · 右浅底深标）",
        fill="#5C6C69",
        font=font(18),
    )
    x = 84
    for size in (16, 24, 32, 64):
        for dark_bg, mark_color in ((True, WHITE), (False, DARK)):
            cell = Image.new("RGBA", (96, 96), "#0B2426" if dark_bg else "#F4F6F2")
            canvas.alpha_composite(cell, (x, y))
            if not dark_bg:
                draw.rectangle((x, y, x + 95, y + 95), outline="#D6DED7", width=1)
            small = render(alpha, mark_color, size)
            canvas.alpha_composite(small, (x + (96 - size) // 2, y + (96 - size) // 2))
            x += 108
        draw.text((x - 190, y + 100), f"{size}px", fill="#5C6C69", font=font(14))
        x += 24

    canvas.convert("RGB").save(
        ROOT / "shuyuan-logo-transparent-preview.png",
        optimize=True,
        compress_level=9,
    )


def main() -> None:
    alpha = load_alpha()
    save_pngs(alpha)
    save_hero_pngs(alpha)
    save_svgs()
    make_preview(alpha)
    print("transparent logo assets written")


if __name__ == "__main__":
    main()
