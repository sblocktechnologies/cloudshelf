#!/bin/zsh
# Runs the cross-area UI tests (ios/CloudShelfUITests/Integration) against a second local server
# that the tests may stop and start, so they can use the app with its server unreachable.
#
# The second server is a copy of the demo server's data (tools/ios-dev-server.sh must have been set
# up once) with the same media folders, its own port and its own token. It listens on loopback
# only and is stopped and deleted afterwards. The demo server itself is never touched.
#
# usage: ios/tools/integration-tests.sh <simulator-udid> [derived-data-path] [screenshot-folder] [test-class]
set -u
repo=${0:A:h:h:h}
device=${1:?simulator udid}
derived=${2:-"$repo/macos/build"}
shots=${3:-}
only=${4:-}
dev="$repo/.local/ios-dev"
work="$repo/.local/ios-integration/$device"
steps=$(mktemp -d "${TMPDIR:-/tmp}/cloudshelf-integration-steps.XXXXXX")

[[ -f "$dev/config.json" && -x "$dev/bin/cloudshelf" ]] || { echo "Run tools/ios-dev-server.sh setup first."; exit 2; }

# The PID is in a file because the loop that serves the tests runs in a subshell.
stop_server() {
  local pid
  pid=$(cat "$work/server.pid" 2>/dev/null) || return 0
  kill "$pid" 2>/dev/null
  for _ in {1..50}; do kill -0 "$pid" 2>/dev/null || break; sleep 0.1; done
  rm -f "$work/server.pid"
}
cleanup() { stop_server; rm -rf "$steps" "$work"; }
trap cleanup EXIT INT TERM

rm -rf "$work"
mkdir -p "$work/data"
chmod 700 "$work"
port=$(python3 -I -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])')
token=$(openssl rand -hex 24)
(umask 077; printf '%s\n' "$token" > "$work/token"; openssl rand -hex 12 > "$work/admin-password.txt")

# The catalog, with its notebook and its ink, and the folders the server keeps beside it.
sqlite3 "$dev/data/catalog.db" ".backup '$work/data/catalog.db'" || exit 1
for folder in illustrations narrations pdf-documents text-layers; do
  [[ -d "$dev/data/$folder" ]] && cp -R "$dev/data/$folder" "$work/data/$folder"
done
python3 -I - "$dev/config.json" "$work" "$port" "$token" <<'PY' || exit 1
import json, sys
source, work, port, token = sys.argv[1:]
config = json.load(open(source))
config.update(bind=f"127.0.0.1:{port}", database=f"{work}/data/catalog.db", token=token,
              adminPasswordFile=f"{work}/admin-password.txt")
if config.get("transcodeCache"):
    config["transcodeCache"] = f"{work}/data/cache/video"
json.dump(config, open(f"{work}/config.json", "w"), indent=2)
PY
chmod 600 "$work/config.json"

healthy() { curl -fsS -o /dev/null --max-time 2 "http://127.0.0.1:$port/healthz" 2>/dev/null; }
start_server() {
  "$dev/bin/cloudshelf" -config "$work/config.json" >> "$work/server.log" 2>&1 &
  echo $! > "$work/server.pid"
  for _ in {1..100}; do healthy && return 0; sleep 0.2; done
  echo "The second server did not answer. See $work/server.log"; return 1
}
start_server || exit 1

# The tests write a file named after what they want and wait for `<name>.done`.
(
  while [[ -d "$steps" ]]; do
    for f in "$steps"/*(N.); do
      n=${f:t}
      [[ $n == *.done ]] && continue
      [[ -e "$f.done" ]] && continue
      case ${n#*.} in
        server-stop) stop_server; echo "stopped the second server";;
        server-start) start_server; echo "started the second server";;
        hello) ;;
      esac
      touch "$f.done"
    done
    sleep 0.3
  done
) &

cd "$repo/macos"
TEST_RUNNER_CLOUDSHELF_UITEST_SERVER="http://127.0.0.1:$port" TEST_RUNNER_CLOUDSHELF_UITEST_TOKEN="$token" \
TEST_RUNNER_INTEGRATION_STEPS="$steps" TEST_RUNNER_INTEGRATION_SHOTS="$shots" \
  xcodebuild -project CloudShelf.xcodeproj -scheme CloudShelfiOS -parallel-testing-enabled NO \
  -test-timeouts-enabled YES -default-test-execution-time-allowance 1800 -maximum-test-execution-time-allowance 1800 \
  -destination "platform=iOS Simulator,id=$device" -derivedDataPath "$derived" test \
  "-only-testing:CloudShelfiOSUITests${only:+/$only}" 2>&1 \
  | grep -E --line-buffered "error:|^Test Case|TEST (SUCC|FAIL)|BUILD FAILED|^stopped |^started "
result=${pipestatus[1]}
exit $result
