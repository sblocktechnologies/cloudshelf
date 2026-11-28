#!/usr/bin/env python3
"""Check and fix package artwork shapes against the package's physical size.

A spine image must have the shape of the book's spine: its width over its height equals the package's
depthMm over heightMm. A cover must have the front's shape: widthMm over heightMm. When they differ, the
apps fit the whole spine and mirror its edges into the space left (they never cut it off), but the
result looks designed only when the file itself has the right shape.

  spine-art.py check [MEDIA_ROOT]        list every mismatch; exit 1 if any spine is off
  spine-art.py fix PACKAGE_JSON...       rewrite those spines at the right shape, keeping a backup

`fix` never cuts art: it keeps the whole image and fills the short side from a thin strip at each edge
(at most 1.5 percent of the long side), mirrored back and forth, so a flat ground, texture or frame line
runs on and no text near an edge is copied. The apps do the same at draw time by repeating the edge row. The original goes to
`<state>/backups/spine-art-<UTC time>/` with a README that records why, the hashes and how to restore.
The server versions artwork URLs from the file (`?artworkRevision=`), so replacing a file is enough:
clients fetch the new image on their next catalog refresh, with no rescan.

Needs Pillow. Run it with `python3 -I` on the Mac mini, where the media lives.
"""
import argparse
import datetime
import hashlib
import json
import os
import shutil
import sys

from PIL import Image, ImageOps

STATE = os.environ.get("CLOUDSHELF_STATE", os.path.expanduser("~/CloudShelf"))
TOLERANCE = 0.02  # 2 percent, the apps' own "geometry conflict" threshold (artworkGeometryConflict)


def sidecar(package_path, role):
    base = package_path[: -len(".package.json")]
    for ext in (".png", ".jpg", ".jpeg", ".webp"):
        path = f"{base}.{role}{ext}"
        if os.path.exists(path):
            return path
    return None


def shapes(package_path):
    """Yields (role, image path, image ratio, wanted ratio) for the spine and the cover."""
    package = json.load(open(package_path))
    width, height, depth = package.get("widthMm"), package.get("heightMm"), package.get("depthMm")
    if not height:
        return
    for role, wanted in (("spine", depth and depth / height), ("cover", width and width / height)):
        path = sidecar(package_path, role)
        if not path or not wanted:
            continue
        panel = package.get(role) if isinstance(package.get(role), dict) else None
        with Image.open(path) as image:
            w, h = image.size
        if panel:  # A panel names the part of the image that is the face.
            w *= panel.get("right", 1) - panel.get("left", 0)
            h *= panel.get("bottom", 1) - panel.get("top", 0)
        yield role, path, w / h, wanted


def check(root):
    spines_off = 0
    for folder, _, files in os.walk(root):
        for name in sorted(files):
            if not name.endswith(".package.json"):
                continue
            package_path = os.path.join(folder, name)
            for role, path, have, wanted in shapes(package_path):
                off = have / wanted - 1
                if abs(off) > TOLERANCE:
                    spines_off += role == "spine"
                    side = "wider" if off > 0 else "narrower"
                    print(f"{role}: {abs(off):.0%} {side} than the package  {os.path.relpath(path, root)}")
    if spines_off:
        print(f"\n{spines_off} spine(s) do not match. Fix with: {sys.argv[0]} fix <package.json>...")
    return 1 if spines_off else 0


def edge_band(strip, length, along_width):
    """`length` pixels of fill built from a thin edge strip, mirrored back and forth so it joins with no seam.

    Only the outermost strip is used, never the art behind it, so text near an edge is not copied.
    A flat ground, a texture or a straight frame line continues; that is what spine edges are."""
    tiles = []
    flip = ImageOps.mirror if along_width else ImageOps.flip
    size = strip.width if along_width else strip.height
    piece, filled = flip(strip), 0
    while filled < length:
        tiles.append(piece)
        filled += size
        piece = flip(piece)
    band = Image.new(strip.mode, (filled, strip.height) if along_width else (strip.width, filled))
    offset = 0
    for tile in tiles:
        band.paste(tile, (offset, 0) if along_width else (0, offset))
        offset += size
    return band.crop((0, 0, length, strip.height) if along_width else (0, 0, strip.width, length))


def extended(image, aspect):
    """The whole image at `aspect` (width / height). The short side is filled from a thin strip at each edge."""
    w, h = image.size
    if abs((w / h) / aspect - 1) < 0.005:
        return image
    if w / h > aspect:  # Too wide: keep the width, add height above and below.
        out = Image.new(image.mode, (w, round(w / aspect)))
        top = (out.height - h) // 2
        bottom = out.height - h - top
        thin = max(4, round(h * 0.015))
        out.paste(image, (0, top))
        if top:  # The band above is built outward from the top edge, so its first row meets the art.
            out.paste(ImageOps.flip(edge_band(ImageOps.flip(image.crop((0, 0, w, thin))), top, False)), (0, 0))
        if bottom:
            out.paste(edge_band(image.crop((0, h - thin, w, h)), bottom, False), (0, top + h))
    else:  # Too narrow: keep the height, add width left and right.
        out = Image.new(image.mode, (round(h * aspect), h))
        left = (out.width - w) // 2
        right = out.width - w - left
        thin = max(4, round(w * 0.015 * h / w))  # 1.5 % of the long side, as above
        thin = min(thin, w // 4)
        out.paste(image, (left, 0))
        if left:
            out.paste(ImageOps.mirror(edge_band(ImageOps.mirror(image.crop((0, 0, thin, h))), left, True)), (0, 0))
        if right:
            out.paste(edge_band(image.crop((w - thin, 0, w, h)), right, True), (left + w, 0))
    return out


def sha256(path):
    return hashlib.sha256(open(path, "rb").read()).hexdigest()


def fix(package_paths):
    stamp = datetime.datetime.now(datetime.timezone.utc).strftime("%Y%m%dT%H%M%SZ")
    backup = os.path.join(STATE, "backups", f"spine-art-{stamp}")
    notes = []
    for package_path in package_paths:
        package_path = os.path.abspath(package_path)
        spine = next(((p, have, wanted) for role, p, have, wanted in shapes(package_path) if role == "spine"), None)
        if not spine:
            print(f"skip, no spine or no depth: {package_path}")
            continue
        path, have, wanted = spine
        if abs(have / wanted - 1) <= TOLERANCE:
            print(f"already fits: {path}")
            continue
        package = json.load(open(package_path))
        if isinstance(package.get("spine"), dict):
            print(f"skip, has a spine panel; fix by hand: {path}")
            continue
        os.makedirs(backup, exist_ok=True)
        saved = os.path.join(backup, os.path.relpath(path, os.path.join(STATE, "media")))
        os.makedirs(os.path.dirname(saved), exist_ok=True)
        shutil.copy2(path, saved)
        before = sha256(path)
        with Image.open(path) as image:
            fixed = extended(image.convert("RGBA" if image.mode in ("RGBA", "LA", "P") else "RGB"), wanted)
            size = image.size
        temporary = path + ".spine-art-tmp"
        fixed.save(temporary, format=Image.open(saved).format, optimize=True)
        os.replace(temporary, path)
        notes.append(f"{path}\n  {size[0]}x{size[1]} -> {fixed.width}x{fixed.height} for {package['depthMm']} x {package['heightMm']} mm\n"
                     f"  sha256 before {before}\n  sha256 after  {sha256(path)}\n  restore: cp '{saved}' '{path}'\n")
        print(f"fixed: {path}  {size[0]}x{size[1]} -> {fixed.width}x{fixed.height}")
    if notes:
        with open(os.path.join(backup, "README.txt"), "w") as readme:
            readme.write(f"spine-art.py fix, {stamp}\nWhy: each spine image's shape did not match its package's depth by height,\n"
                         "so the apps had to fit it with mirrored bands. Each was refitted the same way into the file.\n\n" + "\n".join(notes))
        print(f"originals and README in {backup}")


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    commands = parser.add_subparsers(dest="command", required=True)
    check_parser = commands.add_parser("check")
    check_parser.add_argument("root", nargs="?", default=os.path.join(STATE, "media"))
    fix_parser = commands.add_parser("fix")
    fix_parser.add_argument("packages", nargs="+")
    args = parser.parse_args()
    if args.command == "check":
        sys.exit(check(args.root))
    fix(args.packages)


if __name__ == "__main__":
    main()
