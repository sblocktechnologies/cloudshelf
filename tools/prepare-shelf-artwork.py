#!/usr/bin/env python3
"""Create a small JPEG sidecar. Never replace a source image or an existing output.

macOS only. Uses the installed sips tool, with no extra image library or cache.
The caller must review and publish the result, then scan only the affected library.
"""
import argparse
import os
from pathlib import Path
import subprocess
import tempfile


def prepare(source: Path, output: Path, max_dimension: int = 1024) -> int:
    if not source.is_file():
        raise ValueError("Source must be an existing image")
    if output.suffix.lower() not in (".jpg", ".jpeg"):
        raise ValueError("Output must be a JPEG")
    if output.exists() or output.is_symlink():
        raise ValueError("Output already exists; keep the original")
    if not 128 <= max_dimension <= 2048:
        raise ValueError("Maximum dimension must be between 128 and 2048")
    with tempfile.TemporaryDirectory(prefix="shelf-art-", dir=output.parent) as directory:
        staged = Path(directory) / "cover.jpg"
        subprocess.run(["/usr/bin/sips", "-s", "format", "jpeg", "-s", "formatOptions", "85",
                        "-Z", str(max_dimension), str(source), "--out", str(staged)],
                       check=True, capture_output=True)
        size = staged.stat().st_size
        if size > 512 * 1024:
            raise ValueError("Output exceeds the 512 KiB artwork budget")
        os.chmod(staged, 0o600)
        # Same filesystem, atomic, and fails if another writer created the destination.
        os.link(staged, output)
        return size


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=Path)
    parser.add_argument("output", type=Path)
    parser.add_argument("--max-dimension", type=int, default=1024)
    args = parser.parse_args()
    print(f"Prepared {prepare(args.source, args.output, args.max_dimension)} bytes: {args.output}")
