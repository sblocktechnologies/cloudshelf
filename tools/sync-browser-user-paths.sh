#!/usr/bin/env bash
# Existing Chrome and FFmpeg, isolated fixture/profile, no device or live data.
set -euo pipefail
cd "$(dirname "$0")/.."
output=${1:?Usage: sync-browser-user-paths.sh OUTPUT_DIRECTORY}
chrome=${CHROME_BINARY:-/Applications/Google Chrome.app/Contents/MacOS/Google Chrome}
[[ -x "$chrome" && -x /opt/homebrew/bin/ffmpeg ]] || exit 2
mkdir -p "$output"
fixture=$(mktemp -d)
server_pid=''
cleanup(){ [[ -z "$server_pid" ]] || kill "$server_pid" 2>/dev/null || true; rm -rf "$fixture"; }
trap cleanup EXIT
mkdir -p "$fixture/video/Fixture Show"
/opt/homebrew/bin/ffmpeg -hide_banner -loglevel error -i android/app/src/androidTest/assets/playback/simple.mkv -map 0:v:0 -map 0:a:0 -c copy -movflags +faststart "$fixture/video/Fixture Show/S01E01.mp4"
CLOUDSHELF_SYNC_UI_FIXTURE_DIR="$fixture" go test ./internal/server -run '^TestSyncBrowserUserPathsFixture$' -count=1 -v > "$output/server.txt" 2>&1 &
server_pid=$!
for ((i=0;i<300;i++)); do [[ -f "$fixture/endpoint.json" ]] && break; sleep .1; done
[[ -f "$fixture/endpoint.json" ]] || { echo 'UI fixture did not start'; exit 1; }
url=$(python3 -c 'import json,sys;print(json.load(open(sys.argv[1]))["url"])' "$fixture/endpoint.json")
pin=$(python3 -c 'import json,sys;print(json.load(open(sys.argv[1]))["spki"])' "$fixture/endpoint.json")
node tools/tests/run-browser-user-paths.cjs "$chrome" "$fixture" "$url" "$pin" "$output" > "$output/driver.txt" 2>&1
wait "$server_pid"
server_pid=''
cp "$fixture/ui-result.json" "$output/result.json"
python3 - "$output/result.json" <<'PY'
import json,sys
r=json.load(open(sys.argv[1]));assert r['ok'],r
print('Real product browser paths passed:', '; '.join(r['checks']))
PY
