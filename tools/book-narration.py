#!/usr/bin/env python3
"""Build a detached, word-timed narration manifest for an EPUB.

The tool never modifies the source EPUB or audio. The prepare command extracts a
canonical plain-text transcript and source map. The merge command joins the
alignment responses of consecutive audio parts when a recording is longer than
the provider's single-request limit. The finalize command converts an ElevenLabs
Forced Alignment response into the compact manifest consumed by CloudShelf.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import os
from pathlib import Path, PurePosixPath
import re
import stat
import sys
import zipfile
import xml.etree.ElementTree as ET

TOKEN = re.compile(r"\w+(?:[’'-]\w+)*", re.UNICODE)
SENTENCE_END = re.compile(r"[.!?][\"'’”)]*$")


def local_name(tag: str) -> str:
    return tag.rsplit("}", 1)[-1]


def clean_space(value: str) -> str:
    return " ".join(value.split())


def safe_zip_path(base: str, href: str) -> str:
    raw = href.split("#", 1)[0].split("?", 1)[0]
    path = PurePosixPath(base).joinpath(raw)
    parts: list[str] = []
    for part in path.parts:
        if part in ("", "."):
            continue
        if part == "..":
            if not parts:
                raise ValueError("EPUB path escapes its root")
            parts.pop()
        else:
            parts.append(part)
    if not parts:
        raise ValueError("empty EPUB path")
    return "/".join(parts)


def visible_text(root: ET.Element) -> str:
    body = next((value for value in root.iter() if local_name(value.tag) == "body"), root)
    parts: list[str] = []

    def visit(value: ET.Element) -> None:
        if local_name(value.tag).lower() in {"script", "style", "noscript"}:
            return
        if value.text:
            parts.append(value.text)
        for child in value:
            visit(child)
            if child.tail:
                parts.append(child.tail)

    visit(body)
    return clean_space(" ".join(parts))


def document_title(root: ET.Element, fallback: str) -> str:
    for wanted in ("h1", "h2", "title"):
        for value in root.iter():
            if local_name(value.tag).lower() == wanted:
                title = clean_space("".join(value.itertext()))
                if title:
                    return title[:300]
    return fallback


def read_epub(epub: Path) -> tuple[list[dict], str]:
    with zipfile.ZipFile(epub) as archive:
        container = ET.fromstring(archive.read("META-INF/container.xml"))
        rootfile = next((value for value in container.iter() if local_name(value.tag) == "rootfile"), None)
        if rootfile is None:
            raise ValueError("EPUB package is missing")
        package_path = safe_zip_path("", rootfile.attrib["full-path"])
        package = ET.fromstring(archive.read(package_path))
        package_base = str(PurePosixPath(package_path).parent)
        if package_base == ".":
            package_base = ""
        manifest: dict[str, tuple[str, str]] = {}
        for value in package.iter():
            if local_name(value.tag) != "item":
                continue
            item_id = value.attrib.get("id", "")
            href = value.attrib.get("href", "")
            if item_id and href:
                manifest[item_id] = (safe_zip_path(package_base, href), value.attrib.get("media-type", ""))
        chapters: list[dict] = []
        transcript_parts: list[str] = []
        transcript_offset = 0
        for spine_index, value in enumerate(entry for entry in package.iter() if local_name(entry.tag) == "itemref"):
            item = manifest.get(value.attrib.get("idref", ""))
            if item is None or item[1] not in {"application/xhtml+xml", "text/html"}:
                continue
            path = item[0]
            document = ET.fromstring(archive.read(path).decode("utf-8-sig"))
            text = visible_text(document)
            # Android's EPUB archive addresses spine documents by their full ZIP path.
            relative = path
            if transcript_parts and text:
                transcript_offset += 2
            start = transcript_offset
            transcript_parts.append(text)
            transcript_offset += len(text)
            tokens = [
                {"start": match.start(), "end": match.end(), "text": match.group(0)}
                for match in TOKEN.finditer(text)
            ]
            sentence_ends: list[int] = []
            for index, token in enumerate(tokens):
                between_end = tokens[index + 1]["start"] if index + 1 < len(tokens) else len(text)
                suffix = text[token["end"]:between_end].strip()
                if index == len(tokens) - 1 or SENTENCE_END.search(token["text"] + suffix):
                    sentence_ends.append(index)
            chapters.append({
                "index": spine_index,
                "href": relative,
                "title": document_title(document, PurePosixPath(relative).stem),
                "textStart": start,
                "textEnd": transcript_offset,
                "tokenStarts": [token["start"] for token in tokens],
                "tokenEnds": [token["end"] for token in tokens],
                "sentenceEnds": sentence_ends,
            })
        return chapters, "\n\n".join(transcript_parts)


def write_private(path: Path, data: str) -> None:
    path.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
    path.write_text(data, encoding="utf-8")
    path.chmod(0o600)


def prepare(args: argparse.Namespace) -> None:
    epub = Path(args.epub).resolve(strict=True)
    output = Path(args.output).resolve()
    chapters, transcript = read_epub(epub)
    source = {
        "version": 1,
        "sourceSha256": file_sha256(epub),
        "transcriptCharacters": len(transcript),
        "chapters": chapters,
    }
    write_private(output / "transcript.txt", transcript)
    write_private(output / "source-map.json", json.dumps(source, ensure_ascii=False, separators=(",", ":")) + "\n")
    print(json.dumps({
        "chapters": len(chapters),
        "spokenChapters": sum(bool(value["tokenStarts"]) for value in chapters),
        "characters": len(transcript),
        "words": sum(len(value["tokenStarts"]) for value in chapters),
        "sourceSha256": source["sourceSha256"],
    }))


def file_sha256(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as source:
        while chunk := source.read(1024 * 1024):
            digest.update(chunk)
    return digest.hexdigest()


def character_rows(alignment: dict) -> list[dict]:
    rows = alignment.get("characters")
    if not isinstance(rows, list):
        raise ValueError("alignment response has no character list")
    result: list[dict] = []
    for row in rows:
        if not isinstance(row, dict):
            raise ValueError("invalid alignment character")
        text = row.get("text", row.get("character"))
        start = row.get("start", row.get("start_time"))
        end = row.get("end", row.get("end_time"))
        if not isinstance(text, str) or not isinstance(start, (int, float)) or not isinstance(end, (int, float)):
            raise ValueError("invalid alignment character timing")
        result.append({"text": text, "start": float(start), "end": float(end), "loss": row.get("loss")})
    return result


def word_losses(alignment: dict, transcript: str) -> list[float | None]:
    result: list[float | None] = [None] * len(transcript)
    offset = 0
    text_parts: list[str] = []
    for row in alignment.get("words", []):
        text = row.get("text")
        loss = row.get("loss")
        if not isinstance(text, str) or not isinstance(loss, (int, float)):
            raise ValueError("invalid alignment word loss")
        text_parts.append(text)
        end = offset + len(text)
        result[offset:end] = [float(loss)] * len(text)
        offset = end
    if "".join(text_parts) != transcript:
        raise ValueError("alignment word stream differs from transcript")
    return result


def token_time(characters: list[dict], losses: list[float | None], start: int, end: int) -> tuple[int, int, float | None]:
    selected = characters[start:end]
    spoken = [value for value in selected if value["end"] >= value["start"]]
    if not spoken:
        return 0, 0, None
    token_losses = [value for value in losses[start:end] if value is not None]
    return (
        round(min(value["start"] for value in spoken) * 1000),
        round(max(value["end"] for value in spoken) * 1000),
        sum(token_losses) / len(token_losses) if token_losses else None,
    )


def finalize(args: argparse.Namespace) -> None:
    source_map = json.loads(Path(args.source_map).read_text(encoding="utf-8"))
    alignment = json.loads(Path(args.alignment).read_text(encoding="utf-8"))
    transcript = Path(args.transcript).read_text(encoding="utf-8")
    characters = character_rows(alignment)
    aligned_text = "".join(value["text"] for value in characters)
    if aligned_text != transcript:
        raise ValueError(f"alignment character stream differs from transcript ({len(aligned_text)} != {len(transcript)})")
    character_losses = word_losses(alignment, transcript)
    audio = Path(args.audio).resolve(strict=True)
    chapters: list[dict] = []
    low_confidence = 0
    total_tokens = 0
    for chapter in source_map["chapters"]:
        starts: list[int] = []
        ends: list[int] = []
        token_losses: list[float | None] = []
        for local_start, local_end in zip(chapter["tokenStarts"], chapter["tokenEnds"]):
            start, end, loss = token_time(characters, character_losses, chapter["textStart"] + local_start, chapter["textStart"] + local_end)
            starts.append(start)
            ends.append(max(start, end))
            token_losses.append(loss)
            if loss is not None and loss > args.loss_warning:
                low_confidence += 1
        total_tokens += len(starts)
        chapters.append({
            "index": chapter["index"],
            "href": chapter["href"],
            "title": chapter["title"],
            "wordStartsMs": starts,
            "wordEndsMs": ends,
            "sentenceEnds": chapter["sentenceEnds"],
        })
    manifest = {
        "version": 1,
        "itemId": args.item_id,
        "sourceSha256": source_map["sourceSha256"],
        "title": args.title,
        "narrator": args.narrator,
        "provenance": {
            "kind": "imported",
            "sourceUrl": args.source_url,
            "alignmentProvider": "ElevenLabs Forced Alignment",
            "alignmentLoss": alignment.get("loss"),
        },
        "audio": {
            "file": audio.name,
            "mediaType": args.media_type,
            "size": audio.stat().st_size,
            "sha256": file_sha256(audio),
            "durationMs": args.duration_ms,
        },
        "chapters": chapters,
        "quality": {
            "wordCount": total_tokens,
            "lossWarningThreshold": args.loss_warning,
            "wordsAboveLossWarning": low_confidence,
        },
    }
    write_private(Path(args.output), json.dumps(manifest, ensure_ascii=False, separators=(",", ":")) + "\n")
    print(json.dumps({
        "chapters": len(chapters),
        "words": total_tokens,
        "alignmentLoss": alignment.get("loss"),
        "wordsAboveLossWarning": low_confidence,
        "audioSha256": manifest["audio"]["sha256"],
    }))


def merge(args: argparse.Namespace) -> None:
    """Join alignments of consecutive audio parts into one response.

    Each --part is ALIGNMENT_JSON:OFFSET_SECONDS. The parts' character streams
    concatenated in order must reproduce the transcript exactly, so the audio
    must be cut where the transcript is split, inside a pause.
    """
    transcript = Path(args.transcript).read_text(encoding="utf-8")
    characters: list[dict] = []
    words: list[dict] = []
    weighted_loss = 0.0
    previous_end = 0.0
    for spec in args.part:
        path, _, offset_text = spec.rpartition(":")
        if not path:
            raise ValueError(f"part needs ALIGNMENT_JSON:OFFSET_SECONDS, got {spec!r}")
        offset = float(offset_text)
        if offset < previous_end:
            raise ValueError(f"part {path} starts at {offset}s, before the previous part ended at {previous_end}s")
        part = json.loads(Path(path).read_text(encoding="utf-8"))
        rows = character_rows(part)
        expected = transcript[len(characters):len(characters) + len(rows)]
        if "".join(value["text"] for value in rows) != expected:
            raise ValueError(f"part {path} character stream differs from its transcript span")
        for row in rows:
            characters.append({"text": row["text"], "start": round(row["start"] + offset, 6), "end": round(row["end"] + offset, 6)})
        for row in part.get("words", []):
            words.append({**row, "start": round(float(row["start"]) + offset, 6), "end": round(float(row["end"]) + offset, 6)})
        weighted_loss += float(part.get("loss") or 0.0) * len(rows)
        previous_end = max((row["end"] for row in rows if row["end"] >= row["start"]), default=0.0) + offset
    if "".join(value["text"] for value in characters) != transcript:
        raise ValueError("merged character stream differs from transcript")
    if "".join(value["text"] for value in words) != transcript:
        raise ValueError("merged word stream differs from transcript")
    loss = weighted_loss / len(characters) if characters else None
    write_private(Path(args.output), json.dumps({"characters": characters, "words": words, "loss": loss}, ensure_ascii=False, separators=(",", ":")) + "\n")
    print(json.dumps({"parts": len(args.part), "characters": len(characters), "words": len(words), "alignmentLoss": loss, "lastEndSeconds": previous_end}))


def parser() -> argparse.ArgumentParser:
    result = argparse.ArgumentParser()
    commands = result.add_subparsers(dest="command", required=True)
    first = commands.add_parser("prepare")
    first.add_argument("--epub", required=True)
    first.add_argument("--output", required=True)
    first.set_defaults(run=prepare)
    middle = commands.add_parser("merge")
    middle.add_argument("--transcript", required=True)
    middle.add_argument("--output", required=True)
    middle.add_argument("--part", action="append", required=True, metavar="ALIGNMENT_JSON:OFFSET_SECONDS")
    middle.set_defaults(run=merge)
    last = commands.add_parser("finalize")
    last.add_argument("--source-map", required=True)
    last.add_argument("--transcript", required=True)
    last.add_argument("--alignment", required=True)
    last.add_argument("--audio", required=True)
    last.add_argument("--output", required=True)
    last.add_argument("--item-id", required=True)
    last.add_argument("--title", required=True)
    last.add_argument("--narrator", required=True)
    last.add_argument("--source-url", required=True)
    last.add_argument("--media-type", default="audio/mp4")
    last.add_argument("--duration-ms", type=int, required=True)
    last.add_argument("--loss-warning", type=float, default=1.0)
    last.set_defaults(run=finalize)
    return result


def main() -> None:
    args = parser().parse_args()
    args.run(args)


if __name__ == "__main__":
    main()
