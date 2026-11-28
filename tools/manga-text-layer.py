#!/usr/bin/env python3
"""Build a CloudShelf manga text layer for one or more CBZ files.

Usage:
  manga-text-layer.py build CBZ [CBZ ...] --out DIR --dict-dir DIR [--scales 1,2,3] [--work DIR] [--review DIR]
  manga-text-layer.py review LAYER_JSON CBZ OUT_HTML [--pages N]

The text layer for a comic is `<documentSha256>.json` in the server's `data/text-layers` directory,
served at `GET /api/v1/items/{id}/text-layer`. It holds every OCR text box with its page pixel bounds,
tokens, furigana segments, and glosses. Nothing in the CBZ changes.

Run from the OCR virtualenv (see docs/design/manga-text-layer.md). Each CBZ is extracted to a work
directory, OCR'd by mokuro once per upscale factor, merged by textlayer.ensemble (dictionary-validated
best reading per box, majority vote, series-lexicon correction), then tokenized and glossed by
textlayer.analyze. `--dict-dir` holds JMdict_e.gz, its cached index, and pokemon-lexicon.json.
"""
from __future__ import annotations

import argparse
import datetime as dt
import hashlib
import json
import os
import shutil
import subprocess
import sys
import tempfile
import zipfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import fugashi  # noqa: E402

from textlayer import analyze, ensemble  # noqa: E402

PAGE_SUFFIXES = {".jpg", ".jpeg", ".png", ".webp", ".gif"}
LAYER_VERSION = 1


def sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        for chunk in iter(lambda: handle.read(1 << 20), b""):
            digest.update(chunk)
    return digest.hexdigest()


def extract_pages(cbz: Path, target: Path) -> list[Path]:
    """Extract page images in the same order the server's page manifest uses: sorted entry names."""
    target.mkdir(parents=True, exist_ok=True)
    pages = []
    with zipfile.ZipFile(cbz) as archive:
        names = sorted(n for n in archive.namelist() if not n.endswith("/") and Path(n).suffix.lower() in PAGE_SUFFIXES
                       and not Path(n).name.startswith("."))
        for index, name in enumerate(names):
            suffix = Path(name).suffix.lower()
            out = target / f"{index:04d}{suffix}"
            with archive.open(name) as source, out.open("wb") as sink:
                shutil.copyfileobj(source, sink)
            pages.append(out)
    return pages


def upscale(pages: list[Path], target: Path, factor: int) -> None:
    from PIL import Image

    target.mkdir(parents=True, exist_ok=True)
    for page in pages:
        image = Image.open(page).convert("RGB")
        image.resize((image.width * factor, image.height * factor), Image.LANCZOS).save(target / f"{page.stem}.png")


def run_mokuro(pages_dir: Path) -> Path:
    mokuro = Path(sys.executable).with_name("mokuro")
    if not mokuro.exists():
        raise SystemExit(f"mokuro not found beside the interpreter: {mokuro}")
    env = dict(os.environ)
    subprocess.run([str(mokuro), str(pages_dir), "--disable_confirmation"], check=True, env=env,
                   stdout=subprocess.DEVNULL, stderr=subprocess.PIPE)
    ocr_dir = pages_dir.parent / "_ocr" / pages_dir.name
    if not ocr_dir.is_dir():
        raise SystemExit(f"mokuro produced no output for {pages_dir}")
    return ocr_dir


def box_id(page_index: int, bbox: list[int]) -> str:
    return hashlib.sha1(f"{page_index}:{':'.join(str(v) for v in bbox)}".encode()).hexdigest()[:10]


def build_layer(cbz: Path, dict_dir: Path, scales: list[int], work: Path, review_dir: Path | None) -> dict:
    document_sha = sha256_file(cbz)
    job = work / document_sha[:16]
    if job.exists():
        shutil.rmtree(job)
    pages = extract_pages(cbz, job / "pages")
    if not pages:
        raise SystemExit(f"{cbz.name}: no page images")
    passes = []
    for scale in scales:
        if scale == 1:
            passes.append((run_mokuro(job / "pages"), 1))
        else:
            upscale(pages, job / f"pages{scale}x", scale)
            passes.append((run_mokuro(job / f"pages{scale}x"), scale))
    jmdict = dict_dir / "JMdict_e.gz"
    lexicon_path = dict_dir / "pokemon-lexicon.json"
    index = analyze.load_index(jmdict, jmdict.with_suffix(".index.pkl"))
    lexicon = analyze.load_lexicon(lexicon_path if lexicon_path.exists() else None)
    tagger = fugashi.Tagger()
    merged_dir = job / "_ocr" / "merged"
    log = ensemble.merge(passes, merged_dir, index, lexicon, tagger)

    layer_pages = []
    for page_index, page in enumerate(pages):
        ocr = json.loads((merged_dir / f"{page.stem}.json").read_text(encoding="utf-8"))
        boxes = []
        for block in ocr.get("blocks", []):
            text = "".join(block.get("lines", []))
            bbox = [int(round(v)) for v in block["box"]]
            boxes.append({
                "id": box_id(page_index, bbox),
                "bbox": bbox,
                "vertical": bool(block.get("vertical", False)),
                "text": text,
                "tokens": analyze.analyze_text(tagger, index, text, lexicon),
            })
        layer_pages.append({"index": page_index, "width": ocr.get("img_width"), "height": ocr.get("img_height"), "boxes": boxes})

    layer = {
        "version": LAYER_VERSION,
        "documentSha256": document_sha,
        "source": cbz.name,
        "generatedAt": dt.datetime.now(dt.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
        "generator": {
            "ocr": "mokuro + manga-ocr",
            "scales": scales,
            "tokenizer": "fugashi unidic-lite",
            "dictionaries": ["JMdict"] + (["pokemon-lexicon"] if lexicon else []),
        },
        "pageCount": len(layer_pages),
        "pages": layer_pages,
    }
    if review_dir is not None:
        review_dir.mkdir(parents=True, exist_ok=True)
        from textlayer import review

        review.write_review(layer, job / "pages", log, review_dir / f"{document_sha[:16]}.html", pages=len(pages))
    shutil.rmtree(job / "_ocr", ignore_errors=True)
    for scale in scales:
        if scale != 1:
            shutil.rmtree(job / f"pages{scale}x", ignore_errors=True)
    return layer


def summarize(layer: dict) -> dict:
    boxes = tokens = content = glossed = unknown = 0
    for page in layer["pages"]:
        for box in page["boxes"]:
            boxes += 1
            for token in box["tokens"]:
                tokens += 1
                if token["pos"] in analyze.CONTENT_POS:
                    content += 1
                    glossed += token["gloss"] is not None
                    unknown += token["unknown"]
    return {"pages": layer["pageCount"], "boxes": boxes, "tokens": tokens, "content": content, "glossed": glossed, "unknown": unknown}


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = parser.add_subparsers(dest="command", required=True)
    build = sub.add_parser("build")
    build.add_argument("cbz", nargs="+", type=Path)
    build.add_argument("--out", type=Path, required=True, help="server data/text-layers directory")
    build.add_argument("--dict-dir", type=Path, required=True)
    build.add_argument("--scales", default="1,2,3")
    build.add_argument("--work", type=Path, help="scratch directory for extracted and upscaled pages")
    build.add_argument("--review", type=Path, help="write an HTML QA page per comic into this directory")
    build.add_argument("--force", action="store_true", help="rebuild even when the layer exists")
    rev = sub.add_parser("review")
    rev.add_argument("layer", type=Path)
    rev.add_argument("cbz", type=Path)
    rev.add_argument("out_html", type=Path)
    rev.add_argument("--pages", type=int, default=12)
    args = parser.parse_args()

    if args.command == "review":
        from textlayer import review

        layer = json.loads(args.layer.read_text(encoding="utf-8"))
        with tempfile.TemporaryDirectory(dir=args.out_html.parent) as scratch:
            pages_dir = Path(scratch) / "pages"
            extract_pages(args.cbz, pages_dir)
            review.write_review(layer, pages_dir, [], args.out_html, pages=args.pages)
        print(f"wrote {args.out_html}")
        return

    scales = [int(v) for v in args.scales.split(",") if v.strip()]
    args.out.mkdir(parents=True, exist_ok=True)
    work = args.work or Path(tempfile.mkdtemp(prefix="text-layer-"))
    for cbz in args.cbz:
        document_sha = sha256_file(cbz)
        target = args.out / f"{document_sha}.json"
        if target.exists() and not args.force:
            print(f"skip {cbz.name}: {target.name} exists")
            continue
        layer = build_layer(cbz, args.dict_dir, scales, work, args.review)
        staged = target.with_suffix(".json.tmp")
        staged.write_text(json.dumps(layer, ensure_ascii=False, separators=(",", ":")), encoding="utf-8")
        os.chmod(staged, 0o644)
        staged.replace(target)
        print(f"{cbz.name}: {json.dumps(summarize(layer), ensure_ascii=False)} -> {target.name}")


if __name__ == "__main__":
    main()
