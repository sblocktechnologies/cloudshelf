#!/usr/bin/env python3
"""Repack an EPUB so its container is valid, without touching any book content.

Usage: repack-epub.py SOURCE.epub OUTPUT.epub

Writes `mimetype` first and uncompressed, as the OCF spec requires, then every other entry in
its original order with its bytes unchanged. Apple Books bookkeeping files (iTunesMetadata*.plist)
are dropped. Entry timestamps are fixed so repeated builds are byte-identical.
"""
import sys, zipfile

DROP = ("iTunesMetadata.plist", "iTunesMetadata-original.plist")
STAMP = (2014, 9, 16, 0, 0, 0)


def main():
    source, output = sys.argv[1], sys.argv[2]
    with zipfile.ZipFile(source) as src, zipfile.ZipFile(output, "x") as out:
        if src.read("mimetype") != b"application/epub+zip":
            raise SystemExit("unexpected mimetype")
        out.writestr(zipfile.ZipInfo("mimetype", STAMP), b"application/epub+zip", zipfile.ZIP_STORED)
        for info in src.infolist():
            if info.filename == "mimetype" or info.filename in DROP or info.is_dir():
                continue
            entry = zipfile.ZipInfo(info.filename, STAMP)
            entry.external_attr = 0o644 << 16
            out.writestr(entry, src.read(info), zipfile.ZIP_DEFLATED, compresslevel=9)


if __name__ == "__main__":
    main()
