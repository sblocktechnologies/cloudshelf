#!/usr/bin/env python3
"""Turn mokuro OCR boxes into tokens with furigana and JMdict glosses.

Usage: analyze.py OCR_DIR OUT_JSON --jmdict JMdict_e.gz [--index jmdict-index.pkl]
Each box gets tokens [{surface, reading, base, pos, gloss, unknown, ruby:[{text, rt}]}]. A token is
"unknown" when the tokenizer had to guess it and JMdict has no entry, which usually means an OCR error.
"""
from __future__ import annotations

import argparse
import gzip
import json
import pickle
import re
import xml.etree.ElementTree as ET
from pathlib import Path

import fugashi

CONTENT_POS = {"名詞", "動詞", "形容詞", "形状詞", "副詞", "感動詞", "連体詞", "接頭辞", "接尾辞", "代名詞"}
SKIP_POS = {"助詞", "助動詞", "補助記号", "記号", "空白"}
PRIORITY = re.compile(r"^(news1|ichi1|spec1|spec2|gai1|nf0[0-9]|nf1[0-9])$")
KANJI = re.compile(r"[一-鿿㐀-䶿々〆]")


def kata_to_hira(text: str) -> str:
    return "".join(chr(ord(c) - 0x60) if "ァ" <= c <= "ヶ" else c for c in text)


def build_index(jmdict_gz: Path) -> dict[str, list[dict]]:
    index: dict[str, list[dict]] = {}
    with gzip.open(jmdict_gz, "rb") as handle:
        for _, element in ET.iterparse(handle, events=("end",)):
            if element.tag != "entry":
                continue
            kebs = [k.text for k in element.iter("keb") if k.text]
            rebs = [r.text for r in element.iter("reb") if r.text]
            glosses: list[str] = []
            for sense in element.iter("sense"):
                senses = [g.text for g in sense.findall("gloss") if g.text]
                if senses:
                    glosses.append("; ".join(senses[:3]))
                if len(glosses) >= 3:
                    break
            common = any(PRIORITY.match(p.text or "") for p in element.iter("ke_pri")) or any(
                PRIORITY.match(p.text or "") for p in element.iter("re_pri")
            )
            entry = {"k": kebs, "r": rebs, "g": glosses, "common": common}
            for key in set(kebs + rebs):
                index.setdefault(key, []).append(entry)
            element.clear()
    return index


def load_index(jmdict_gz: Path, cache: Path) -> dict[str, list[dict]]:
    if cache.exists() and cache.stat().st_mtime >= jmdict_gz.stat().st_mtime:
        return pickle.loads(cache.read_bytes())
    index = build_index(jmdict_gz)
    cache.write_bytes(pickle.dumps(index, protocol=pickle.HIGHEST_PROTOCOL))
    return index


def lookup(index: dict[str, list[dict]], candidates: list[str], reading: str | None) -> dict | None:
    for candidate in candidates:
        entries = index.get(candidate)
        if not entries:
            continue
        # Prefer an entry whose reading matches what the tokenizer heard, then common entries.
        if reading:
            matching = [e for e in entries if reading in e["r"]]
            if matching:
                entries = matching
        entries = sorted(entries, key=lambda e: (not e["common"], len(e["g"]) == 0))
        best = entries[0]
        if best["g"]:
            return {"headword": (best["k"] or best["r"])[0], "reading": best["r"][0] if best["r"] else None, "glosses": best["g"]}
    return None


def ruby_segments(surface: str, reading: str) -> list[dict]:
    """Align okurigana so furigana sits over the kanji core only."""
    if not KANJI.search(surface) or not reading:
        return [{"text": surface}]
    hira_surface = kata_to_hira(surface)
    lead = 0
    while lead < len(surface) and lead < len(reading) and not KANJI.match(surface[lead]) and hira_surface[lead] == reading[lead]:
        lead += 1
    tail = 0
    while (
        tail < len(surface) - lead
        and tail < len(reading) - lead
        and not KANJI.match(surface[-1 - tail])
        and hira_surface[-1 - tail] == reading[-1 - tail]
    ):
        tail += 1
    core = surface[lead : len(surface) - tail]
    core_reading = reading[lead : len(reading) - tail]
    segments = []
    if lead:
        segments.append({"text": surface[:lead]})
    segments.append({"text": core, "rt": core_reading})
    if tail:
        segments.append({"text": surface[len(surface) - tail :]})
    return segments


def normalize(text: str) -> str:
    return kata_to_hira(text).replace("ー", "").replace("〜", "").replace("～", "")


def load_lexicon(path: Path | None) -> dict[str, dict]:
    if path is None:
        return {}
    raw = json.loads(path.read_text(encoding="utf-8"))
    lexicon: dict[str, dict] = {}
    for term, value in raw.items():
        lexicon.setdefault(normalize(term), {"term": term, **value})
    return lexicon


def merge_lexicon_terms(tokens: list[dict], lexicon: dict[str, dict]) -> list[dict]:
    """Greedy longest match of lexicon terms over consecutive tokens (up to six)."""
    if not lexicon:
        return tokens
    merged: list[dict] = []
    i = 0
    while i < len(tokens):
        hit = None
        for span in range(min(6, len(tokens) - i), 0, -1):
            surface = "".join(t["surface"] for t in tokens[i : i + span])
            entry = lexicon.get(normalize(surface))
            if entry:
                hit = (span, surface, entry)
                break
        if hit:
            span, surface, entry = hit
            reading = "".join(t["reading"] or t["surface"] for t in tokens[i : i + span])
            merged.append({
                "surface": surface,
                "reading": reading,
                "base": surface,
                "pos": "名詞",
                "gloss": {"headword": entry["term"], "reading": None, "glosses": [f"{entry['en']} ({entry['kind']})"], "lexicon": True},
                "unknown": False,
                "ruby": ruby_segments(surface, reading) if reading else [{"text": surface}],
            })
            i += span
        else:
            merged.append(tokens[i])
            i += 1
    return merged


def analyze_text(tagger: fugashi.Tagger, index: dict[str, list[dict]], text: str, lexicon: dict[str, dict] | None = None) -> list[dict]:
    tokens = []
    for word in tagger(text):
        feature = word.feature
        pos = feature.pos1 or ""
        kana = feature.kana or ""
        reading = kata_to_hira(kana) if kana and kana != "*" else None
        base = feature.orthBase if feature.orthBase and feature.orthBase != "*" else word.surface
        lemma = feature.lemma if feature.lemma and feature.lemma != "*" else base
        gloss = None
        unknown = False
        if pos not in SKIP_POS and word.surface.strip():
            candidates = [c for c in (base, lemma, word.surface) if c]
            lemma_reading = kata_to_hira(feature.lemma_reading or "") if hasattr(feature, "lemma_reading") else None
            gloss = lookup(index, candidates, lemma_reading or reading)
            if gloss is None and reading and pos in CONTENT_POS:
                gloss = lookup(index, [reading], reading)
            unknown = gloss is None and pos in CONTENT_POS and (word.is_unk or not KANJI.search(word.surface))
        tokens.append({
            "surface": word.surface,
            "reading": reading,
            "base": base,
            "pos": pos,
            "gloss": gloss,
            "unknown": unknown,
            "ruby": ruby_segments(word.surface, reading) if reading else [{"text": word.surface}],
        })
    return merge_lexicon_terms(tokens, lexicon or {})


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("ocr_dir", type=Path)
    parser.add_argument("out_json", type=Path)
    parser.add_argument("--jmdict", type=Path, required=True)
    parser.add_argument("--index", type=Path)
    parser.add_argument("--lexicon", type=Path, help="JSON of series terms: {japanese: {en, kind}}")
    args = parser.parse_args()
    index = load_index(args.jmdict, args.index or args.jmdict.with_suffix(".index.pkl"))
    lexicon = load_lexicon(args.lexicon)
    tagger = fugashi.Tagger()

    pages = []
    totals = {"boxes": 0, "tokens": 0, "content": 0, "glossed": 0, "unknown": 0}
    for path in sorted(args.ocr_dir.glob("*.json")):
        data = json.loads(path.read_text(encoding="utf-8"))
        if not isinstance(data, dict):
            continue
        boxes = []
        for block in data.get("blocks", []):
            text = "".join(block.get("lines", []))
            tokens = analyze_text(tagger, index, text, lexicon)
            totals["boxes"] += 1
            totals["tokens"] += len(tokens)
            for token in tokens:
                if token["pos"] in CONTENT_POS:
                    totals["content"] += 1
                    totals["glossed"] += token["gloss"] is not None
                    totals["unknown"] += token["unknown"]
            boxes.append({"box": block["box"], "vertical": block.get("vertical", False), "text": text, "tokens": tokens})
        pages.append({"page": path.stem, "width": data.get("img_width"), "height": data.get("img_height"), "boxes": boxes})
    args.out_json.write_text(json.dumps({"pages": pages, "totals": totals}, ensure_ascii=False, indent=1), encoding="utf-8")
    print(json.dumps(totals))


if __name__ == "__main__":
    main()
