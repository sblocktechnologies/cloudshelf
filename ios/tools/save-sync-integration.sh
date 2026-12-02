#!/bin/zsh
# Runs the iOS game save round trip in a simulator against a throwaway local CloudShelf server.
# The server gets its own temporary database, save store, token and self-signed certificate,
# listens on loopback only, and is stopped and deleted afterwards. No other server is touched.
#
# usage: ios/tools/save-sync-integration.sh <simulator-udid> [derived-data-path]
# CLOUDSHELF_SYNC_TEST_PORT picks the port; otherwise a free one is used. TMPDIR picks where the data goes.
set -euo pipefail

repo=${0:A:h:h:h}
device=${1:?simulator udid}
derived=${2:-"$repo/macos/build"}
work=$(mktemp -d "${TMPDIR:-/tmp}/cloudshelf-ios-sync-it.XXXXXX")
chmod 700 "$work"
server_pid=""
cleanup() {
  [[ -n "$server_pid" ]] && kill "$server_pid" 2>/dev/null && wait "$server_pid" 2>/dev/null || true
  rm -rf "$work"
}
trap cleanup EXIT INT TERM

mkdir -m 700 "$work/tls"
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -days 1 \
  -subj /CN=127.0.0.1 -addext subjectAltName=IP:127.0.0.1 \
  -keyout "$work/tls/key.pem" -out "$work/tls/cert.pem" 2>/dev/null
chmod 600 "$work/tls/key.pem" "$work/tls/cert.pem"

port=${CLOUDSHELF_SYNC_TEST_PORT:-}
[[ -n "$port" ]] || port=$(python3 -I -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])')
token=$(openssl rand -hex 24)
cat > "$work/config.json" <<JSON
{
  "bind": "127.0.0.1:$port",
  "database": "$work/catalog.db",
  "token": "$token",
  "libraries": [],
  "saveSync": {"directory": "$work/saves"},
  "tls": {"certificateFile": "$work/tls/cert.pem", "privateKeyFile": "$work/tls/key.pem"}
}
JSON
chmod 600 "$work/config.json"

(cd "$repo" && go build -o "$work/cloudshelf" ./cmd/cloudshelf)
"$work/cloudshelf" -config "$work/config.json" > "$work/server.log" 2>&1 &
server_pid=$!
for _ in {1..50}; do
  curl -sk -o /dev/null "https://127.0.0.1:$port/healthz" && break
  sleep 0.2
done
curl -sk -o /dev/null "https://127.0.0.1:$port/healthz" || { cat "$work/server.log"; exit 1; }

cd "$repo/macos"
TEST_RUNNER_CLOUDSHELF_SYNC_TEST_URL="https://127.0.0.1:$port" \
TEST_RUNNER_CLOUDSHELF_SYNC_TEST_TOKEN="$token" \
  xcodebuild -project CloudShelf.xcodeproj -scheme CloudShelfiOS -derivedDataPath "$derived" \
  -destination "platform=iOS Simulator,id=$device" \
  -only-testing:CloudShelfiOSTests/GameSaveRoundTripIntegrationTests test
