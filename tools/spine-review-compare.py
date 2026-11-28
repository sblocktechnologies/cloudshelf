#!/usr/bin/env python3
"""Build same-size review pairs and flag pixel changes. Never approve a baseline."""
import argparse
import html
import json
from pathlib import Path
from PIL import Image, ImageChops, ImageDraw

p = argparse.ArgumentParser()
p.add_argument('before', type=Path)
p.add_argument('after', type=Path)
p.add_argument('output', type=Path)
p.add_argument('--verify', action='store_true', help='Fail if any unmasked image changes by more than 0.5%%')
p.add_argument('--system-bottom', type=int, default=56, help='Explicit emulator navigation-bar mask, pixels')
a = p.parse_args()
a.output.mkdir(parents=True, exist_ok=True)
results = []
for before in sorted(a.before.glob('*.png')):
    after = a.after / before.name
    if not after.exists(): raise SystemExit('Missing candidate: ' + before.name)
    left, right = Image.open(before).convert('RGB'), Image.open(after).convert('RGB')
    if left.size != right.size: raise SystemExit('Viewport mismatch: ' + before.name)
    w, h = left.size
    if not 0 <= a.system_bottom < h: raise SystemExit('Invalid system-bar mask')
    diff = ImageChops.difference(left, right)
    unmasked = diff.crop((0, 0, w, h - a.system_bottom))
    pixels = unmasked.get_flattened_data() if hasattr(unmasked, 'get_flattened_data') else unmasked.getdata()
    changed = sum(pixel != (0, 0, 0) for pixel in pixels) / (w * (h - a.system_bottom))
    pair = Image.new('RGB', (w * 2, h + 26), 'white')
    pair.paste(left, (0, 26)); pair.paste(right, (w, 26))
    draw = ImageDraw.Draw(pair)
    draw.text((8, 6), 'BEFORE', fill='black'); draw.text((w + 8, 6), 'CANDIDATE, NOT APPROVED', fill='black')
    pair.save(a.output / before.name)
    Image.blend(left, right, .5).save(a.output / ('overlay-' + before.name))
    results.append({'file': before.name, 'changedFraction': changed, 'flagged': changed > .005})
if not results: raise SystemExit('No capture pairs')
if {x.name for x in a.after.glob('*.png')} != {x.name for x in a.before.glob('*.png')}:
    raise SystemExit('Capture sets differ')
(a.output / 'pixels.json').write_text(json.dumps({'threshold': .005, 'bottomMaskPx': a.system_bottom, 'images': results}, indent=2) + '\n')
(a.output / 'index.html').write_text('<!doctype html><meta charset="utf-8"><title>Spine review candidates</title><h1>Spine review, not approved</h1>'
    '<p>Same-size pairs. Bottom system navigation bar excluded from pixel counts. Every flagged change requires review.</p>'
    + ''.join(f'<h2>{html.escape(x["file"])}</h2><p>{x["changedFraction"]:.3%} changed</p><a href="overlay-{x["file"]}">Overlay</a><br><img style="max-width:100%" src="{x["file"]}">' for x in results))
flagged = sum(x['flagged'] for x in results)
print(f'{len(results)} same-size pairs, {flagged} flags above 0.5%. No baseline approval applied.')
if a.verify and flagged: raise SystemExit(1)
