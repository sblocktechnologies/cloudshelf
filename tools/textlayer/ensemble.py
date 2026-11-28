#!/usr/bin/env python3
"""Merge several mokuro passes of the same pages into one best-reading OCR directory.

Library use: merge(passes, out_dir, index, lexicon, tagger).

Usage: ensemble.py OUT_DIR --pass DIR:SCALE [--pass DIR:SCALE ...] --jmdict JMdict_e.gz --lexicon LEX.json
Boxes from each pass are matched by overlap (in the first pass's pixel space). For each box the text
whose tokens the dictionary and series lexicon recognise best wins; ties go to the larger scale.
Remaining unknown katakana tokens within one edit of a lexicon term are corrected. A log of every
decision is written beside OUT_DIR as <name>-log.json.
"""
from __future__ import annotations

import argparse
import json
from pathlib import Path

import fugashi

from textlayer import analyze

KATAKANA_TOKEN = lambda s: all("ァ" <= c <= "ヺ" or c in "ー・" for c in s)  # noqa: E731


def iou(a: list[float], b: list[float]) -> float:
    ix = max(0.0, min(a[2], b[2]) - max(a[0], b[0]))
    iy = max(0.0, min(a[3], b[3]) - max(a[1], b[1]))
    inter = ix * iy
    union = (a[2] - a[0]) * (a[3] - a[1]) + (b[2] - b[0]) * (b[3] - b[1]) - inter
    return inter / union if union else 0.0


def edit_distance(a: str, b: str) -> int:
    if abs(len(a) - len(b)) > 1:
        return 2
    previous = list(range(len(b) + 1))
    for i, ca in enumerate(a, 1):
        current = [i]
        for j, cb in enumerate(b, 1):
            current.append(min(previous[j] + 1, current[j - 1] + 1, previous[j - 1] + (ca != cb)))
        previous = current
    return previous[-1]


def unknown_count(tokens: list[dict]) -> int:
    return sum(1 for t in tokens if t["unknown"])


def correct_unknown(tokens: list[dict], lexicon: dict[str, dict], log: list[dict], page: str) -> str | None:
    """Replace unknown katakana tokens one edit away from a lexicon term. Returns the new text or None."""
    changed = False
    pieces = []
    # A box that is a single word is almost always a cry or sound effect; leave those alone.
    lone = sum(1 for t in tokens if t["pos"] not in analyze.SKIP_POS) <= 1
    for token in tokens:
        surface = token["surface"]
        key = analyze.normalize(surface)
        if token["unknown"] and not lone and len(key) >= 5 and KATAKANA_TOKEN(surface):
            candidates = [(edit_distance(key, k), e["term"]) for k, e in lexicon.items() if abs(len(k) - len(key)) <= 1]
            candidates = sorted(c for c in candidates if c[0] == 1)
            if len(candidates) >= 1 and (len(candidates) == 1 or candidates[0][1] != candidates[1][1]):
                log.append({"page": page, "kind": "lexicon-correction", "from": surface, "to": candidates[0][1]})
                pieces.append(candidates[0][1])
                changed = True
                continue
        pieces.append(surface)
    return "".join(pieces) if changed else None


def merge(passes: list[tuple[Path, float]], out_dir: Path, index: dict[str, list[dict]], lexicon: dict[str, dict],
          tagger: fugashi.Tagger) -> list[dict]:
    """Merge OCR passes [(dir, scale), ...] into out_dir in the first pass's pixel space. Returns the decision log."""
    base_dir, base_scale = passes[0]
    out_dir.mkdir(parents=True, exist_ok=True)
    log: list[dict] = []
    for base_file in sorted(base_dir.glob("*.json")):
        page = base_file.stem
        candidates_by_pass = []
        for directory, scale in passes:
            path = directory / base_file.name
            blocks = json.loads(path.read_text(encoding="utf-8")).get("blocks", []) if path.exists() else []
            factor = base_scale / scale
            for block in blocks:
                block["_box"] = [v * factor for v in block["box"]]
            candidates_by_pass.append((scale, blocks))
        base_data = json.loads(base_file.read_text(encoding="utf-8"))
        # Union of boxes: start from the base pass, then add boxes other passes found that nothing overlaps.
        pool: list[dict] = [dict(b, _scale=base_scale) for b in candidates_by_pass[0][1]]
        for scale, blocks in candidates_by_pass[1:]:
            for block in blocks:
                if all(iou(block["_box"], p["_box"]) < 0.4 for p in pool):
                    pool.append(dict(block, _scale=scale))
                    log.append({"page": page, "kind": "box-added", "scale": scale, "text": "".join(block["lines"])})
        merged_blocks = []
        for anchor in pool:
            options = []
            for scale, blocks in candidates_by_pass:
                best = max(blocks, key=lambda b: iou(anchor["_box"], b["_box"]), default=None)
                if best is not None and iou(anchor["_box"], best["_box"]) >= 0.4:
                    text = "".join(best["lines"])
                    tokens = analyze.analyze_text(tagger, index, text, lexicon)
                    options.append((unknown_count(tokens), -scale, text, best, tokens))
            if not options:
                continue
            # Fewest unknown tokens wins; then the text most passes agree on; then the larger scale.
            votes: dict[str, int] = {}
            for o in options:
                votes[o[2]] = votes.get(o[2], 0) + 1
            options.sort(key=lambda o: (o[0], -votes[o[2]], o[1]))
            chosen = options[0]
            texts = {o[2] for o in options}
            if len(texts) > 1:
                log.append({"page": page, "kind": "choice", "chosen": chosen[2], "scale": -chosen[1],
                            "others": [{"scale": -o[1], "text": o[2], "unknown": o[0]} for o in options[1:]]})
            corrected = correct_unknown(chosen[4], lexicon, log, page)
            block = {k: v for k, v in chosen[3].items() if not k.startswith("_")}
            block["box"] = [round(v) for v in anchor["_box"]]
            block["lines"] = [corrected or chosen[2]]
            block["source_scale"] = -chosen[1]
            merged_blocks.append(block)
        merged_blocks.sort(key=lambda b: (-b["box"][0], b["box"][1]))  # right-to-left, top-to-bottom reading order
        base_data["blocks"] = merged_blocks
        (out_dir / base_file.name).write_text(json.dumps(base_data, ensure_ascii=False), encoding="utf-8")
    (out_dir.parent / f"{out_dir.name}-log.json").write_text(json.dumps(log, ensure_ascii=False, indent=1), encoding="utf-8")
    return log


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("out_dir", type=Path)
    parser.add_argument("--pass", dest="passes", action="append", required=True, help="OCR_DIR:SCALE")
    parser.add_argument("--jmdict", type=Path, required=True)
    parser.add_argument("--lexicon", type=Path, required=True)
    args = parser.parse_args()
    index = analyze.load_index(args.jmdict, args.jmdict.with_suffix(".index.pkl"))
    lexicon = analyze.load_lexicon(args.lexicon)
    passes = []
    for spec in args.passes:
        directory, scale = spec.rsplit(":", 1)
        passes.append((Path(directory), float(scale)))
    log = merge(passes, args.out_dir, index, lexicon, fugashi.Tagger())
    print(json.dumps({"choices": sum(1 for e in log if e["kind"] == "choice"),
                      "corrections": sum(1 for e in log if e["kind"] == "lexicon-correction"),
                      "boxes_added": sum(1 for e in log if e["kind"] == "box-added")}, ensure_ascii=False))


if __name__ == "__main__":
    main()
