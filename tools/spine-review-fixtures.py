#!/usr/bin/env python3
"""Build local, non-destructive review fixtures from an approved saved catalog.
Requires Pillow. No network access. Originals are never written.
"""
import argparse
import hashlib
import json
from pathlib import Path
from PIL import Image, ImageOps

p = argparse.ArgumentParser()
p.add_argument('catalog', type=Path)
p.add_argument('audit', type=Path)
p.add_argument('output', type=Path)
p.add_argument('--replacements', type=Path)
p.add_argument('--live-assets', type=Path, help='Read-only verification manifest and sibling live-assets directory')
a = p.parse_args()
a.output.mkdir(parents=True, exist_ok=True)
assets = {x['url']: x for x in json.loads((a.audit / 'assets.json').read_text())}
items = []
source_count = 0
for library in ['games', 'comics', 'music', 'anime', 'notebooks']:
    rows = json.loads((a.catalog / (library + '.json')).read_text())['data']['items']
    source_count += len(rows)
    groups = {}
    for row in rows:
        media = row['media'][row['type']]
        key = media.get('albumId', media.get('seriesId', row['id']))
        groups.setdefault(key, []).append(row)
    for identity, group in groups.items():
        row = group[0].copy()
        row['editionIdentity'] = library + ':' + identity
        row['sourceCount'] = len(group)
        if library == 'music': row['title'] = row['media']['music']['album']
        if library == 'anime': row['title'] = row['media']['anime']['series']
        panels = {}
        for role in ['cover', 'spine', 'back']:
            urls = sorted({url for g in group for url in g.get('assets', {}).get(role, [])})
            if not urls: continue
            url = urls[0]
            entry = assets.get(url, {})
            paths = list((a.audit / 'files').glob(entry.get('sha256', 'NONE') + '.*'))
            path = paths[0] if paths else None
            replacements = {
                'b65c84f68ad084e081b6e10c': 'tetris-ds.jpg',
                '50b94948ba7e84f7211317dc': 'kamaitachi-tokubetsuhen.jpg',
                '3ff3c8d80eece72baf02b117': 'tetris-battle-gaiden.jpg',
                'e0d7a20cd9cdd9a73abbeadb': 'final-fantasy-vi.jpg',
            }
            if role == 'cover' and a.replacements and row['id'] in replacements:
                path = a.replacements / replacements[row['id']]
            if role == 'cover' and row['id'] == 'afe1e242005159d133f91204':
                path = a.catalog / 'emerald-front-served.jpg'
            if a.live_assets:
                verified = next((v for v in json.loads(a.live_assets.read_text()) if v.get('url') == url and v.get('sha256')), None)
                if verified: path = a.live_assets.parent / 'live-assets' / verified['sha256']
            if path is None or not path.is_file():
                panels[role] = {'url': url, 'status': 'not-local'}
                continue
            digest = hashlib.sha256(path.read_bytes()).hexdigest()
            with Image.open(path) as source:
                image = ImageOps.exif_transpose(source).convert('RGB')
                dimensions = image.size
                image.thumbnail((512, 512), Image.Resampling.LANCZOS)
                name = digest + '.png'
                image.save(a.output / name)
            panels[role] = {'url': url, 'sourceSha256': digest, 'sourceSize': dimensions,
                            'fixture': name, 'fixtureSha256': hashlib.sha256((a.output / name).read_bytes()).hexdigest()}
        row['panels'] = panels
        row.pop('assets', None)
        # Payload paths are not needed by this renderer-only fixture.
        row['files'] = [{'sha256': f['sha256']} for f in row['files']]
        items.append(row)
assert source_count == 114 and len(items) == 33
(a.output / 'catalog.json').write_text(json.dumps({'sourceCount': source_count, 'items': items}, ensure_ascii=False, indent=2) + '\n')
print(f'{source_count} source items, {len(items)} display objects')
