#!/bin/zsh
# Runs the download integration tests against a throwaway local CloudShelf server: a download
# stopped part way resumes with HTTP Range, and a file changed on the server makes the copy stale.
# The server gets its own data folder under .local/ios-data-test, listens on loopback only and is
# stopped afterwards. No other server is touched.
set -euo pipefail

repo=${0:A:h:h:h}
derived=${CLOUDSHELF_DERIVED_DATA:-"$repo/.local/build-data"}
port=${CLOUDSHELF_DL_TEST_PORT:-8793}
work="$repo/.local/ios-data-test/download-it"
rm -rf "$work"
mkdir -p "$work/media/games/gba" "$work/client"
chmod 700 "$work"
server_pid=""
stop_server() { [[ -n "$server_pid" ]] && kill "$server_pid" 2>/dev/null && wait "$server_pid" 2>/dev/null || true; server_pid=""; }
cleanup() { stop_server; rm -rf "$work"; }
trap cleanup EXIT INT TERM

token=$(openssl rand -hex 24)
cat > "$work/config.json" <<JSON
{
  "bind": "127.0.0.1:$port",
  "database": "$work/catalog.db",
  "token": "$token",
  "libraries": [{"id": "games", "name": "Games", "type": "game", "path": "$work/media/games"}]
}
JSON
chmod 600 "$work/config.json"
(cd "$repo" && go build -o "$work/cloudshelf" ./cmd/cloudshelf)

start_server() {
  "$work/cloudshelf" -config "$work/config.json" >> "$work/server.log" 2>&1 &
  server_pid=$!
  for _ in {1..50}; do curl -s -o /dev/null "http://127.0.0.1:$port/healthz" && return; sleep 0.2; done
  cat "$work/server.log"; exit 1
}

run_phase() {
  cd "$repo/macos"
  TEST_RUNNER_CLOUDSHELF_DL_TEST_URL="http://127.0.0.1:$port" TEST_RUNNER_CLOUDSHELF_DL_TEST_TOKEN="$token" \
  TEST_RUNNER_CLOUDSHELF_DL_TEST_ROOT="$work/client" TEST_RUNNER_CLOUDSHELF_DL_TEST_PHASE="$1" \
    xcodebuild -project CloudShelf.xcodeproj -scheme CloudShelf -derivedDataPath "$derived" \
    -only-testing:CloudShelfTests/DownloadIntegrationTests test 2>&1 | grep -E "^(✔|✘) |error:" || true
}

# Large enough that a loopback transfer can be stopped part way.
head -c $((320 * 1024 * 1024)) /dev/urandom > "$work/media/games/gba/Big Game.gba"
start_server
run_phase 1

# The same item, other bytes: the server rescans when it starts.
stop_server
head -c $((2 * 1024 * 1024)) /dev/urandom | dd of="$work/media/games/gba/Big Game.gba" conv=notrunc 2>/dev/null
start_server
run_phase 2
