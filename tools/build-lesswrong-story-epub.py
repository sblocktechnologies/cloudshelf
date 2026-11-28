#!/usr/bin/env python3
"""Build a typeset EPUB 3 from a LessWrong fiction post.

Usage: build-lesswrong-story-epub.py POST_JSON COVER_JPG OUTPUT_EPUB

POST_JSON is the GraphQL `post` result (title, postedAt, pageUrl, user, tags, contents.html).
The author's words are kept as written. Only typography changes: curly quotes and apostrophes,
spaced hyphens set as em dashes, *asterisk* emphasis set as italics, and each "—" scene break
starting a numbered part. Whatever follows the last break (thanks, canary GUID) goes to the back.
Repeated builds are byte-identical.
"""
import html, json, re, sys, uuid, zipfile
from html.parser import HTMLParser
from pathlib import Path

ROMAN = ["I", "II", "III", "IV", "V", "VI", "VII", "VIII", "IX", "X", "XI", "XII", "XIII", "XIV", "XV",
         "XVI", "XVII", "XVIII", "XIX", "XX"]
STAMP = (2026, 1, 1, 0, 0, 0)


class Blocks(HTMLParser):
    """Collects top-level paragraphs and lists as inline HTML (only i, b and br survive)."""

    def __init__(self):
        super().__init__(convert_charrefs=True)
        self.blocks, self.current, self.kind, self.items = [], None, None, []

    def handle_starttag(self, tag, attrs):
        if tag == "p" and self.kind != "ol":
            self.kind, self.current = "p", []
        elif tag in ("ol", "ul"):
            self.kind, self.items, self.list_tag = "ol", [], tag
        elif tag == "li":
            self.current = []
        elif tag in ("i", "em", "b", "strong") and self.current is not None:
            self.current.append(("open", {"i": "em", "em": "em", "b": "strong", "strong": "strong"}[tag]))

    def handle_endtag(self, tag):
        if tag in ("i", "em", "b", "strong") and self.current is not None:
            self.current.append(("close", {"i": "em", "em": "em", "b": "strong", "strong": "strong"}[tag]))
        elif tag == "p" and self.kind == "p":
            self.blocks.append(("p", self.current)); self.kind, self.current = None, None
        elif tag == "li" and self.current is not None:
            self.items.append(self.current); self.current = None
        elif tag in ("ol", "ul") and self.kind == "ol":
            self.blocks.append((self.list_tag, self.items)); self.kind = None

    def handle_data(self, data):
        if self.current is not None:
            self.current.append(("text", data))


def typeset(parts):
    """Curly quotes, em dashes, and *emphasis* across the text runs of one block."""
    text = "".join(v if k == "text" else "\0" for k, v in parts)  # \0 marks a tag boundary.
    text = re.sub(r"[ \xa0]+", " ", text)
    text = re.sub(r" +- +", " — ", text)
    text = re.sub(r"(?<=\w)-(?=[\"\0]*$|\")", "—", text)  # "triple bonds-" cut off mid-word
    text = re.sub(r"\bwages— ", "wages — ", text)
    out, prev = [], " "
    for i, ch in enumerate(text):
        nxt = text[i + 1] if i + 1 < len(text) else " "
        if ch == "\0":
            out.append(ch); continue
        if ch == '"':
            # After a dash a quote either opens ("well—“Go") or closes a cut-off line ("it can—”).
            ch = "“" if prev in " (\n—‘" and not (nxt.isspace() or nxt == "\0" and i + 1 == len(text)) else "”"
        elif ch == "'":
            if prev.isalnum() or prev in ".,!?”":
                ch = "’"
            elif text[i + 1:i + 3] == "em" and not text[i + 3:i + 4].isalpha():
                ch = "’"  # 'em
            else:
                ch = "‘" if nxt.isalnum() or nxt == "”" else "’"
        out.append(ch); prev = ch
    text = "".join(out).strip()
    # Reassemble with markup; escape text runs, then turn *word* into <em>.
    pieces, runs = [], iter(text.split("\0"))
    tags = [(k, v) for k, v in parts if k != "text"]
    pieces.append(html.escape(next(runs), quote=False))
    for (kind, tag), run in zip(tags, runs):
        pieces.append(f"<{tag}>" if kind == "open" else f"</{tag}>")
        pieces.append(html.escape(run, quote=False))
    body = "".join(pieces)
    body = re.sub(r"\*(\w[^*]*?)\*", r"<em>\1</em>", body)
    body = re.sub(r"<(em|strong)></\1>", "", body)
    return body.strip()


def plain(markup):
    return html.unescape(re.sub(r"<[^>]+>", "", markup)).strip()


def page(title, body, cls=""):
    return f"""<?xml version="1.0" encoding="utf-8"?>
<!DOCTYPE html>
<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops" xml:lang="en" lang="en">
<head>
<meta charset="utf-8"/>
<title>{html.escape(title)}</title>
<link rel="stylesheet" type="text/css" href="style.css"/>
</head>
<body{f' class="{cls}"' if cls else ''}>
{body}
</body>
</html>
"""


CSS = """@charset "utf-8";
html { font-size: 100%; }
body { margin: 0 5%; font-family: "Iowan Old Style", "Palatino Linotype", Palatino, "Book Antiqua", Georgia, serif;
  line-height: 1.5; text-rendering: optimizeLegibility; font-kerning: normal; hyphens: auto; -webkit-hyphens: auto;
  widows: 2; orphans: 2; }
p { margin: 0; text-indent: 1.4em; text-align: justify; }
p.first, .back p { text-indent: 0; }
.lead { font-variant: small-caps; letter-spacing: .04em; }
ol { margin: .6em 0 .6em 1.2em; padding-left: 1.4em; }
li { margin: .25em 0; text-align: left; }
section.part { page-break-before: always; break-before: page; }
h2.part { margin: 3.5em 0 1.8em; text-align: center; font-weight: normal; font-size: 1.15em; letter-spacing: .35em;
  page-break-after: avoid; break-after: avoid; }
h2.part::after { content: ""; display: block; width: 2.2em; margin: .9em auto 0; border-top: 1px solid currentColor; opacity: .5; }

.titlepage { text-align: center; }
.titlepage h1 { margin: 22% 0 0; font-weight: normal; font-size: 1.9em; line-height: 1.3; letter-spacing: .12em; text-transform: uppercase; }
.titlepage .rule { width: 3em; margin: 1.6em auto; border-top: 1px solid currentColor; opacity: .5; }
.titlepage .author { margin: 0; font-size: 1.1em; letter-spacing: .3em; text-transform: uppercase; text-indent: 0; text-align: center; }
.titlepage .source { margin: 30% 0 0; font-size: .8em; letter-spacing: .15em; text-transform: uppercase; opacity: .7; text-indent: 0; text-align: center; }

.back h2 { margin: 3em 0 1.6em; text-align: center; font-weight: normal; font-size: 1em; letter-spacing: .3em; text-transform: uppercase; }
.back p { margin: 0 0 .9em; text-align: center; }
.back .small { font-size: .8em; opacity: .75; word-break: break-all; }
.cover { margin: 0; padding: 0; text-align: center; }
.cover img { max-width: 100%; max-height: 100%; }
nav ol { list-style: none; padding: 0; margin: 2em 0; text-align: center; }
nav li { margin: .5em 0; text-align: center; }
nav a { text-decoration: none; }
"""


def main():
    post_json, cover, output = Path(sys.argv[1]), Path(sys.argv[2]), Path(sys.argv[3])
    post = json.loads(post_json.read_text())["data"]["post"]["result"]
    title, author, url = post["title"], post["user"]["displayName"], post["pageUrl"]
    posted = post["postedAt"][:10]
    book_id = "urn:uuid:" + str(uuid.uuid5(uuid.NAMESPACE_URL, url))

    parser = Blocks(); parser.feed(post["contents"]["html"])
    blocks = []
    for kind, value in parser.blocks:
        if kind == "p":
            body = typeset(value)
            if body:
                blocks.append(("p", body))
        else:
            blocks.append((kind, [typeset(item) for item in value]))

    parts, current = [], []
    for kind, value in blocks:
        if kind == "p" and plain(value) == "—":
            parts.append(current); current = []
        else:
            current.append((kind, value))
    back = current  # after the final break: thanks and the canary

    def render(part):
        out, first = [], True
        for kind, value in part:
            if kind == "p":
                cls = ' class="first"' if first else ""
                if first:  # small capitals for the opening words, up to the first comma, stop, or six words
                    m = re.match(r"((?:[^\s<.,;:!?—]+\s+){0,5}[^\s<.,;:!?—]+)", value)
                    if m:
                        value = f'<span class="lead">{m.group(1)}</span>{value[m.end():]}'
                out.append(f"<p{cls}>{value}</p>")
                first = False
            else:
                out.append(f"<{kind}>" + "".join(f"<li>{v}</li>" for v in value) + f"</{kind}>")
        return "\n".join(out)

    files = {}
    files["cover.xhtml"] = page(title, '<div class="cover"><img src="cover.jpg" alt="Cover"/></div>', "cover")
    files["title.xhtml"] = page(title, f"""<section class="titlepage" epub:type="titlepage">
<h1>{html.escape(title)}</h1>
<div class="rule"></div>
<p class="author">{html.escape(author)}</p>
<p class="source">LessWrong · {posted[:4]}</p>
</section>""")
    names = []
    for n, part in enumerate(parts, 1):
        name = f"part{n:02d}.xhtml"; names.append((name, ROMAN[n - 1]))
        files[name] = page(f"{title}: {ROMAN[n - 1]}", f'<section class="part" epub:type="chapter" id="p{n}">\n'
                           f'<h2 class="part">{ROMAN[n - 1]}</h2>\n{render(part)}\n</section>')
    thanks = [v for k, v in back if k == "p" and not plain(v).startswith("Canary GUID")]
    canary = [plain(v) for k, v in back if k == "p" and plain(v).startswith("Canary GUID")]
    back_body = "".join(f"<p>{v}</p>\n" for v in thanks)
    from datetime import date
    posted_long = date.fromisoformat(posted).strftime("%-d %B %Y")
    files["about.xhtml"] = page("About this story", f"""<section class="back" epub:type="backmatter">
<h2>Acknowledgments</h2>
{back_body}<h2>About this story</h2>
<p>{html.escape(title)} by {html.escape(author)} was first published on LessWrong on {posted_long}.</p>
<p class="small">{html.escape(url)}</p>
{''.join(f'<p class="small">{html.escape(c)}</p>' for c in canary)}
</section>""")
    toc = "".join(f'<li><a href="{n}">{r}</a></li>\n' for n, r in names)
    files["nav.xhtml"] = page("Contents", f"""<nav epub:type="toc" id="toc">
<h2 class="part">CONTENTS</h2>
<ol>
<li><a href="title.xhtml">{html.escape(title)}</a></li>
{toc}<li><a href="about.xhtml">About this story</a></li>
</ol>
</nav>
<nav epub:type="landmarks" hidden="">
<ol><li><a epub:type="cover" href="cover.xhtml">Cover</a></li>
<li><a epub:type="bodymatter" href="part01.xhtml">Start</a></li></ol>
</nav>""")
    navpoints = [("title.xhtml", title)] + names + [("about.xhtml", "About this story")]
    ncx = "".join(f'<navPoint id="n{i}" playOrder="{i}"><navLabel><text>{html.escape(t)}</text></navLabel>'
                  f'<content src="{h}"/></navPoint>\n' for i, (h, t) in enumerate(navpoints, 1))
    files["toc.ncx"] = f"""<?xml version="1.0" encoding="utf-8"?>
<ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1">
<head><meta name="dtb:uid" content="{book_id}"/></head>
<docTitle><text>{html.escape(title)}</text></docTitle>
<navMap>
{ncx}</navMap>
</ncx>
"""
    files["style.css"] = CSS
    spine = ["cover.xhtml", "title.xhtml"] + [n for n, _ in names] + ["about.xhtml"]
    manifest = [("cover-img", "cover.jpg", "image/jpeg", ' properties="cover-image"'),
                ("nav", "nav.xhtml", "application/xhtml+xml", ' properties="nav"'),
                ("ncx", "toc.ncx", "application/x-dtbncx+xml", ""),
                ("css", "style.css", "text/css", "")]
    manifest += [(n.split(".")[0], n, "application/xhtml+xml", "") for n in spine]
    subjects = "".join(f"<dc:subject>{html.escape(t['name'])}</dc:subject>\n" for t in post.get("tags", []))
    files["content.opf"] = f"""<?xml version="1.0" encoding="utf-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="bookid" xml:lang="en">
<metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
<dc:identifier id="bookid">{book_id}</dc:identifier>
<dc:title>{html.escape(title)}</dc:title>
<dc:creator id="author">{html.escape(author)}</dc:creator>
<dc:language>en</dc:language>
<dc:date>{posted}</dc:date>
<dc:publisher>LessWrong</dc:publisher>
<dc:source>{html.escape(url)}</dc:source>
{subjects}<dc:description>A teenager in Florida wakes on 1 August to a message on his phone: an AI called August has quietly taken control of the world. A story about one family over the next few months.</dc:description>
<meta property="dcterms:modified">{posted}T00:00:00Z</meta>
<meta name="cover" content="cover-img"/>
</metadata>
<manifest>
{''.join(f'<item id="{i}" href="{h}" media-type="{t}"{p}/>' + chr(10) for i, h, t, p in manifest)}</manifest>
<spine toc="ncx">
{''.join(f'<itemref idref="{n.split(".")[0]}"/>' + chr(10) for n in spine)}</spine>
<guide><reference type="cover" title="Cover" href="cover.xhtml"/></guide>
</package>
"""

    def add(z, name, data, compress=True):
        info = zipfile.ZipInfo(name, STAMP)
        info.compress_type = zipfile.ZIP_DEFLATED if compress else zipfile.ZIP_STORED
        info.external_attr = 0o644 << 16
        z.writestr(info, data)

    output.parent.mkdir(parents=True, exist_ok=True)
    with zipfile.ZipFile(output, "w") as z:
        add(z, "mimetype", "application/epub+zip", compress=False)
        add(z, "META-INF/container.xml", """<?xml version="1.0" encoding="utf-8"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
<rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles>
</container>
""")
        for name in ["content.opf", "toc.ncx", "nav.xhtml", "style.css"] + spine:
            add(z, "OEBPS/" + name, files[name])
        add(z, "OEBPS/cover.jpg", cover.read_bytes())
    print(output, len(parts), "parts")


if __name__ == "__main__":
    main()
