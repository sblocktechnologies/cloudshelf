#!/usr/bin/env python3
"""Render every CloudShelf app icon from the 1024 px master in docs/design/app-icon.

Usage: generate-app-icons.py  (run from the repository root)

Writes the Android legacy launcher mipmaps, the in-app logo, the adaptive icon foreground, the
web app icons, and the Mac and iOS AppIcon sets. The master is full-bleed square artwork; platforms that
mask icons (Android, iOS, browsers) get it square, and the Mac gets Apple's rounded tile.
"""
from pathlib import Path
from PIL import Image, ImageChops, ImageDraw, ImageFilter

MASTER = Path("docs/design/app-icon/cloudshelf-icon-1024.png")
RES = Path("android/app/src/main/res")
WEB = Path("internal/server/web")
MAC = Path("macos/CloudShelf/Assets.xcassets/AppIcon.appiconset")
IOS = Path("ios/CloudShelf/Assets.xcassets/AppIcon.appiconset")
GROUND = (120, 150, 190)  # cloudshelf_icon_background; hidden behind the opaque foreground.


def rounded(image, radius_fraction):
    size = image.size[0]
    mask = Image.new("L", (size * 4, size * 4), 0)
    ImageDraw.Draw(mask).rounded_rectangle((0, 0, size * 4 - 1, size * 4 - 1), radius=int(size * 4 * radius_fraction), fill=255)
    out = image.convert("RGBA")
    out.putalpha(mask.resize((size, size), Image.LANCZOS))
    return out


def extended(image, size):
    """Centers `image` on a `size` square and fills the margin by smearing the image's own
    edges outward (sky above, wood below), so masks larger than the art show no frame."""
    canvas = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    canvas.paste(image.convert("RGBA"), ((size - image.width) // 2, (size - image.height) // 2))
    for radius in (3, 6, 12, 24, 48, 96):
        # Blurring premultiplied RGBa and converting back divides by the blurred coverage.
        blurred = canvas.convert("RGBa").filter(ImageFilter.GaussianBlur(radius)).convert("RGBA")
        reached = blurred.getchannel("A").point(lambda a: 255 if a > 8 else 0)
        blurred.putalpha(reached)
        canvas = Image.composite(canvas, blurred, canvas.getchannel("A").point(lambda a: 255 if a == 255 else 0))
    return canvas.convert("RGB")


def scaled(image, size):
    return image.resize((size, size), Image.LANCZOS)


def save(image, path):
    path.parent.mkdir(parents=True, exist_ok=True)
    image.save(path, optimize=True)


def main():
    master = Image.open(MASTER).convert("RGB")
    assert master.size == (1024, 1024)

    # Android legacy launcher (pre-API 26) and the in-app logo: rounded square, full canvas.
    for folder, size in {"mdpi": 48, "hdpi": 72, "xhdpi": 96, "xxhdpi": 144, "xxxhdpi": 192}.items():
        save(rounded(scaled(master, size), 0.2), RES / f"mipmap-{folder}" / "ic_launcher.png")
    save(rounded(scaled(master, 432), 0.2), RES / "drawable-nodpi" / "cloudshelf_logo.png")

    # Adaptive foreground: 108 dp layer at 4x. The artwork sits just inside the 72 dp visible
    # square so round masks keep the shelf, and its own edges fill the parallax margin.
    save(extended(scaled(master, 272), 432), RES / "drawable-nodpi" / "app_icon_foreground_art.png")

    # Web apps (Comics at the root, Music, Video): the full square; browsers and iOS round it.
    for folder in (WEB, WEB / "music", WEB / "video"):
        for size in (192, 512):
            save(scaled(master, size), folder / f"icon-{size}.png")

    # Mac: Apple's grid puts an 824 px rounded square with a soft shadow on a 1024 canvas.
    body = rounded(scaled(master, 824), 0.225)
    shadow = Image.new("RGBA", (1024, 1024), (0, 0, 0, 0))
    shade = Image.new("RGBA", body.size, (0, 0, 0, 90))
    shade.putalpha(ImageChops.multiply(body.getchannel("A"), Image.new("L", body.size, 90)))
    shadow.paste(shade, (100, 112), shade)
    canvas = shadow.filter(ImageFilter.GaussianBlur(14))
    canvas.paste(body, (100, 100), body)
    for size in (16, 32, 64, 128, 256, 512, 1024):
        save(scaled(canvas, size), MAC / f"icon_{size}.png")

    # iOS: the full square; the system masks it.
    save(master, IOS / "icon_1024.png")
    print("ok")


if __name__ == "__main__":
    main()
