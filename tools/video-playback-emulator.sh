#!/usr/bin/env bash
# Run only on an existing emulator. This script never installs on a phone.
set -euo pipefail
serial=${1:?Usage: video-playback-emulator.sh emulator-N output-directory}
output=${2:?}
[[ "$serial" =~ ^emulator-[0-9]+$ ]] || { echo 'An emulator serial is required.' >&2; exit 2; }
root=$(cd "$(dirname "$0")/.." && pwd)
adb=${ANDROID_HOME:?}/platform-tools/adb
free_kb=$(df -k "$root" | awk 'NR==2 {print $4}')
((free_kb >= 6 * 1024 * 1024)) || { echo 'Allow 1 GiB for checks and retain a 5 GiB reserve.' >&2; exit 2; }
[[ $("$adb" -s "$serial" shell getprop ro.kernel.qemu | tr -d '\r') == 1 ]] || exit 2
mkdir -p "$output"
"$adb" -s "$serial" shell getprop ro.build.version.sdk > "$output/api.txt"
"$adb" -s "$serial" shell sha256sum /sdcard/Android/data/com.sblock.cloudshelf.debug/files/playback-review/E01.mkv > "$output/actual-source-sha256.txt"
grep -q '^507b040adfb8c117356128f3deccfaf622df3e2cdf2c648b39c8795963e8872c ' "$output/actual-source-sha256.txt" || { echo 'The verified E01 test copy is required.' >&2; exit 2; }
"$adb" -s "$serial" install -r "$root/android/app/build/outputs/apk/debug/app-debug.apk" > "$output/install.txt"
"$adb" -s "$serial" install -r "$root/android/app/build/outputs/apk/androidTest/debug/app-debug-androidTest.apk" >> "$output/install.txt"
for method in servicePickerOffManualSeekRetryAndRecreationWithNativeTracks remoteAuthFailureRetryAndCrossOriginRedirectNeverTranscode failedSidecarIsVisibleAndNotReplacedWithConvertedCopy actualE01CompletePickerAndRepresentativeSeeks; do
  "$adb" -s "$serial" shell am instrument -w -e class "com.sblock.cloudshelf.feature.video.VideoPlaybackIntegrationTest#$method" \
    com.sblock.cloudshelf.debug.test/androidx.test.runner.AndroidJUnitRunner > "$output/$method.txt" 2>&1
  grep -q 'OK (1 test)' "$output/$method.txt" || { tail -40 "$output/$method.txt"; exit 1; }
done
for test_class in com.sblock.cloudshelf.feature.video.VideoProgressAndShareTest com.sblock.cloudshelf.data.local.CloudShelfDatabaseMigrationTest com.sblock.cloudshelf.data.local.CatalogDaoDownloadPublicationTest; do
  "$adb" -s "$serial" shell am instrument -w -e class "$test_class" \
    com.sblock.cloudshelf.debug.test/androidx.test.runner.AndroidJUnitRunner > "$output/${test_class##*.}.txt" 2>&1
  grep -Eq 'OK \([0-9]+ tests?\)' "$output/${test_class##*.}.txt" || { tail -40 "$output/${test_class##*.}.txt"; exit 1; }
done
# Do not pull the complete directory: it can contain the original 1.1 GB test copy.
remote=/sdcard/Android/data/com.sblock.cloudshelf.debug/files/playback-review
for name in synthetic-picker.png language-preferences.png synthetic-snapshot.json actual-initial.json actual-runtime.json actual-final.json actual-video-unsupported.png actual-full-120s-video-disabled.png actual-pgs-120s-video-disabled.png actual-picker.png actual-audio-picker.png remote-snapshot.json sidecar-error.json; do
  "$adb" -s "$serial" pull "$remote/$name" "$output/$name" >/dev/null
done
