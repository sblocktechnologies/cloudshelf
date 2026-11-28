#!/usr/bin/env python3
"""Draw a book spine whose ground is a strip of the book's own cover art.

Usage: generate-cover-strip-spine.py COVER OUT.png DEPTH_PX TITLE AUTHOR ACCENT_HEX [STRIP_X]

The strip is taken from the cover at STRIP_X (a fraction of its width, default 0.08), squeezed to
the spine depth and stretched to 1600 px, so the sky, horizon and ground run down the spine the
way they run down the cover. A dark wash behind the type keeps it legible. The title is set in
heavy serif capitals filling about half the spine's depth, reading top to bottom; the author sits
at the foot in the accent colour.
"""
import sys
from PIL import Image, ImageDraw, ImageFilter, ImageFont

LENGTH = 1600
SERIF = "/System/Library/Fonts/Supplemental/Baskerville.ttc"


def font(size, index):
    return ImageFont.truetype(SERIF, size, index=index)


def tracked(draw, xy, text, face, fill, tracking):
    x, y = xy
    for ch in text:
        draw.text((x, y), ch, font=face, fill=fill, anchor="ls")
        x += draw.textlength(ch, font=face) + tracking
    return x


def width(draw, text, face, tracking):
    return sum(draw.textlength(ch, font=face) for ch in text) + tracking * (len(text) - 1)


def main():
    cover_path, out, depth, title, author, accent = sys.argv[1:7]
    strip_x = float(sys.argv[7]) if len(sys.argv) > 7 else 0.08
    depth = int(depth)
    accent = tuple(int(accent.lstrip("#")[i:i + 2], 16) for i in (0, 2, 4))
    cover = Image.open(cover_path).convert("RGB")
    cw, ch = cover.size
    band = max(depth * 2, int(cw * 0.08))
    left = min(int(cw * strip_x), cw - band)
    # The strip runs head to foot; lay it on its side so the type can be drawn horizontally.
    strip = cover.crop((left, 0, left + band, ch)).resize((depth, LENGTH), Image.LANCZOS)
    ground = strip.rotate(90, expand=True).filter(ImageFilter.GaussianBlur(1.2))

    wash = Image.new("L", ground.size, 0)
    shade = ImageDraw.Draw(wash)
    shade.rectangle((0, 0, LENGTH, depth), fill=95)
    ground = Image.composite(Image.new("RGB", ground.size, (6, 10, 24)), ground, wash)

    draw = ImageDraw.Draw(ground)
    cream = (246, 239, 224)
    title_face = font(int(depth * 0.5), 1)  # Baskerville Bold
    author_face = font(int(depth * 0.3), 1)
    title_track, author_track = depth * 0.045, depth * 0.09
    margin = int(depth * 0.9)
    baseline_title = depth / 2 + title_face.getmetrics()[0] * 0.36
    baseline_author = depth / 2 + author_face.getmetrics()[0] * 0.36

    author_x = LENGTH - margin - width(draw, author, author_face, author_track)
    end = tracked(draw, (margin, baseline_title), title, title_face, cream, title_track)
    rule = end + depth * 0.5
    if rule + depth * 0.9 > author_x - depth * 0.5:
        raise SystemExit(f"title runs into the author: {end:.0f} vs {author_x:.0f}")
    draw.rectangle((rule, depth / 2 - max(1, depth // 45), rule + depth * 0.9, depth / 2 + max(1, depth // 45)), fill=accent)
    tracked(draw, (author_x, baseline_author), author, author_face, accent, author_track)

    # Hairline highlights at the joints, like the hinge of a printed case.
    for y, alpha in ((0, 70), (depth - 1, 40)):
        draw.line((0, y, LENGTH, y), fill=tuple(int(c * alpha / 255) + int(g * (255 - alpha) / 255) for c, g in zip(cream, (10, 14, 30))))

    # Turn clockwise so the title reads top to bottom on the shelf.
    ground.rotate(-90, expand=True).save(out, optimize=True)


if __name__ == "__main__":
    main()
