#!/usr/bin/env bash
# Existing Chrome, isolated fixture and profile, no device or live data.
# Checks that album covers on /music/ load through the service worker.
set -euo pipefail
cd "$(dirname "$0")/.."
output=${1:?Usage: music-covers-browser.sh OUTPUT_DIRECTORY}
chrome=${CHROME_BINARY:-/Applications/Google Chrome.app/Contents/MacOS/Google Chrome}
[[ -x "$chrome" ]] || exit 2
mkdir -p "$output"
fixture=$(mktemp -d)
server_pid=''
cleanup(){ [[ -z "$server_pid" ]] || kill "$server_pid" 2>/dev/null || true; rm -rf "$fixture"; }
trap cleanup EXIT
CLOUDSHELF_MUSIC_COVER_FIXTURE_DIR="$fixture" go test ./internal/server -run '^TestMusicCoverBrowserFixture$' -count=1 -v > "$output/server.txt" 2>&1 &
server_pid=$!
for ((i=0;i<600;i++)); do [[ -f "$fixture/endpoint.json" ]] && break; sleep .1; done
[[ -f "$fixture/endpoint.json" ]] || { echo 'Music cover fixture did not start'; exit 1; }
url=$(python3 -c 'import json,sys;print(json.load(open(sys.argv[1]))["url"])' "$fixture/endpoint.json")
pin=$(python3 -c 'import json,sys;print(json.load(open(sys.argv[1]))["spki"])' "$fixture/endpoint.json")
node tools/tests/run-music-covers-browser.cjs "$chrome" "$fixture" "$url" "$pin" > "$output/driver.txt" 2>&1 || true
wait "$server_pid"
server_pid=''
cp "$fixture/cover-result.json" "$output/result.json"
python3 - "$output/result.json" <<'PY'
import json,sys
r=json.load(open(sys.argv[1]));assert r['ok'],r
print('Music covers passed:', '; '.join(r['checks']))
PY
