#!/usr/bin/env python3
"""Add honest, deterministic titles to the original GPT Image illustrations. Requires Pillow."""
from pathlib import Path
from PIL import Image, ImageDraw, ImageFont

ROOT = Path(__file__).resolve().parents[1] / "docs/design/custom-covers"
FONTS = Path("/System/Library/Fonts/Supplemental")


def build(name, title, subtitle, color):
    image = Image.open(ROOT / f"{name}-art.png").convert("RGB")
    assert image.size == (1536, 1152)
    draw = ImageDraw.Draw(image)
    ivory = "#fff0cd"
    def text(value, y, size, font="Baskerville.ttc", fill=ivory):
        face = ImageFont.truetype(str(FONTS / font), size)
        assert draw.textlength(value, font=face) <= 1390
        draw.text((768, y), value, font=face, fill=fill, anchor="mt")
    text(subtitle, 44, 29, "Arial.ttf")
    text(title, 103, 103 if name == "emerald" else 88)
    if name == "reframed":
        text("REFRAMED", 218, 48, "Arial.ttf")
    else:
        draw.line((650, 244, 886, 244), fill=ivory, width=2)
    draw.rounded_rectangle((510, 1050, 1026, 1118), radius=5, fill=color, outline=ivory, width=2)
    text("CUSTOM ROM • ORIGINAL ART", 1070, 26, "Arial Bold.ttf")
    image.save(ROOT / f"{name}.jpg", quality=96, subsampling=0)


if __name__ == "__main__":
    build("emerald", "EMERALD RANDOM", "POKÉMON EMERALD / PERSONAL RANDOMIZER", "#092b22")
    build("moonlit", "MOONLIT RING BAY", "POKÉMON CRYSTAL / DREAM CARTRIDGE", "#111b3c")
    build("reframed", "MOONLIT RING BAY", "POKÉMON CRYSTAL / DREAM CARTRIDGE", "#10363b")
