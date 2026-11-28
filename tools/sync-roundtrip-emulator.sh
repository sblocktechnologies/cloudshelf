#!/usr/bin/env bash
# Only an existing, reserved emulator. Never installs or connects to a phone.
set -euo pipefail
serial=${1:?Usage: sync-roundtrip-emulator.sh emulator-N output-directory}
output=${2:?}
[[ "$serial" =~ ^emulator-[0-9]+$ ]] || exit 2
root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"
# The old entry point also participates in the same project-AVD lease.
if [[ -z ${CLOUDSHELF_EMULATOR_LOCK_FD:-} ]]; then
  exec python3 tools/emulator-tests.py "$serial" --roundtrip "$output"
fi
python3 tools/emulator-tests.py "$serial" --check-lease
adb=${ANDROID_HOME:?}/platform-tools/adb
[[ $("$adb" -s "$serial" shell getprop ro.kernel.qemu | tr -d '\r') == 1 ]] || exit 2
mkdir -p "$output"
fixture=$(mktemp -d)
server_pid=''
port=''
cleanup() {
  if [[ -n "$port" ]]; then "$adb" -s "$serial" reverse --remove "tcp:$port" >/dev/null 2>&1 || true; fi
  if [[ -n "$server_pid" ]]; then kill "$server_pid" 2>/dev/null || true; fi
  rm -rf "$fixture"
}
trap cleanup EXIT
CLOUDSHELF_SYNC_FIXTURE_DIR="$fixture" go test ./internal/server -run '^TestSyncAndroidRoundTripFixture$' -count=1 -v > "$output/real-server-roundtrip.txt" 2>&1 &
server_pid=$!
for ((i=0;i<200;i++)); do [[ -f "$fixture/endpoint.json" ]] && break; sleep .1; done
[[ -f "$fixture/endpoint.json" ]] || { echo 'Fixture did not start'; exit 1; }
port=$(python3 - "$fixture/endpoint.json" <<'PY'
import json,sys,urllib.parse
print(urllib.parse.urlparse(json.load(open(sys.argv[1]))['url']).port)
PY
)
"$adb" -s "$serial" reverse "tcp:$port" "tcp:$port"
"$adb" -s "$serial" install -r android/app/build/outputs/apk/debug/app-debug.apk > "$output/emulator-install.txt"
"$adb" -s "$serial" install -r android/app/build/outputs/apk/androidTest/debug/app-debug-androidTest.apk >> "$output/emulator-install.txt"
"$adb" -s "$serial" shell mkdir -p /sdcard/Android/data/com.sblock.cloudshelf.debug/files
"$adb" -s "$serial" push "$fixture/server.der" /sdcard/Android/data/com.sblock.cloudshelf.debug/files/sync-fixture-server.der > "$output/fixture-cert-copy.txt"
"$adb" -s "$serial" shell am instrument -w -e syncPort "$port" -e class com.sblock.cloudshelf.feature.sync.SyncServerRoundTripTest com.sblock.cloudshelf.debug.test/androidx.test.runner.AndroidJUnitRunner > "$output/android-real-roundtrip.txt" 2>&1
# Let the server independently inspect committed effects, including both heads.
touch "$fixture/done"
wait "$server_pid"
server_pid=''
grep -q 'OK (1 test)' "$output/android-real-roundtrip.txt"
grep -q 'Verified actual TLS Android/server round trip: 21 immutable records, 15 blobs, 1 preserved conflict' "$output/real-server-roundtrip.txt"
echo 'Android/Go TLS round trip and server-side effect checks passed.'
