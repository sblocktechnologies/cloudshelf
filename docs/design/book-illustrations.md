# Timed book illustrations

## Package contract

Illustrations are media-maintainer content. They do not change the EPUB or narration files.

A package is stored at `data/illustrations/{itemID}`. It contains `manifest.json` and package-local JPEG, PNG, or WebP files. Manifest version 1 binds the package to:

- the catalog item ID
- the source EPUB SHA-256
- the narration audio SHA-256
- the narration duration in milliseconds

Each image entry contains a stable ID, filename, media type, byte size, SHA-256, absolute audio time, narration chapter index, and useful alt text. Image times must be strictly increasing. The server rejects the complete package if an identity, path, size, media type, file, or time is invalid.

Use `tools/book-illustrations.py build` to create the manifest from a JSON scene list. Use `tools/book-illustrations.py verify` before installation. Install the complete verified directory while the server is stopped or through an atomic staging rename. Treat it as persistent media and include it in backup and restore planning.

## Reader behavior

The Android complete-book download stores the narration metadata and audio together with this optional manifest and every declared illustration. Downloads use authenticated resumable ranges and each file must match its declared length and SHA-256 before the revision-bound package becomes visible to the reader. The normal online path still fetches the optional manifest after the first EPUB page can render. In either path, the reader checks the book and audio identities again and shows explicit loading and retry states while reader features are resolved. A valid local package is selected before any network request, so downloaded narration and illustrations are available immediately and offline. If illustrations become available after an audio-only package was published, the reader exposes them immediately and atomically upgrades the local package without downloading the audio again. Once a valid illustration package is ready, its image action remains available in the reader header whether narration is playing or paused. The reader remembers illustration mode across process recreation, app switching, and foldable display changes. While illustration mode is open, a second unlabeled header bar shows progress through the current scene interval toward the next illustration. Illustration mode selects the last image whose time is not later than the current audio position. Before the first timed image, it shows the same interactive 3D book package as the CloudShelf detail view, including drag rotation across its cover, spine, and back. Timed images use `ContentScale.Fit` so the entire 1536 by 1024 frame retains its original aspect ratio; a dimmed blurred crop of the same image fills the surrounding canvas without distorting the foreground. A cropped EPUB transcript overlays its lower edge on a semitransparent background. It retains the reader typography and current-word highlight, and scrolls vertically when the active word approaches the edge of the visible lines. Scene alt text is only for image accessibility and is not used as the visible transcript. Coil remains the authenticated online cache and prefetch path; downloaded packages use app-private local image URIs instead.

The normal EPUB view remains alive under the illustration view. Exiting illustration mode returns to the synchronized page without reopening the book. A missing or invalid package does not affect narration or reading.

## HPMOR chapter 23 pilot

The pilot chapter is narration chapter index 2, `23. Belief in Belief`. It runs from 2,916,800 ms through 5,231,060 ms, or about 38.57 minutes, and contains 6,962 timed words.

Use 18 final scenes. This gives an average interval of about 2 minutes 9 seconds. Scene times should follow narrative beats instead of a fixed clock. Use 1536 by 1024 landscape images because they use an unfolded foldable display well and remain suitable for the cover display with `ContentScale.Fit`.

Keep one visual language for the chapter:

- cinematic painted realism
- warm candle and wood tones for Hogwarts interiors
- restrained magical light
- stable age, clothing, hair, and facial features for recurring characters
- no text, logos, frames, or modern objects
- composition that remains clear behind a bottom caption

Create one approved style and character reference before final scene work. Use Flare at low quality for disposable drafts. Use Sunburst at high quality for approved final scenes. Use no more than one reference image per final request unless a new budget is approved.

## Paid-generation budget

The planning estimate uses the direct OpenAI API rates available on 22 September 2026: $5 per million text-input tokens, $8 per million image-input tokens, and $30 per million image-output tokens. Flare and Sunburst have the same token rates. Actual request usage is authoritative.

Planned allowance:

| Work | Count | Setting | Estimated output cost |
| --- | ---: | --- | ---: |
| Style and scene drafts | 19 | Flare, 1536×1024, low | $0.09 |
| Approved finals | 18 | Sunburst, 1536×1024, high | $0.74 |
| Draft contingency | 10 | Flare, 1536×1024, low | $0.05 |
| Final retry contingency | 7 | Sunburst, 1536×1024, high | $0.29 |
| **Image output subtotal** | **54** |  | **$1.17** |

Allow about $0.14 for prompt input and $0.31 for one reused reference image on finals and final retries. The expected upper planning total is about **$1.62**. Use a firm **$2.00 paid API cap** for this pilot. Stop before the next request if recorded usage can exceed the cap. Any move to `xhigh`, `max`, 2K, 4K, multiple references, more than 18 final scenes, or more than seven final retries needs separate approval.

Generate no paid assets until the user approves this cap. After approval, first generate the low-quality style draft and review it. Do not generate all finals before the style and recurring-character treatment are accepted.

## Storage estimate

Keep final package images as quality-controlled WebP files. Eighteen 1536×1024 files should usually use about 10 to 25 MB in the server package and in a complete Android offline package. This space is in addition to the EPUB and narration audio, and the detail screen reports aggregate download progress. Keep at least 128 MiB free after the remaining package members are staged. Working PNGs and rejected drafts can use 40 to 100 MB in a private project work area. They are not production media and must not enter the package manifest. Retain only accepted source files that are needed for future edits.
