#!/usr/bin/env bash
# Local demo server for client development. Synthetic media only, no live data.
# Everything it builds or writes stays under .local/ios-dev in the repository.
# The token and admin password below are fixed dev values. Never reuse them.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
state="$root/.local/ios-dev"
bin="$state/bin/cloudshelf"
config="$state/config.json"
token_file="$state/token"
admin_file="$state/admin-password.txt"
pid_file="$state/server.pid"
log="$state/server.log"
media="$state/media"
bind=127.0.0.1:8791
url="http://$bind"
token=cloudshelf-ios-dev-token
admin_password=cloudshelf-ios-dev-admin

usage(){ echo 'Usage: ios-dev-server.sh setup|build|start|stop|status'; exit 2; }

build(){
  command -v go >/dev/null || { echo 'Go is required to build the server.'; exit 2; }
  mkdir -p "$state/bin" "$state/cache/go-build"
  (cd "$root" && GOCACHE="$state/cache/go-build" go build -o "$bin" ./cmd/cloudshelf)
}

# Prints the server PID when the PID file names a live process running our binary.
running_pid(){
  [[ -f "$pid_file" ]] || return 1
  local pid
  pid=$(<"$pid_file")
  [[ "$pid" =~ ^[0-9]+$ ]] || return 1
  [[ "$(ps -p "$pid" -o command= 2>/dev/null)" == "$bin "* ]] || return 1
  echo "$pid"
}

setup(){
  command -v python3 >/dev/null || { echo 'python3 is required.'; exit 2; }
  mkdir -p "$state/data" "$media"
  chmod 700 "$state"
  [[ -x "$bin" ]] || build
  (umask 077; printf '%s\n' "$token" > "$token_file"; printf '%s\n' "$admin_password" > "$admin_file")
  local ffmpeg ffprobe
  ffmpeg=$(command -v ffmpeg || true)
  ffprobe=$(command -v ffprobe || true)
  [[ -n "$ffmpeg" && -n "$ffprobe" ]] || { ffmpeg=''; ffprobe=''; }
  if [[ ! -f "$media/.complete" ]]; then
    python3 -I - "$media" "$root/android/app/src/androidTest/assets" "$ffmpeg" <<'PY'
import os, shutil, struct, subprocess, sys, zipfile, zlib
from pathlib import Path

media, fixtures, ffmpeg = Path(sys.argv[1]), Path(sys.argv[2]), sys.argv[3]

FONT = {c: bytes.fromhex(h) for c, h in {
    'A': '0e11111f111111', 'B': '1e11111e11111e', 'C': '0e11101010110e', 'D': '1e11111111111e',
    'E': '1f10101e10101f', 'F': '1f10101e101010', 'G': '0e11101711110f', 'H': '1111111f111111',
    'I': '0e04040404040e', 'J': '0702020202120c', 'K': '11121418141211', 'L': '1010101010101f',
    'M': '111b1515111111', 'N': '11191513111111', 'O': '0e11111111110e', 'P': '1e11111e101010',
    'Q': '0e11111115120d', 'R': '1e11111e141211', 'S': '0f10100e01011e', 'T': '1f040404040404',
    'U': '1111111111110e', 'V': '11111111110a04', 'W': '11111115151b11', 'X': '11110a040a1111',
    'Y': '11110a04040404', 'Z': '1f01020408101f', '0': '0e11131519110e', '1': '040c040404040e',
    '2': '0e11010204081f', '3': '1f02040201110e', '4': '02060a121f0202', '5': '1f101e0101110e',
    '6': '0608101e11110e', '7': '1f010204080808', '8': '0e11110e11110e', '9': '0e11110f01020c',
}.items()}


class Canvas:
    def __init__(self, width, height, color):
        self.width, self.height = width, height
        self.rows = [bytearray(bytes(color) * width) for _ in range(height)]

    def rect(self, x, y, w, h, color):
        x0, x1 = max(0, x), min(self.width, x + w)
        if x1 <= x0:
            return
        for row in self.rows[max(0, y):min(self.height, y + h)]:
            row[x0 * 3:x1 * 3] = bytes(color) * (x1 - x0)

    def text(self, x, y, value, scale, color):
        for char in value.upper():
            for r, bits in enumerate(FONT.get(char, b'')):
                for c in range(5):
                    if bits & (16 >> c):
                        self.rect(x + c * scale, y + r * scale, scale, scale, color)
            x += 6 * scale

    def centered(self, y, value, scale, color):
        self.text((self.width - (len(value) * 6 - 1) * scale) // 2, y, value, scale, color)

    def save(self, path):
        def chunk(kind, body):
            return struct.pack('>I', len(body)) + kind + body + struct.pack('>I', zlib.crc32(kind + body))
        raw = b''.join(b'\0' + bytes(row) for row in self.rows)
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(b'\x89PNG\r\n\x1a\n' + chunk(b'IHDR', struct.pack('>IIBBBBB', self.width, self.height, 8, 2, 0, 0, 0))
                         + chunk(b'IDAT', zlib.compress(raw, 9)) + chunk(b'IEND', b''))


def poster(path, width, height, color, lines, scale):
    canvas = Canvas(width, height, color)
    band = tuple(max(0, v - 60) for v in color)
    canvas.rect(0, 0, width, height // 12, band)
    canvas.rect(0, height - height // 12, width, height // 12, band)
    y = (height - len(lines) * 10 * scale) // 2
    for line in lines:
        canvas.centered(y, line, scale, (255, 255, 255))
        y += 10 * scale
    canvas.save(path)
    return path


def epub(path, title, author, series, number, chapters):
    path.parent.mkdir(parents=True, exist_ok=True)
    page = ('<?xml version="1.0" encoding="utf-8"?>\n<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops">'
            '<head><title>{0}</title></head><body>{1}</body></html>')
    items = ''.join(f'<item id="c{i}" href="c{i}.xhtml" media-type="application/xhtml+xml"/>' for i in range(len(chapters)))
    spine = ''.join(f'<itemref idref="c{i}"/>' for i in range(len(chapters)))
    opf = f'''<?xml version="1.0" encoding="utf-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="id">
<metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
<dc:identifier id="id">urn:uuid:00000000-0000-4000-8000-0000000d3e01</dc:identifier>
<dc:title>{title}</dc:title><dc:creator>{author}</dc:creator><dc:language>en</dc:language>
<dc:publisher>Demo Press</dc:publisher><dc:date>2024-01-01</dc:date><dc:subject>Demo</dc:subject>
<dc:description>A short synthetic book for testing readers.</dc:description>
<meta property="dcterms:modified">2024-01-01T00:00:00Z</meta>
<meta name="calibre:series" content="{series}"/><meta name="calibre:series_index" content="{number}"/>
</metadata>
<manifest><item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>
<item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>{items}</manifest>
<spine toc="ncx">{spine}</spine>
</package>'''
    nav = page.format('Contents', '<nav epub:type="toc"><h1>Contents</h1><ol>' + ''.join(
        f'<li><a href="c{i}.xhtml">{name}</a></li>' for i, (name, _) in enumerate(chapters)) + '</ol></nav>')
    ncx = ('<?xml version="1.0" encoding="utf-8"?>\n<ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1"><head>'
           '<meta name="dtb:uid" content="urn:uuid:00000000-0000-4000-8000-0000000d3e01"/></head>'
           f'<docTitle><text>{title}</text></docTitle><navMap>' + ''.join(
               f'<navPoint id="n{i}" playOrder="{i + 1}"><navLabel><text>{name}</text></navLabel><content src="c{i}.xhtml"/></navPoint>'
               for i, (name, _) in enumerate(chapters)) + '</navMap></ncx>')
    with zipfile.ZipFile(path, 'w') as archive:
        archive.writestr(zipfile.ZipInfo('mimetype'), 'application/epub+zip')
        deflated = lambda name, body: archive.writestr(name, body, zipfile.ZIP_DEFLATED)
        deflated('META-INF/container.xml', '<?xml version="1.0"?>\n<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">'
                 '<rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>')
        deflated('OEBPS/content.opf', opf)
        deflated('OEBPS/nav.xhtml', nav)
        deflated('OEBPS/toc.ncx', ncx)
        for i, (name, paragraphs) in enumerate(chapters):
            deflated(f'OEBPS/c{i}.xhtml', page.format(name, f'<h1>{name}</h1>' + ''.join(f'<p>{p}</p>' for p in paragraphs)))


def pdf(path, title, author, pages):
    path.parent.mkdir(parents=True, exist_ok=True)
    escape = lambda value: value.replace('\\', '\\\\').replace('(', '\\(').replace(')', '\\)')
    objects = [b'<< /Type /Catalog /Pages 2 0 R >>', b'', b'<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>',
               f'<< /Title ({escape(title)}) /Author ({escape(author)}) >>'.encode()]
    kids = []
    for lines in pages:
        text = 'BT /F1 14 Tf 72 720 Td 20 TL ' + ' '.join(f'({escape(line)}) Tj T*' for line in lines) + ' ET'
        objects.append(f'<< /Length {len(text)} >>\nstream\n{text}\nendstream'.encode())
        objects.append(f'<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Resources << /Font << /F1 3 0 R >> >> /Contents {len(objects)} 0 R >>'.encode())
        kids.append(f'{len(objects)} 0 R')
    objects[1] = f'<< /Type /Pages /Count {len(kids)} /Kids [{" ".join(kids)}] >>'.encode()
    body, offsets = b'%PDF-1.4\n', []
    for number, value in enumerate(objects, 1):
        offsets.append(len(body))
        body += f'{number} 0 obj\n'.encode() + value + b'\nendobj\n'
    xref = len(body)
    body += f'xref\n0 {len(objects) + 1}\n0000000000 65535 f \n'.encode() + b''.join(f'{o:010d} 00000 n \n'.encode() for o in offsets)
    body += f'trailer\n<< /Size {len(objects) + 1} /Root 1 0 R /Info 4 0 R >>\nstartxref\n{xref}\n%%EOF\n'.encode()
    path.write_bytes(body)


def cbz(path, series, number, color, page_count):
    path.parent.mkdir(parents=True, exist_ok=True)
    work = path.parent / '.pages'
    with zipfile.ZipFile(path, 'w', zipfile.ZIP_STORED) as archive:
        archive.writestr('ComicInfo.xml', f'<?xml version="1.0" encoding="utf-8"?>\n<ComicInfo><Title>{series} {number}</Title><Series>{series}</Series>'
                         f'<Number>{number}</Number><Publisher>Demo Press</Publisher><Year>2024</Year><PageCount>{page_count}</PageCount>'
                         '<Summary>Synthetic pages for testing comic readers.</Summary><Genre>Demo</Genre></ComicInfo>')
        for index in range(page_count):
            lines = [series.split()[0], series.split()[1], f'VOL {number}'] if index == 0 else [f'PAGE {index + 1}']
            shade = tuple(min(255, v + index * 12) for v in color)
            archive.write(poster(work / f'{index + 1:03d}.png', 800, 1200, shade, lines, 14), f'{index + 1:03d}.png')
    shutil.rmtree(work)


def id3(frames):
    body = b''.join(key.encode() + struct.pack('>IH', len(value) + 1, 0) + b'\0' + value.encode('latin-1') for key, value in frames.items())
    size = len(body)
    return b'ID3\x03\x00\x00' + bytes([(size >> 21) & 127, (size >> 14) & 127, (size >> 7) & 127, size & 127]) + body


def track(path, frequency, frames):
    path.parent.mkdir(parents=True, exist_ok=True)
    audio = b''
    if ffmpeg:
        raw = path.with_suffix('.tmp.mp3')
        made = subprocess.run([ffmpeg, '-nostdin', '-hide_banner', '-loglevel', 'error', '-y', '-f', 'lavfi', '-i',
                               f'sine=frequency={frequency}:sample_rate=44100:duration=20', '-ac', '2', '-c:a', 'libmp3lame', '-b:a', '64k', str(raw)])
        if made.returncode == 0:
            audio = raw.read_bytes()
        raw.unlink(missing_ok=True)
    if not audio:
        audio = (fixtures / 'audio/tone.mp3').read_bytes()
    if audio[:3] == b'ID3':
        size = audio[6] << 21 | audio[7] << 14 | audio[8] << 7 | audio[9]
        audio = audio[10 + size:]
    path.write_bytes(id3(frames) + audio)


def video(path, color, seconds):
    path.parent.mkdir(parents=True, exist_ok=True)
    return subprocess.run([ffmpeg, '-nostdin', '-hide_banner', '-loglevel', 'error', '-y', '-f', 'lavfi', '-i',
                           f'testsrc2=s=640x360:r=24:d={seconds}', '-f', 'lavfi', '-i', f'sine=frequency=330:sample_rate=48000:duration={seconds}',
                           '-vf', f'drawbox=x=0:y=0:w=640:h=24:color={color}:t=fill', '-c:v', 'libx264', '-profile:v', 'main', '-pix_fmt', 'yuv420p',
                           '-c:a', 'aac', '-b:a', '64k', '-movflags', '+faststart', str(path)]).returncode == 0


books = media / 'books'
epub(books / 'Mira Calder/The Lighthouse Log.epub', 'The Lighthouse Log', 'Mira Calder', 'Harbor Tales', 1, [
    (f'Chapter {n}', [f'This is paragraph {p} of chapter {n} in a synthetic book. '
                      'The keeper climbs the stairs at dusk, trims the lamp and writes the weather in the log. '
                      'Nothing here is from a real book, so the text repeats on purpose to fill a few screens.' for p in range(1, 13)])
    for n in range(1, 4)])
poster(books / 'Mira Calder/The Lighthouse Log.epub.cover.png', 600, 900, (28, 74, 110), ['THE', 'LIGHTHOUSE', 'LOG', '', 'MIRA CALDER'], 8)
poster(books / 'Mira Calder/The Lighthouse Log.epub.spine.png', 96, 900, (28, 74, 110), list('LIGHTHOUSE'), 6)
pdf(books / 'Owen Park/Field Notes on Tides.pdf', 'Field Notes on Tides', 'Owen Park', [
    [f'Field Notes on Tides, page {n}', ''] + [f'Line {line}: the tide table for this synthetic PDF repeats the same sentence.' for line in range(1, 25)]
    for n in range(1, 4)])
poster(books / 'Owen Park/Field Notes on Tides.pdf.cover.png', 600, 900, (36, 110, 84), ['FIELD NOTES', 'ON TIDES', '', 'OWEN PARK'], 8)

comics = media / 'comics'
cbz(comics / 'Paper Rockets/Paper Rockets 01.cbz', 'Paper Rockets', 1, (150, 52, 44), 5)
cbz(comics / 'Paper Rockets/Paper Rockets 02.cbz', 'Paper Rockets', 2, (60, 60, 140), 4)

music = media / 'music'
albums = [('Sine Waves', 2023, (120, 60, 130), [('Low Tide', 220), ('Middle Ground', 330), ('Concert Pitch', 440), ('High Wire', 660)]),
          ('Second Harmonics', 2024, (40, 100, 120), [('Octave', 880), ('Fifth', 495)])]
for album, year, color, tracks in albums:
    folder = music / 'The Test Tones' / album
    for number, (name, frequency) in enumerate(tracks, 1):
        track(folder / f'{number:02d} {name}.mp3', frequency, {'TIT2': name, 'TPE1': 'The Test Tones', 'TPE2': 'The Test Tones', 'TALB': album,
                                                              'TRCK': f'{number}/{len(tracks)}', 'TYER': str(year), 'TCON': 'Electronic'})
    poster(folder / 'cover.png', 600, 600, color, ['THE TEST TONES', ''] + album.upper().split(), 8)

videos = media / 'video'
show = videos / 'Sample Show (2024)'
episode = fixtures / 'playback/simple.mkv'
if episode.is_file():
    (show / 'Season 01').mkdir(parents=True, exist_ok=True)
    shutil.copyfile(episode, show / 'Season 01/Sample Show S01E01.mkv')
    if (fixtures / 'playback/sidecar.srt').is_file():
        shutil.copyfile(fixtures / 'playback/sidecar.srt', show / 'Season 01/Sample Show S01E01.fr.srt')
if ffmpeg:
    video(show / 'Season 01/Sample Show S01E02.mp4', 'blue', 15)
    # More episodes and a second season, for the player's queue and the next episode.
    video(show / 'Season 01/Sample Show S01E03.mp4', 'green', 15)
    video(show / 'Season 02/Sample Show S02E01.mp4', 'orange', 15)
    video(show / 'Season 02/Sample Show S02E02.mp4', 'purple', 15)
    if video(videos / 'Test Pattern (2024)/Test Pattern (2024).mp4', 'red', 20):
        poster(videos / 'Test Pattern (2024)/Test Pattern (2024).mp4.cover.png', 600, 900, (130, 40, 50), ['TEST', 'PATTERN', '', '2024'], 10)
if show.is_dir():
    poster(show / 'poster.png', 600, 900, (30, 90, 60), ['SAMPLE', 'SHOW', '', '2024'], 10)

# A placeholder file, not a playable game. It only makes the library list an item.
games = media / 'games/gba'
games.mkdir(parents=True, exist_ok=True)
(games / 'Demo Cartridge.gba').write_bytes(bytes(4096))
poster(games / 'media/boxFront/Demo Cartridge.png', 600, 600, (90, 80, 30), ['DEMO', 'CARTRIDGE'], 10)
(media / '.complete').write_text('')
PY
  fi
  [[ -f "$config" ]] || python3 -I - "$config" "$state" "$bind" "$token" "$admin_file" "$ffmpeg" "$ffprobe" <<'PY'
import json, os, sys
path, state, bind, token, admin, ffmpeg, ffprobe = sys.argv[1:]
config = {'bind': bind, 'database': f'{state}/data/catalog.db', 'token': token, 'adminPasswordFile': admin, 'scanIntervalMinutes': 5}
if ffmpeg:
    config.update(ffmpegPath=ffmpeg, ffprobePath=ffprobe, transcodeCache=f'{state}/data/cache/video')
kinds = [('books', 'Books', 'book'), ('comics', 'Comics', 'comic'), ('music', 'Music', 'music'), ('video', 'Video', 'anime'), ('games', 'Games', 'game')]
config['libraries'] = [{'id': i, 'name': n, 'type': t, 'path': f'{state}/media/{i}'} for i, n, t in kinds]
config['libraries'].append({'id': 'notebooks', 'name': 'Notebooks', 'type': 'notebook'})
with open(os.open(path, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600), 'w') as out:
    json.dump(config, out, indent=2)
    out.write('\n')
PY
}

# Notebooks have no folder. Make one through the admin API when none exists.
seed_notebook(){
  python3 -I - "$url" "$token" "$admin_password" <<'PY'
import http.cookiejar, json, math, sys, urllib.request
url, token, password = sys.argv[1:]
bearer = {'Authorization': f'Bearer {token}'}
opener = urllib.request.build_opener(urllib.request.HTTPCookieProcessor(http.cookiejar.CookieJar()))

def call(path, method='GET', body=None, headers=None):
    request = urllib.request.Request(url + path, method=method, data=None if body is None else json.dumps(body).encode(),
                                     headers={'Origin': url, 'Content-Type': 'application/json', **(headers or {})})
    with opener.open(request, timeout=10) as response:
        return json.load(response)['data'], response.headers

if call('/api/v1/libraries/notebooks/items', headers=bearer)[0]['items']:
    sys.exit(0)
csrf = {'X-CSRF-Token': call('/admin/api/login', 'POST', {'password': password})[0]['csrfToken']}
notebook, _ = call('/admin/api/notebooks', 'POST', {
    'libraryId': 'notebooks', 'title': 'Demo Notebook', 'description': 'A synthetic notebook with one drawn page.',
    'coverColor': '#2F5D8A', 'coverStyle': 'linen', 'bindingStyle': 'spiral', 'pageWidthMm': 148, 'pageHeightMm': 210,
    'paperStyle': 'ruled', 'lineSpacingMm': 7, 'initialPageCount': 3}, csrf)
call('/admin/api/logout', 'POST', {}, csrf)
page = f"/api/v1/notebooks/{notebook['id']}/pages/0"
_, headers = call(page, headers=bearer)
wave = [{'x': 20 + step * 2, 'y': 60 + 15 * math.sin(step / 4), 'pressure': 0.6} for step in range(55)]
call(page, 'PUT', {'strokes': [
    {'id': 'demo-wave', 'tool': 'pen', 'color': '#1A1A1A', 'width': 0.6, 'points': wave},
    {'id': 'demo-mark', 'tool': 'highlighter', 'color': '#FFD54A80', 'width': 5, 'points': [{'x': 20, 'y': 100}, {'x': 128, 'y': 100}]},
]}, {**bearer, 'If-Match': headers['ETag']})
PY
}

wait_for(){
  local tries=$1; shift
  for ((i=0;i<tries;i++)); do "$@" && return 0; sleep .2; done
  return 1
}
healthy(){ curl -fsS -o /dev/null --max-time 2 "$url/healthz" 2>/dev/null; }
scanned(){ [[ $(grep -c ' indexed [0-9]* ' "$log" 2>/dev/null || true) -ge 5 ]]; }
stopped(){ ! kill -0 "$1" 2>/dev/null; }

start(){
  local pid
  if pid=$(running_pid); then
    echo "Already running (PID $pid)."
  else
    setup
    if ! command -v ffmpeg >/dev/null || ! command -v ffprobe >/dev/null; then echo 'Note: no ffmpeg. MP4 demo videos and HLS are left out.'; fi
    if healthy || (command -v lsof >/dev/null && lsof -nP -iTCP:8791 -sTCP:LISTEN >/dev/null 2>&1); then
      echo "Port 8791 is in use by another process. Not starting."; exit 1
    fi
    nohup "$bin" -config "$config" > "$log" 2>&1 &
    pid=$!
    echo "$pid" > "$pid_file"
    if ! wait_for 100 healthy; then
      echo "The server did not answer. See $log"; kill "$pid" 2>/dev/null || true; rm -f "$pid_file"; exit 1
    fi
    wait_for 300 scanned || echo "The first scan is still running. See $log"
    seed_notebook
  fi
  echo "URL:        $url"
  echo "Token:      $token"
  echo "Token file: $token_file"
  echo "Admin page: $url/admin/ (password in $admin_file)"
  echo "Log:        $log"
}

stop(){
  local pid
  if ! pid=$(running_pid); then
    rm -f "$pid_file"
    echo 'Not running.'
    return 0
  fi
  kill "$pid"
  wait_for 150 stopped "$pid" || { echo "PID $pid did not stop. Check it by hand."; exit 1; }
  rm -f "$pid_file"
  echo "Stopped (PID $pid)."
}

status(){
  local pid
  if pid=$(running_pid); then
    echo "Running (PID $pid) at $url"
    healthy && echo 'Health check: ok' || echo 'Health check: no answer'
  else
    echo 'Not running.'
    return 1
  fi
}

case "${1:-}" in
  setup) setup ;;
  build) build ;;
  start) start ;;
  stop) stop ;;
  status) status ;;
  *) usage ;;
esac
