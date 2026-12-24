#!/usr/bin/env python3
"""由 SVG 源图几何栅格化 Rust 版应用图标。

源图：haze/assets/branding/ic_launcher_rust.svg（现有图标几何 + Rust 橙 R 徽章）。
本脚本以与 SVG 相同的坐标用 PIL 超采样渲染，生成各密度 mipmap、
adaptive icon 前景与大图 PNG。改图标先改 SVG，再同步本文件坐标后重跑。
"""
from PIL import Image, ImageDraw, ImageFont
import os

ROOT = os.path.join(os.path.dirname(__file__), "..")
FONT = "/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf"
SS = 4  # 超采样倍率


def render(size):
    s = size * SS
    k = s / 1024
    im = Image.new("RGBA", (s, s), (0, 0, 0, 0))
    d = ImageDraw.Draw(im)
    polys = [
        ([(190, 490), (630, 50), (890, 50), (450, 490)], (84, 197, 248, 255)),
        ([(630, 530), (890, 530), (650, 770), (410, 770)], (41, 182, 246, 255)),
        ([(410, 770), (650, 530), (650, 770)], (3, 155, 229, 255)),
        ([(410, 770), (650, 770), (890, 970), (650, 970)], (1, 87, 155, 255)),
    ]
    for pts, fill in polys:
        d.polygon([(x * k, y * k) for x, y in pts], fill=fill)
    cx, cy = 790 * k, 790 * k
    d.ellipse([cx - 199 * k, cy - 199 * k, cx + 199 * k, cy + 199 * k],
              fill=(255, 255, 255, 255))
    d.ellipse([cx - 185 * k, cy - 185 * k, cx + 185 * k, cy + 185 * k],
              fill=(206, 66, 43, 255))
    font = ImageFont.truetype(FONT, int(287 * k))
    d.text((cx, cy - 8 * k), "R", font=font, fill=(255, 255, 255, 255),
           anchor="mm")
    return im.resize((size, size), Image.LANCZOS)


def main():
    render(1024).save(os.path.join(
        ROOT, "assets/branding/ic_launcher_rust.png"))
    for name, size in [("mdpi", 48), ("hdpi", 72), ("xhdpi", 96),
                       ("xxhdpi", 144), ("xxxhdpi", 192)]:
        im = render(size)
        for fn in ("ic_launcher.png", "ic_launcher_round.png"):
            im.save(os.path.join(
                ROOT, f"android/app/src/main/res/mipmap-{name}/{fn}"))
    fg = Image.new("RGBA", (432, 432), (0, 0, 0, 0))
    fg.alpha_composite(render(300), (66, 66))
    fg.save(os.path.join(
        ROOT, "android/app/src/main/res/drawable/ic_launcher_foreground.png"))
    print("icons generated")


if __name__ == "__main__":
    main()
