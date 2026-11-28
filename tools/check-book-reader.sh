#!/usr/bin/env bash
# Host-only release checks. Deliberately contains no ADB/device mutation commands.
set -euo pipefail
if [[ $# -ne 0 ]]; then
  printf '%s\n' 'Usage: tools/check-book-reader.sh (host checks only; device tests need separate approval)' >&2
  exit 2
fi
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
"$HOME/.local/bin/dev-storage" --check
export JAVA_HOME="/opt/homebrew/opt/openjdk@17/libexec/openjdk.jdk/Contents/Home"
export ANDROID_HOME="/opt/homebrew/share/android-commandlinetools"
[[ -x "$JAVA_HOME/bin/java" && -d "$ANDROID_HOME" ]] || { echo 'Required shared Java/Android tools unavailable' >&2; exit 1; }
cd "$root"
./android/gradlew -p android :app:testDebugUnitTest :app:lintDebug :app:assembleDebug :app:assembleDebugAndroidTest
printf '%s\n' 'Host checks completed. Review lint warnings. Device installation and reader tests require a separate approved device window.'
