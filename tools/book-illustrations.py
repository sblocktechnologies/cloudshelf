#!/usr/bin/env python3
"""Build or verify a detached, timed CloudShelf book-illustration package."""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import re
import sys
import tempfile
from pathlib import Path

ID = re.compile(r"^[A-Za-z0-9][A-Za-z0-9_-]{0,63}$")
SHA256 = re.compile(r"^[a-f0-9]{64}$")
MEDIA_TYPES = {".jpg": "image/jpeg", ".jpeg": "image/jpeg", ".png": "image/png", ".webp": "image/webp"}
MAX_IMAGE_BYTES = 32 * 1024 * 1024


def fail(message: str) -> None:
    raise ValueError(message)


def digest(path: Path) -> str:
    value = hashlib.sha256()
    with path.open("rb") as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b""):
            value.update(block)
    return value.hexdigest()


def media_type(path: Path) -> str:
    value = MEDIA_TYPES.get(path.suffix.lower())
    if not value:
        fail(f"unsupported image extension: {path.name}")
    head = path.read_bytes()[:16]
    valid = (
        value == "image/jpeg" and head.startswith(b"\xff\xd8\xff")
        or value == "image/png" and head.startswith(b"\x89PNG\r\n\x1a\n")
        or value == "image/webp" and head.startswith(b"RIFF") and head[8:12] == b"WEBP"
    )
    if not valid:
        fail(f"image contents do not match extension: {path.name}")
    return value


def validate_identity(item_id: str, source_sha: str, audio_sha: str, duration_ms: int) -> None:
    if not ID.fullmatch(item_id):
        fail("invalid item id")
    if not SHA256.fullmatch(source_sha) or not SHA256.fullmatch(audio_sha):
        fail("book and audio SHA-256 values must be lowercase hexadecimal")
    if duration_ms <= 0:
        fail("audio duration must be positive")


def validate_manifest(value: dict, directory: Path, check_files: bool = True) -> None:
    validate_identity(value.get("itemId", ""), value.get("sourceSha256", ""), value.get("audioSha256", ""), value.get("audioDurationMs", 0))
    if value.get("version") != 1 or not isinstance(value.get("title"), str) or not value["title"]:
        fail("invalid package metadata")
    images = value.get("images")
    if not isinstance(images, list) or not images or len(images) > 10_000:
        fail("package must contain 1 through 10,000 images")
    seen_ids: set[str] = set()
    seen_files: set[str] = set()
    last_time = -1
    for image in images:
        image_id = image.get("id", "")
        filename = image.get("file", "")
        time_ms = image.get("timeMs")
        if not ID.fullmatch(image_id) or image_id in seen_ids:
            fail(f"invalid or duplicate image id: {image_id}")
        if not isinstance(filename, str) or Path(filename).name != filename or filename in seen_files:
            fail(f"invalid or duplicate image filename: {filename}")
        if not isinstance(time_ms, int) or time_ms <= last_time or time_ms < 0 or time_ms >= value["audioDurationMs"]:
            fail(f"image times must increase and remain within audio: {image_id}")
        if not isinstance(image.get("chapterIndex"), int) or image["chapterIndex"] < 0:
            fail(f"invalid chapter index: {image_id}")
        if not isinstance(image.get("alt"), str) or not image["alt"] or len(image["alt"]) > 2_000:
            fail(f"invalid alt text: {image_id}")
        if check_files:
            path = directory / filename
            if not path.is_file() or path.is_symlink():
                fail(f"missing regular image file: {filename}")
            size = path.stat().st_size
            if size <= 0 or size > MAX_IMAGE_BYTES or image.get("size") != size:
                fail(f"image size mismatch: {filename}")
            if image.get("mediaType") != media_type(path) or image.get("sha256") != digest(path):
                fail(f"image identity mismatch: {filename}")
        seen_ids.add(image_id)
        seen_files.add(filename)
        last_time = time_ms


def build(args: argparse.Namespace) -> None:
    directory = args.output_dir.resolve()
    directory.mkdir(parents=True, exist_ok=True, mode=0o700)
    scenes = json.loads(args.scenes.read_text(encoding="utf-8"))
    if not isinstance(scenes, list):
        fail("scene file must contain a JSON array")
    validate_identity(args.item_id, args.source_sha256, args.audio_sha256, args.audio_duration_ms)
    images = []
    for scene in scenes:
        filename = scene.get("file", "")
        path = directory / filename
        if Path(filename).name != filename or not path.is_file() or path.is_symlink():
            fail(f"scene image must be a regular package-local file: {filename}")
        size = path.stat().st_size
        if size <= 0 or size > MAX_IMAGE_BYTES:
            fail(f"scene image has invalid size: {filename}")
        images.append({
            "id": scene.get("id", Path(filename).stem),
            "file": filename,
            "mediaType": media_type(path),
            "size": size,
            "sha256": digest(path),
            "timeMs": scene.get("timeMs"),
            "chapterIndex": scene.get("chapterIndex"),
            "alt": scene.get("alt"),
        })
    manifest = {
        "version": 1,
        "itemId": args.item_id,
        "sourceSha256": args.source_sha256,
        "audioSha256": args.audio_sha256,
        "audioDurationMs": args.audio_duration_ms,
        "title": args.title,
        "images": images,
    }
    validate_manifest(manifest, directory)
    encoded = (json.dumps(manifest, ensure_ascii=False, indent=2) + "\n").encode()
    descriptor, temporary = tempfile.mkstemp(prefix="manifest.", suffix=".tmp", dir=directory)
    try:
        with os.fdopen(descriptor, "wb") as stream:
            stream.write(encoded)
            stream.flush()
            os.fsync(stream.fileno())
        os.chmod(temporary, 0o600)
        os.replace(temporary, directory / "manifest.json")
    finally:
        if os.path.exists(temporary):
            os.unlink(temporary)
    print(f"wrote {directory / 'manifest.json'} with {len(images)} timed images")


def verify(args: argparse.Namespace) -> None:
    directory = args.package_dir.resolve()
    manifest = json.loads((directory / "manifest.json").read_text(encoding="utf-8"))
    validate_manifest(manifest, directory)
    print(f"ok: {len(manifest['images'])} timed images for {manifest['itemId']}")


def parser() -> argparse.ArgumentParser:
    value = argparse.ArgumentParser(description=__doc__)
    commands = value.add_subparsers(dest="command", required=True)
    create = commands.add_parser("build", help="create manifest.json from a scene list and package-local images")
    create.add_argument("--item-id", required=True)
    create.add_argument("--source-sha256", required=True)
    create.add_argument("--audio-sha256", required=True)
    create.add_argument("--audio-duration-ms", required=True, type=int)
    create.add_argument("--title", required=True)
    create.add_argument("--scenes", required=True, type=Path)
    create.add_argument("--output-dir", required=True, type=Path)
    create.set_defaults(function=build)
    check = commands.add_parser("verify", help="verify an existing package")
    check.add_argument("package_dir", type=Path)
    check.set_defaults(function=verify)
    return value


def main() -> int:
    try:
        args = parser().parse_args()
        args.function(args)
        return 0
    except (OSError, ValueError, json.JSONDecodeError) as error:
        print(f"error: {error}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
