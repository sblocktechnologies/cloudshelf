#!/usr/bin/env python3
"""Checks that vertical Japanese pages stay on the reader's line grid, furigana included.

Usage: python3 -I tools/test-vertical-ruby-grid.py [--webkit] [BOOK.epub ...]

--webkit lays the pages out in WKWebView (the Mac app's engine) instead of headless Chrome.

With no arguments it checks a built-in chapter full of <ruby>. With EPUBs it checks every
chapter in each book's spine. Each chapter is opened once in headless Chrome with the shared
engine (clients/reader/cloudshelf-reader.js) and the readers' vertical CSS, then laid out at
every text size and line pitch in CONFIGS. A block fails when its width, or its distance from the
reading start, is not a whole number of line pitches; that is what cuts columns at page edges.
Exit 0 when every block in every chapter is on the grid.
"""
import html
import json
import os
import re
import subprocess
import sys
import tempfile
import zipfile
from pathlib import Path
from xml.etree import ElementTree

ROOT = Path(__file__).resolve().parent.parent
ENGINE = ROOT / "clients" / "reader" / "cloudshelf-reader.js"
CHROME = os.environ.get("CHROME", "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome")
WIDTH, HEIGHT = 700, 800
# (font px, line height). 1.45 is Android's default, 1.2 and 2.0 its limits, 1.8 the Mac app's.
CONFIGS = [(f, lh) for f in (16, 20, 26) for lh in (1.2, 1.45, 1.6, 1.8, 2.0)]
VOID = "area|base|br|col|embed|hr|img|input|link|meta|source|track|wbr"

# Mirrors the vertical CSS in ReaderHtml.kt and EpubReaderView.swift; --f and --l are the font
# size and the whole-pixel line pitch.
CSS = """
html { writing-mode: vertical-rl !important; text-orientation: mixed !important; overflow-x: auto !important;
  overflow-y: hidden !important; width: 100% !important; height: 100vh !important; margin: 0 !important; padding: 0 !important; }
body { margin: 0 !important; box-sizing: border-box !important; height: 100vh !important; width: auto !important;
  min-width: 100vw !important; max-width: none !important; writing-mode: vertical-rl !important; text-orientation: mixed !important;
  padding: 40px 12px 40px 20px !important; font-size: var(--f) !important; line-height: var(--l) !important; overflow: visible !important;
  font-family: "Hiragino Mincho ProN", serif !important; }
p, li, blockquote { font-size: 1em !important; line-height: var(--l) !important; }
p, h1, h2, h3, h4, h5, h6, div, section, article, aside, header, footer, blockquote, ul, ol, dl, li, dd, dt,
figure, figcaption, table, pre, hr { margin-block: 0 !important; padding-block: 0 !important; border-block-width: 0 !important; }
p { text-align: start !important; } p.cs-indent { text-indent: 1em !important; }
h1, h2, h3, h4, h5, h6 { line-height: calc(var(--l) * 2) !important; }
h1::before, h2::before, h3::before, h4::before, h5::before, h6::before, hr::before,
h1::after, h2::after, h3::after, h4::after, h5::after, h6::after { content: "\\200B"; display: block;
  line-height: var(--l) !important; margin: 0 !important; padding: 0 !important; }
hr { block-size: auto !important; border: 0 !important; }
img, svg { box-sizing: border-box !important; display: block !important; max-width: var(--cs-text-extent, calc(100vw - 40px)) !important;
  max-height: 100% !important; width: auto !important; height: auto !important; object-fit: contain !important; }
"""

PROBE = """
window.addEventListener('load', () => setTimeout(() => {
  const configs = %s, out = [];
  for (const [font, lh] of configs) {
    const pitchPx = Math.max(1, Math.round(font * lh));
    document.documentElement.style.setProperty('--f', font + 'px');
    document.documentElement.style.setProperty('--l', pitchPx + 'px');
    const res = CloudShelfReader.verticalPage(0).split(',');
    const g = window.__csVerticalGrid, p = g.pitch;
    const start = document.body.getBoundingClientRect().right + window.scrollX - g.originRight;
    let blocks = 0, ruby = 0; const bad = [];
    for (const el of document.body.querySelectorAll('p, li, blockquote, h1, h2, h3, h4, h5, h6, figure')) {
      if (el.parentElement.closest('p, li, blockquote, h1, h2, h3, h4, h5, h6, figure')) continue;
      const r = el.getBoundingClientRect(); if (!(r.width > 0)) continue;
      const w = (r.width + (parseFloat(getComputedStyle(el).marginLeft) || 0)) / p, pos = (start - (r.right + window.scrollX)) / p;
      blocks++; const hasRuby = !!el.querySelector('ruby, .cs-ruby'); if (hasRuby) ruby++;
      if (/^H[1-6]$/.test(el.tagName)) {
        // A heading's own line must not straddle a page edge (half its glyphs on each page).
        const sp = (ps) => { const c = getComputedStyle(el, ps); return c.content && c.content !== 'none' && c.display === 'block' ? parseFloat(c.lineHeight) / p : 0; };
        const a = pos + sp('::before'), b = pos + r.width / p - sp('::after');
        if (b - a <= g.lines && Math.floor((a + 0.02) / g.lines) !== Math.floor((b - 0.02) / g.lines))
          bad.push(el.tagName + ' line straddles a page edge at ' + a.toFixed(2) + '-' + b.toFixed(2) + ' (' + g.lines + ' lines/page)');
      }
      if (Math.abs(w - Math.round(w)) > 0.02 || Math.abs(pos - Math.round(pos)) > 0.02)
        bad.push(el.tagName + (hasRuby ? '+ruby' : '') + ' w=' + w.toFixed(3) + ' pos=' + pos.toFixed(3) +
          ' "' + el.textContent.trim().slice(0, 16) + '"');
    }
    // Furigana must be wholly visible or wholly behind the gutters on every page: never half shown.
    const rs = getComputedStyle(document.documentElement), bs = document.body.style;
    const gL = parseFloat(rs.getPropertyValue('--cs-gutter-left')) || 0, gR = parseFloat(rs.getPropertyValue('--cs-gutter-right')) || 0;
    const padL = (parseFloat(bs.getPropertyValue('padding-left')) || 0) - (g.filler || 0);
    const stride = g.stride;
    for (const rt of document.body.querySelectorAll('.cs-rt')) {
      const q = rt.getBoundingClientRect(); if (!(q.width > 0)) continue;
      const a = start - (q.right + window.scrollX), b = a + q.width;
      for (let k = Math.floor(a / stride) - 1; k <= Math.floor(b / stride) + 1; k++) {
        if (k < 0) continue;
        const vs = k * stride - (g.originRight - gR), ve = (k + 1) * stride + (padL - gL);
        if (Math.min(b, ve) - Math.max(a, vs) > 0.5 && (a < vs - 0.5 || b > ve + 0.5)) {
          bad.push('RT "' + rt.textContent + '" half shown on page ' + k + ' at ' + (a / p).toFixed(2) + '-' + (b / p).toFixed(2));
          break;
        }
      }
    }
    out.push({font, lh, pitch: p, lastPage: +res[1], blocks, ruby, offGrid: bad.length, samples: bad.slice(0, 3)});
  }
  document.title = 'RESULT ' + JSON.stringify(out);
}, 300));
"""

FIXTURE = "<?xml version='1.0' encoding='utf-8'?><html xmlns='http://www.w3.org/1999/xhtml' lang='ja'><head><title>t</title></head><body>" + \
    "<h1>第一章　<ruby>生<rt>い</rt></ruby>き<ruby>残<rt>のこ</rt></ruby>った<ruby>男<rt>おとこ</rt></ruby>の<ruby>子<rt>こ</rt></ruby></h1>" + \
    "".join(
        f"<p>{'プリベット通り四番地の住人ダーズリー夫妻は、' * (i % 3)}"
        f"<ruby>普通<rt>ふつう</rt></ruby>の<ruby>人間<rt>にんげん</rt></ruby>です。"
        f"<ruby><rb>魔法</rb><rp>（</rp><rt>まほう</rt><rp>）</rp></ruby>使いの<ruby>噂<rt>うわさ</rt></ruby>"
        f"{'を聞いた。' * (i % 5)}<ruby>不思議<rt>ふしぎ</rt></ruby>と<ruby>神秘<rt>しんぴ</rt></ruby>。</p>"
        + ("<p>「なんと」</p>" if i % 4 == 0 else "")
        for i in range(40)) + "</body></html>"


def close_self_closing(text):
    return re.sub(r"<(?!(?:%s)\b)([A-Za-z][\w:-]*)(\s[^<>]*?)?/>" % VOID, r"<\1\2></\1>", text)


def spine(epub_dir):
    container = ElementTree.parse(epub_dir / "META-INF" / "container.xml")
    opf_rel = container.find(".//{*}rootfile").get("full-path")
    opf = epub_dir / opf_rel
    tree = ElementTree.parse(opf)
    items = {i.get("id"): i.get("href") for i in tree.iter("{http://www.idpf.org/2007/opf}item")}
    chapters = []
    for ref in tree.iter("{http://www.idpf.org/2007/opf}itemref"):
        href = items.get(ref.get("idref"))
        if href:
            chapters.append(opf.parent / html.unescape(href).split("#")[0])
    return chapters


def check_chapter(path, engine):
    text = close_self_closing(path.read_text(encoding="utf-8", errors="replace"))
    text = re.sub(r"<\?xml[^>]*\?>", "", text, count=1)
    style = f"<meta charset=\"utf-8\"/><style>{CSS}</style>"
    text = re.sub(r"</head>", lambda _: style + "</head>", text, count=1, flags=re.I) if re.search(r"</head>", text, re.I) else style + text
    script = f"<script>{engine}</script><script>{PROBE % json.dumps(CONFIGS)}</script>"
    text = re.sub(r"</body>", lambda _: script + "</body>", text, count=1, flags=re.I) if re.search(r"</body>", text, re.I) else text + script
    out = path.with_name(path.stem + ".cs-grid-test.html")
    out.write_text(text, encoding="utf-8")
    if WEBKIT:
        title = subprocess.run([WEBKIT, str(out), str(WIDTH), str(HEIGHT)], capture_output=True, text=True, timeout=120).stdout
        m = re.search(r"RESULT (.*)", title, re.S)
        return json.loads(m.group(1)) if m else None
    with tempfile.TemporaryDirectory() as profile:
        dom = subprocess.run([CHROME, "--headless=new", "--disable-gpu", "--no-first-run", f"--user-data-dir={profile}",
                              f"--window-size={WIDTH},{HEIGHT}", "--virtual-time-budget=8000", "--dump-dom", out.as_uri()],
                             capture_output=True, text=True, timeout=120).stdout
    m = re.search(r"<title>RESULT (.*?)</title>", dom, re.S)
    return json.loads(html.unescape(m.group(1))) if m else None


WEBKIT = None


def main(args):
    global WEBKIT
    engine = ENGINE.read_text(encoding="utf-8")
    if args[:1] == ["--webkit"]:
        # WKWebView, the Mac app's engine, through tools/webkit-title.swift compiled once.
        args = args[1:]
        WEBKIT = str(Path(tempfile.mkdtemp()) / "webkit-title")
        subprocess.run(["swiftc", "-O", "-o", WEBKIT, str(ROOT / "tools" / "webkit-title.swift")], check=True)
    failures = 0
    with tempfile.TemporaryDirectory() as tmp:
        books = []
        if not args:
            fixture = Path(tmp) / "fixture.xhtml"
            fixture.write_text(FIXTURE, encoding="utf-8")
            books.append(("built-in ruby fixture", [fixture]))
        for i, epub in enumerate(args):
            target = Path(tmp) / f"book{i}"
            with zipfile.ZipFile(epub) as z:
                z.extractall(target)
            books.append((Path(epub).name, spine(target)))
        for name, chapters in books:
            print(f"# {name}: {len(chapters)} chapters, {len(CONFIGS)} settings each")
            for chapter in chapters:
                if not chapter.exists():
                    print(f"FAIL {chapter.name}: missing from the EPUB"); failures += 1; continue
                results = check_chapter(chapter, engine)
                if results is None:
                    print(f"FAIL {chapter.name}: no result from Chrome"); failures += 1; continue
                bad = [r for r in results if r["offGrid"]]
                blocks = max(r["blocks"] for r in results); ruby = max(r["ruby"] for r in results)
                pages = max(r["lastPage"] for r in results) + 1
                if bad:
                    failures += 1
                    print(f"FAIL {chapter.name}: {blocks} blocks, {ruby} with ruby, up to {pages} pages")
                    for r in bad:
                        print(f"     {r['font']}px x {r['lh']} (pitch {r['pitch']:.2f}): {r['offGrid']} off grid, e.g. {r['samples']}")
                else:
                    print(f"ok   {chapter.name}: {blocks} blocks, {ruby} with ruby, up to {pages} pages")
    print("PASS" if failures == 0 else f"FAILED: {failures} chapter(s) off the line grid")
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
