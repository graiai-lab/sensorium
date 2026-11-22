#!/bin/bash
# Run the /cancel-probe dev screen once per arm on the phone: build a debug
# APK with that arm's defines, install it over the app (adb install -r keeps
# app data and models), launch, and watch it with cancel_probe_watch.sh.
# Ends by reinstalling FINAL_APK (the normal app) when one is given.
#
# Usage: tool/cancel_probe_arms.sh <label-prefix> <chat:arm> [<chat:arm> ...]
#   chat = create|open, arm = stop|nostop
#   env SERIAL (else ANDROID_SERIAL; one is required), FINAL_APK (optional)
# Example: tool/cancel_probe_arms.sh edgeai26 open:nostop open:stop
set -u
PREFIX="${1:?label prefix}"; shift
[ $# -gt 0 ] || { echo "need at least one chat:arm"; exit 2; }
SERIAL="${SERIAL:-${ANDROID_SERIAL:?pass the device serial or set ANDROID_SERIAL}}"
HERE="$(cd "$(dirname "$0")/.." && pwd)"
PKG=ai.graiai.sensorium
APK="$HERE/build/app/outputs/flutter-apk/app-debug.apk"
cd "$HERE" || exit 1
for spec in "$@"; do
  chat="${spec%%:*}"; arm="${spec##*:}"
  label="${PREFIX}_${chat}_${arm}"
  echo "$(date '+%F %T') == $label: build"
  if ! flutter build apk --debug --dart-define=START_ROUTE=/cancel-probe \
      --dart-define=AUTORUN=1 --dart-define=CANCEL_ARM="$arm" \
      --dart-define=CANCEL_CHAT="$chat" > "build/cancel_probe_build_$label.log" 2>&1; then
    echo "$(date '+%F %T') BUILD FAILED $label (build/cancel_probe_build_$label.log)"; exit 1
  fi
  adb -s "$SERIAL" shell am force-stop "$PKG"
  adb -s "$SERIAL" install -r "$APK" || { echo "INSTALL FAILED $label"; exit 1; }
  SINCE="$(adb -s "$SERIAL" shell "date '+%m-%d %H:%M:%S.000'" | tr -d '\r')"
  adb -s "$SERIAL" shell am start -n "$PKG/.MainActivity" > /dev/null
  echo "$(date '+%F %T') == $label: launched"
  SINCE="$SINCE" "$HERE/tool/cancel_probe_watch.sh" "$label" "$SERIAL"
  adb -s "$SERIAL" shell am force-stop "$PKG"
done
if [ -n "${FINAL_APK:-}" ]; then
  adb -s "$SERIAL" install -r "$FINAL_APK" && echo "$(date '+%F %T') normal app reinstalled"
fi
echo "$(date '+%F %T') ALL DONE"
