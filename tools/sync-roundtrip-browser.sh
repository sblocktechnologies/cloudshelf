#!/usr/bin/env bash
# Reuses Chrome with a temporary test profile and trusts only the fixture's SPKI.
# No user Chrome profile, phone, live server, or real save is used.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"
output=${1:?Usage: sync-roundtrip-browser.sh output-directory}
chrome=${CHROME_BINARY:-/Applications/Google Chrome.app/Contents/MacOS/Google Chrome}
[[ -x "$chrome" ]] || { echo 'Existing Chrome is required.'; exit 2; }
mkdir -p "$output"
fixture=$(mktemp -d)
server_pid=''
cleanup(){ [[ -z "$server_pid" ]] || kill "$server_pid" 2>/dev/null || true; rm -rf "$fixture"; }
trap cleanup EXIT
CLOUDSHELF_SYNC_BROWSER_FIXTURE_DIR="$fixture" go test ./internal/server -run '^TestSyncBrowserRoundTripFixture$' -count=1 -v > "$output/browser-server.txt" 2>&1 &
server_pid=$!
for ((i=0;i<200;i++)); do [[ -f "$fixture/endpoint.json" ]] && break; sleep .1; done
[[ -f "$fixture/endpoint.json" ]] || { echo 'Browser fixture did not start.'; exit 1; }
url=$(python3 -c 'import json,sys;print(json.load(open(sys.argv[1]))["url"])' "$fixture/endpoint.json")
pin=$(python3 -c 'import json,sys;print(json.load(open(sys.argv[1]))["spki"])' "$fixture/endpoint.json")
node tools/tests/run-progress-browser.cjs "$chrome" "$fixture" "$url" "$pin" "$output" > "$output/browser-driver.txt" 2>&1
wait "$server_pid"
server_pid=''
cp "$fixture/browser-result.json" "$output/browser-result.json"
python3 - "$output/browser-result.json" <<'PY'
import json,sys
result=json.load(open(sys.argv[1]));assert result['ok'],result
print('Browser checks passed:', '; '.join(result['checks']))
PY
grep -q 'Verified browser TLS, IndexedDB restart' "$output/browser-server.txt"
