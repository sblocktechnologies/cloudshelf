#!/usr/bin/env bash
# Capture only on an explicitly named emulator. Never select a connected phone.
set -euo pipefail
serial=${1:?Usage: spine-review-emulator.sh emulator-N stage apk-directory output-directory}
stage=${2:?}
apks=${3:?}
output=${4:?}
[[ "$serial" =~ ^emulator-[0-9]+$ ]] || { echo 'An emulator serial is required.' >&2; exit 2; }
[[ "$stage" =~ ^[a-zA-Z0-9-]+$ ]] || exit 2
adb=${ANDROID_HOME:?}/platform-tools/adb
mkdir -p "$output"
size=$("$adb" -s "$serial" shell wm size | tr -d '\r' | awk '/Override/{print $3}')
density=$("$adb" -s "$serial" shell wm density | tr -d '\r' | awk '/Override/{print $3}')
restore() {
  "$adb" -s "$serial" shell wm size "${size:-reset}" >/dev/null
  "$adb" -s "$serial" shell wm density "${density:-reset}" >/dev/null
}
trap restore EXIT
"$adb" -s "$serial" install -r "$apks/debug/app-debug.apk" > "$output/install.log"
"$adb" -s "$serial" install -r "$apks/androidTest/debug/app-debug-androidTest.apk" >> "$output/install.log"
"$adb" -s "$serial" shell wm density 160
for viewport in folded:412x900 unfolded:840x900; do
  name=${viewport%:*}
  "$adb" -s "$serial" shell wm size "${viewport#*:}"
  "$adb" -s "$serial" shell am instrument -w -e class com.sblock.cloudshelf.ui.collection.SpineVisualReviewTest \
    -e stage "$stage-$name" com.sblock.cloudshelf.debug.test/androidx.test.runner.AndroidJUnitRunner > "$output/$name.log" 2>&1
  grep -q 'OK (3 tests)' "$output/$name.log" || { tail -40 "$output/$name.log"; exit 1; }
  "$adb" -s "$serial" pull "/sdcard/Android/data/com.sblock.cloudshelf.debug/files/spine-review/$stage-$name" "$output/" > /dev/null
done
