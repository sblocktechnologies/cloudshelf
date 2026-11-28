# Manga text layers

Tap a speech bubble in the comic reader and get the text with furigana and word glosses. The text never
changes the CBZ. It is a detached, per-revision sidecar generated on the server and served by the API.

## Layer contract

A layer is `data/text-layers/{documentSha256}.json`, keyed by the comic file's SHA-256 so renames and
re-imports keep it and a changed file loses it. Version 1 holds:

- `version`, `documentSha256`, `source`, `generatedAt`, `generator` (OCR engine, upscale factors, tokenizer, dictionaries)
- `pageCount` and `pages[]` in the same order as the page manifest (sorted archive entry names)
- per page: `index`, `width`, `height` in original page pixels, and `boxes[]`
- per box: a stable `id` (hash of page index and bounds), `bbox` as `[left, top, right, bottom]`, `vertical`, the OCR `text`, and `tokens[]`
- per token: `surface`, `reading` (hiragana), `base`, `pos`, `unknown`, `ruby[]` segments with `rt` only over kanji, and `gloss` (`headword`, `reading`, `glosses[]`, `lexicon`) or null

`GET /api/v1/items/{itemID}/text-layer` serves the validated file with an ETag and honours `If-None-Match`.
The server rejects a layer whose SHA-256, version, page count, page order, box bounds, or empty token lists
are wrong, and answers 404 for comics without a layer. Only `comic` items can have one.

## Generation

`tools/manga-text-layer.py build CBZ... --out data/text-layers --dict-dir DICT` runs from the OCR
virtualenv at `~/CloudShelf-dev/tools/ocr-venv` (Python 3.11 with
mokuro, manga-ocr, torch, fugashi, unidic-lite). Model weights live in
`~/.cache/huggingface`. Per comic it:

1. Extracts the pages and runs mokuro three times: on the originals and on 2x and 3x Lanczos upscales. The
   2011 pixiv pages are 532 px wide, which starves the text detector; upscaling fixed most katakana misreads.
2. Merges the passes with `textlayer.ensemble`: boxes are matched by overlap, the reading with the fewest
   tokens unknown to the dictionaries wins, ties go to the text most passes agree on and then to the larger
   scale, boxes only one pass found are added, and an unknown katakana word inside a sentence that is one
   edit from a series term is corrected. Single-word boxes are never corrected because they are cries.
3. Tokenizes with MeCab (UniDic lite) in `textlayer.analyze`, aligns furigana to the kanji core only, and
   glosses from JMdict plus a series lexicon.

`DICT` holds `JMdict_e.gz` with its cached index and `pokemon-lexicon.json`, built from the PokeAPI name
tables (species, moves, places, items, abilities, types) plus hand-added series names. JMdict is EDRDG
content under its licence; the attribution is in `android/app/src/main/assets/licenses`. `--review DIR`
writes an HTML QA page per comic with numbered boxes beside the furigana text and glosses.

On 王者の祭典 第1話 the pipeline found 198 boxes on 26 pages and glossed 606 of 616 content tokens. The ten
unknowns were Pikachu cries and a hand-lettered title card. Misreads that happen to be real words, about
six boxes in that episode, survive; a context-aware correction pass is planned together with sentence
translations, which need a language model and an API key the server does not have yet.

## Reader behavior

The reader loads the cached layer from `files/comics/text-layers/{sha}.json` as soon as the document opens
and refreshes it with a conditional request in the background; a 404 removes the cache. Nothing about
loading blocks or changes page rendering.

A tap is mapped through the page's fitted rectangle, and through the reader's centre zoom and pan, to page
fractions and hit-tested against the page's boxes, smallest box first with a small finger margin. A hit
outlines the box and opens the lookup card next to it: on the roomier side when the screen is wide enough,
otherwise below or above, always on screen, and it follows the box while the page scrolls. The card is not
modal. Tapping another bubble moves the card there, a miss closes it without turning the page, and a page
turn by swipe or button closes it. The card shows the line horizontally with furigana over kanji, unknown
tokens underlined, lexicon terms tinted, and the gloss of one word: the first dictionary word to start,
then whichever word is tapped in the line. "All words" lists every gloss. Chevrons step through the page's
boxes in manga reading order, which the client derives from the boxes' positions (columns right to left by
horizontal overlap, top to bottom within a column) so existing layers need no regeneration. The reading
settings sheet has an "Outline text boxes" toggle, kept as a preference, that outlines every box on the
page. Vertical and zoomed reading, progress, and sync are unaffected.

Planned next: a correction flow that sends an edited box text to the server and re-analyses it, the line
rendered vertically like the panel, sentence translations revealed on tap, and saving words to SpacedReps.
