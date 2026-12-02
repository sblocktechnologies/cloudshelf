"""Page reader fixtures for the demo library: a right-to-left manga CBZ with a text layer, and a PDF
with an outline. Generated art and text only. Usage: python3 tools/ios-page-fixtures.py .local/ios-dev, then rescan Books and Comics from the admin page."""
import hashlib, io, json, pathlib, sys, zipfile
from PIL import Image, ImageDraw, ImageFont

state = pathlib.Path(sys.argv[1])
media, data = state / 'media', state / 'data'
JP = '/System/Library/Fonts/ヒラギノ角ゴシック W3.ttc'
jp = lambda size: ImageFont.truetype(JP, size)
big = ImageFont.truetype('/System/Library/Fonts/Helvetica.ttc', 220)

# Bubbles per page: (left, top, right, bottom, text, tokens)
def tok(surface, reading=None, pos='名詞', base=None, unknown=False, ruby=None, gloss=None):
    t = {'surface': surface, 'reading': reading, 'base': base or surface, 'pos': pos, 'unknown': unknown,
         'ruby': ruby or [{'text': surface, 'rt': None}]}
    t['gloss'] = gloss
    return t
g = lambda head, reading, senses, lexicon=False: {'headword': head, 'reading': reading, 'glosses': senses, 'lexicon': lexicon}
neko = tok('猫', 'ねこ', ruby=[{'text': '猫', 'rt': 'ねこ'}], gloss=g('猫', 'ねこ', ['cat', 'shamisen', 'geisha']))
ga = tok('が', 'が', pos='助詞')
suki = tok('好き', 'すき', pos='形状詞', ruby=[{'text': '好', 'rt': 'す'}, {'text': 'き', 'rt': None}], gloss=g('好き', 'すき', ['liked; well-liked', 'in love (with)']))
da = tok('だ', 'だ', pos='助動詞')
sora = tok('空', 'そら', ruby=[{'text': '空', 'rt': 'そら'}], gloss=g('空', 'そら', ['sky; the air', 'weather', 'emptiness']))
wo = tok('を', 'を', pos='助詞')
miru = tok('見る', 'みる', pos='動詞', ruby=[{'text': '見', 'rt': 'み'}, {'text': 'る', 'rt': None}], gloss=g('見る', 'みる', ['to see; to look', 'to examine']))
gya = tok('ギャー', None, pos='感動詞', unknown=True)
rocket = tok('紙ロケット', 'かみロケット', ruby=[{'text': '紙', 'rt': 'かみ'}, {'text': 'ロケット', 'rt': None}], gloss=g('紙ロケット', 'かみロケット', ['Paper Rocket (the ship in this series)'], True))
iku = tok('行く', 'いく', pos='動詞', ruby=[{'text': '行', 'rt': 'い'}, {'text': 'く', 'rt': None}], gloss=g('行く', 'いく', ['to go', 'to proceed']))
mark = tok('！', None, pos='補助記号')
bubbles = {
    0: [(700, 150, 900, 620, '猫が好きだ', [neko, ga, suki, da]), (420, 260, 600, 700, '空を見る', [sora, wo, miru]), (120, 900, 300, 1300, 'ギャー！', [gya, mark])],
    1: [(720, 200, 900, 640, '紙ロケットが行く', [rocket, ga, iku]), (140, 180, 320, 560, '空が好きだ', [sora, ga, suki, da])],
    2: [(700, 820, 880, 1300, '猫を見る', [neko, wo, miru]), (400, 140, 580, 560, 'ギャー！', [gya, mark]), (120, 300, 300, 760, '紙ロケットを見る', [rocket, wo, miru])],
}

def vertical(draw, box, text, font, fill):
    left, top, right, bottom = box
    size = font.size
    x = (left + right) // 2 - size // 2
    y = top + ((bottom - top) - len(text) * (size + 6)) // 2
    for ch in text:
        draw.text((x, y), ch, font=font, fill=fill)
        y += size + 6

def manga_page(index):
    dark = index == 4
    image = Image.new('RGB', (1000, 1500), (12, 12, 16) if dark else (250, 250, 246))
    draw = ImageDraw.Draw(image)
    ink = (235, 235, 235) if dark else (20, 20, 20)
    for panel in [(40, 40, 960, 740), (40, 780, 480, 1460), (520, 780, 960, 1460)]:
        draw.rectangle(panel, outline=ink, width=8)
    shade = (60, 60, 70) if dark else (200, 205, 215)
    draw.polygon([(200, 700), (500, 250), (800, 700)], fill=shade)
    draw.ellipse((560, 1000, 900, 1340), fill=shade)
    draw.text((250, 1000), str(index + 1), font=big, fill=ink)
    for left, top, right, bottom, text, _ in bubbles.get(index, [(720, 160, 900, 560, '空を見る', None)]):
        draw.ellipse((left - 30, top - 30, right + 30, bottom + 30), fill=(255, 255, 255), outline=(20, 20, 20), width=6)
        vertical(draw, (left, top, right, bottom), text, jp(64), (20, 20, 20))
    out = io.BytesIO()
    image.save(out, 'JPEG', quality=88)
    return out.getvalue()

manga = media / 'comics/Page Reader Manga/Page Reader Manga 01.cbz'
manga.parent.mkdir(parents=True, exist_ok=True)
with zipfile.ZipFile(manga, 'w', zipfile.ZIP_STORED) as archive:
    info = zipfile.ZipInfo('ComicInfo.xml', (2024, 1, 1, 0, 0, 0))
    archive.writestr(info, '<?xml version="1.0" encoding="utf-8"?>\n<ComicInfo><Title>Page Reader Manga</Title><Series>Page Reader Manga</Series>'
                     '<Number>1</Number><Publisher>Demo Press</Publisher><Year>2024</Year><PageCount>8</PageCount><Manga>YesAndRightToLeft</Manga>'
                     '<Summary>Synthetic right-to-left pages with speech bubbles.</Summary><Genre>Demo</Genre></ComicInfo>')
    for index in range(8):
        archive.writestr(zipfile.ZipInfo(f'page-{index + 1:03d}.jpg', (2024, 1, 1, 0, 0, 0)), manga_page(index))
sha = hashlib.sha256(manga.read_bytes()).hexdigest()
layer = {'version': 1, 'documentSha256': sha, 'source': 'fixture', 'generator': 'tools/ios-page-fixtures.py', 'pageCount': 8, 'pages': [
    {'index': index, 'width': 1000, 'height': 1500, 'boxes': [
        {'id': f'p{index}b{n}', 'bbox': [l, t, r, b], 'vertical': True, 'text': text, 'tokens': tokens}
        for n, (l, t, r, b, text, tokens) in enumerate(bubbles.get(index, []))]} for index in range(8)]}
(data / 'text-layers').mkdir(parents=True, exist_ok=True)
(data / 'text-layers' / f'{sha}.json').write_text(json.dumps(layer, ensure_ascii=False))
print('manga', sha)

# A PDF with real text, a figure and a two-level outline.
def esc(value): return value.replace('\\', '\\\\').replace('(', '\\(').replace(')', '\\)')
chapters = [('Getting Started', 0, [('Unpacking', 1), ('First Light', 2)]), ('Daily Use', 4, [('Morning Checks', 5), ('Evening Checks', 7)]),
            ('Maintenance', 9, [('Cleaning the Lens', 10)]), ('Reference', 12, [])]
prose = ['The keeper walks the gallery each morning and notes the weather in a small book.',
         'Salt gathers on every pane, so the glass is wiped before the lamp is lit again.',
         'A steady hand matters more than speed, and the work is never rushed by the tide.',
         'Supplies arrive by boat when the sea allows, and are carried up the long stair.',
         'Every reading is written twice, once for the log and once for the harbour office.']
def wrap(text, width=62):
    words, lines, line = text.split(), [], ''
    for word in words:
        if len(line) + len(word) + 1 > width:
            lines.append(line); line = word
        else:
            line = (line + ' ' + word).strip()
    return lines + [line]
objects = [b'', b'', b'<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>', b'<< /Title (Page Reader Handbook) /Author (Demo Press) >>',
           b'<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica-Bold >>']
page_ids = []
for page in range(14):
    heading = next((title for title, start, _ in chapters if start == page), None) or next((t for _, _, subs in chapters for t, p in subs if p == page), None)
    parts = ['BT /F2 22 Tf 72 720 Td (%s) Tj ET' % esc(heading or f'Notes, continued')]
    y = 680
    paragraphs = [prose[(page + n) % len(prose)] + ' ' + prose[(page + n + 2) % len(prose)] + f' This is paragraph {n + 1} of page {page + 1}.' for n in range(4)]
    if page in (2, 6, 10): paragraphs[1] = 'From the lighthouse the whole bay can be seen on a clear day. ' + paragraphs[1]
    if page == 3: paragraphs[0] = 'The lamp room is reached by a narrow iron ladder, and the brass is polished with a soft extraor-\ndinary cloth kept dry in a tin.'
    for n, paragraph in enumerate(paragraphs):
        if page == 8 and n == 2:
            parts.append('0.16 0.45 0.70 rg 72 %d 468 200 re f 0.95 0.75 0.20 rg 140 %d 120 120 re f 0.80 0.25 0.20 rg 330 %d 150 90 re f 0 g' % (y - 200, y - 160, y - 150))
            y -= 230
            continue
        lines = sum((wrap(piece) for piece in paragraph.split('\n')), [])
        parts.append('BT /F1 13 Tf 72 %d Td 18 TL %s ET' % (y, ' '.join('(%s) Tj T*' % esc(line) for line in lines)))
        y -= 18 * len(lines) + 16
    parts.append('BT /F1 11 Tf 300 40 Td (%d) Tj ET' % (page + 1))
    stream = '\n'.join(parts)
    objects.append(f'<< /Length {len(stream)} >>\nstream\n{stream}\nendstream'.encode())
    objects.append(f'<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Resources << /Font << /F1 3 0 R /F2 5 0 R >> >> /Contents {len(objects)} 0 R >>'.encode())
    page_ids.append(len(objects))
outline_root = len(objects) + 1
entries = []  # (title, page, parent index or None)
for title, start, subs in chapters:
    parent = len(entries)
    entries.append((title, start, None))
    entries.extend((t, p, parent) for t, p in subs)
ident = lambda i: outline_root + 1 + i
tops = [i for i, e in enumerate(entries) if e[2] is None]
objects.append(f'<< /Type /Outlines /First {ident(tops[0])} 0 R /Last {ident(tops[-1])} 0 R /Count {len(entries)} >>'.encode())
for i, (title, page, parent) in enumerate(entries):
    siblings = tops if parent is None else [j for j, e in enumerate(entries) if e[2] == parent]
    at = siblings.index(i)
    kids = [j for j, e in enumerate(entries) if e[2] == i]
    value = f'<< /Title ({esc(title)}) /Parent {outline_root if parent is None else ident(parent)} 0 R /Dest [{page_ids[page]} 0 R /Fit]'
    if at > 0: value += f' /Prev {ident(siblings[at - 1])} 0 R'
    if at < len(siblings) - 1: value += f' /Next {ident(siblings[at + 1])} 0 R'
    if kids: value += f' /First {ident(kids[0])} 0 R /Last {ident(kids[-1])} 0 R /Count {len(kids)}'
    objects.append((value + ' >>').encode())
objects[0] = f'<< /Type /Catalog /Pages 2 0 R /Outlines {outline_root} 0 R /PageMode /UseOutlines >>'.encode()
objects[1] = f'<< /Type /Pages /Count {len(page_ids)} /Kids [{" ".join(f"{i} 0 R" for i in page_ids)}] >>'.encode()
body, offsets = b'%PDF-1.4\n', []
for number, value in enumerate(objects, 1):
    offsets.append(len(body))
    body += f'{number} 0 obj\n'.encode() + value + b'\nendobj\n'
xref = len(body)
body += f'xref\n0 {len(objects) + 1}\n0000000000 65535 f \n'.encode() + b''.join(f'{o:010d} 00000 n \n'.encode() for o in offsets)
body += f'trailer\n<< /Size {len(objects) + 1} /Root 1 0 R /Info 4 0 R >>\nstartxref\n{xref}\n%%EOF\n'.encode()
handbook = media / 'books/Demo Press/Page Reader Handbook.pdf'
handbook.write_bytes(body)
print('pdf', hashlib.sha256(body).hexdigest())
