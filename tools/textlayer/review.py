#!/usr/bin/env python3
"""HTML QA page for a text layer: page images with numbered boxes beside furigana text and glosses.

Library use: write_review(layer, pages_dir, log, out_html, pages). The CLI is tools/manga-text-layer.py review.
"""
from __future__ import annotations

import base64
import html
import io
import json
from pathlib import Path

from PIL import Image, ImageDraw

SKIP_POS = {"助詞", "助動詞", "補助記号", "記号", "空白"}


def ruby_html(token: dict) -> str:
    parts = []
    for segment in token["ruby"]:
        text = html.escape(segment["text"])
        if segment.get("rt"):
            parts.append(f"<ruby>{text}<rt>{html.escape(segment['rt'])}</rt></ruby>")
        else:
            parts.append(text)
    body = "".join(parts)
    if token["unknown"]:
        return f"<mark class=unk title='not in dictionary'>{body}</mark>"
    if token.get("gloss") and token["gloss"].get("lexicon"):
        return f"<span class=lex>{body}</span>"
    return body


def gloss_html(token: dict) -> str | None:
    if token["pos"] in SKIP_POS or not token["surface"].strip():
        return None
    gloss = token.get("gloss")
    reading = token.get("reading") or ""
    head = html.escape(token["surface"])
    if reading and reading != token["surface"]:
        head += f" <span class=rd>{html.escape(reading)}</span>"
    if gloss is None:
        return f"<li><b>{head}</b> <span class=miss>no entry</span></li>"
    first = gloss["glosses"][0]
    cls = " class=lexg" if gloss.get("lexicon") else ""
    return f"<li{cls}><b>{head}</b> {html.escape(first)}</li>"


def write_review(layer: dict, pages_dir: Path, log: list[dict], out_html: Path, pages: int = 12) -> None:
    images = sorted(p for p in pages_dir.iterdir() if p.suffix.lower() in {".jpg", ".jpeg", ".png", ".webp", ".gif"})
    choices = {(e["page"], e["chosen"]): e for e in log if e["kind"] == "choice"}
    corrections = {(e["page"], e["to"]): e["from"] for e in log if e["kind"] == "lexicon-correction"}
    boxes_total = sum(len(p["boxes"]) for p in layer["pages"])
    unknown_total = sum(1 for p in layer["pages"] for b in p["boxes"] for t in b["tokens"] if t["unknown"])

    sections = []
    for page in layer["pages"][:pages]:
        if page["index"] >= len(images):
            break
        image_path = images[page["index"]]
        image = Image.open(image_path).convert("RGB")
        draw = ImageDraw.Draw(image)
        cards = []
        for number, box in enumerate(page["boxes"], start=1):
            x1, y1, x2, y2 = box["bbox"]
            draw.rectangle([x1, y1, x2, y2], outline=(200, 50, 50), width=2)
            draw.rectangle([x1, y1 - 14, x1 + 18, y1], fill=(200, 50, 50))
            draw.text((x1 + 3, y1 - 13), str(number), fill=(255, 255, 255))
            text_html = "".join(ruby_html(t) for t in box["tokens"])
            notes = []
            choice = choices.get((image_path.stem, box["text"]))
            if choice:
                others = ", ".join(f"{o['scale']:.0f}x: {html.escape(o['text'])}" for o in choice["others"] if o["text"] != box["text"])
                if others:
                    notes.append(f"chose {choice['scale']:.0f}x over {others}")
            for (log_page, to), source in corrections.items():
                if log_page == image_path.stem and to in box["text"]:
                    notes.append(f"corrected {html.escape(source)} to {html.escape(to)} from the series lexicon")
            glosses = [g for g in (gloss_html(t) for t in box["tokens"]) if g]
            note_html = "".join(f"<p class=note>{n}</p>" for n in notes)
            cards.append(
                f"<article><div class=head><span class=n>{number}</span><span class=o>{'縦' if box['vertical'] else '横'}</span>"
                f"<span class=o>{html.escape(box['id'])}</span></div>"
                f"<p class=jp lang=ja>{text_html}</p>{note_html}<ul class=gl>{''.join(glosses)}</ul></article>"
            )
        buffer = io.BytesIO()
        image.save(buffer, format="JPEG", quality=82)
        uri = "data:image/jpeg;base64," + base64.b64encode(buffer.getvalue()).decode("ascii")
        sections.append(
            f"<section><h2>Page {page['index'] + 1} · {len(page['boxes'])} boxes</h2>"
            f"<div class=row><img src='{uri}' alt='page {page['index'] + 1}'><div class=cards>{''.join(cards) or '<p class=note>No text boxes.</p>'}</div></div></section>"
        )

    title = html.escape(layer.get("source", "text layer"))
    out = f"""<title>Text Layer Review</title>
<meta name="claude:viewport-fit-sides" content="cover">
<style>
/* Layout: one section per page with the page image beside a column of box cards. */
:root {{ --bg:#f7f4ee; --fg:#211f1b; --muted:#6e685d; --line:#ddd6c9; --accent:#b8322c; --lex:#1f6f8b; --unk:#f5d58a; --card:#fffdf9; --font-body:-apple-system, system-ui, "Hiragino Sans", "Noto Sans JP", sans-serif; }}
@media (prefers-color-scheme: dark) {{ :root:not([data-theme="light"]) {{ --bg:#1a1917; --fg:#ebe6dc; --muted:#9d968a; --line:#33302b; --accent:#e0605a; --lex:#6fb6d0; --unk:#6b5a1f; --card:#222120; color-scheme: dark; }} }}
:root[data-theme="dark"] {{ --bg:#1a1917; --fg:#ebe6dc; --muted:#9d968a; --line:#33302b; --accent:#e0605a; --lex:#6fb6d0; --unk:#6b5a1f; --card:#222120; color-scheme: dark; }}
body {{ margin:0; padding-block:20px 40px; padding-left:max(16px, env(safe-area-inset-left, 0px)); padding-right:max(16px, env(safe-area-inset-right, 0px)); background:var(--bg); color:var(--fg); font:15px/1.5 var(--font-body); }}
h1 {{ font-size:22px; margin:0 0 4px; text-wrap:balance; }} p.sub {{ color:var(--muted); margin:0 0 16px; max-width:65ch; }}
h2 {{ font-size:16px; margin:32px 0 8px; font-variant-numeric:tabular-nums; }}
.legend {{ color:var(--muted); font-size:13px; max-width:65ch; }}
.row {{ display:flex; gap:16px; flex-wrap:wrap; align-items:flex-start; }}
img {{ max-width:100%; width:380px; border:1px solid var(--line); border-radius:4px; }}
.cards {{ flex:1; min-width:280px; display:flex; flex-direction:column; gap:10px; }}
article {{ background:var(--card); border:1px solid var(--line); border-radius:6px; padding:10px 12px; }}
.head {{ display:flex; gap:8px; font-size:12px; color:var(--muted); }} .n {{ color:var(--accent); font-weight:700; }}
p.jp {{ font-size:21px; line-height:2; margin:4px 0 2px; }}
rt {{ font-size:10px; color:var(--muted); }}
mark.unk {{ background:var(--unk); color:inherit; border-radius:3px; }} .lex {{ color:var(--lex); }}
p.note {{ margin:2px 0; font-size:13px; color:var(--muted); }}
ul.gl {{ list-style:none; padding:0; margin:6px 0 0; display:flex; flex-wrap:wrap; gap:4px 14px; font-size:13px; }}
ul.gl li {{ min-width:0; }} ul.gl b {{ font-weight:600; }} .rd {{ color:var(--muted); }} .miss {{ color:var(--accent); }} li.lexg {{ color:var(--lex); }}
</style>
<h1>Text Layer Review</h1>
<p class=sub>{title}: {boxes_total} text boxes on {layer['pageCount']} pages, {unknown_total} tokens unknown to the dictionaries. Showing the first {min(pages, len(layer['pages']))} pages.</p>
<p class=legend>Furigana sits over kanji only. <mark class=unk>Highlighted</mark> tokens are unknown to both dictionaries, which usually means an OCR misread or a cry. <span class=lex>Blue</span> tokens come from the series lexicon. Under each box, the content words with their first gloss.</p>
{"".join(sections)}"""
    out_html.write_text(out, encoding="utf-8")
