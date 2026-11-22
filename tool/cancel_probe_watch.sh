#!/bin/bash
# Watch one run of the /cancel-probe dev screen: capture the app's Flutter
# log to fusion_debug/cancel_probe/logcat_<label>_<time>.txt and print each
# probe line as it lands. Ends on the probe's DONE or FAILED line, on the app
# dying, or after 14 minutes. Usage: tool/cancel_probe_watch.sh <label> [serial]
set -u
LABEL="${1:?label for the log file}"
SERIAL="${2:-${ANDROID_SERIAL:?pass the device serial or set ANDROID_SERIAL}}"
HERE="$(cd "$(dirname "$0")/.." && pwd)"
L="$HERE/fusion_debug/cancel_probe"
mkdir -p "$L"
F="$L/logcat_${LABEL}_$(date +%H%M%S).txt"
# Only this run's lines: without -T, logcat replays its buffer, and an earlier
# run's DONE line ends the watch at once (2026-11-19, open:stop arm). SINCE
# (phone clock, "MM-DD HH:MM:SS.mmm") lets a caller start before the launch.
SINCE="${SINCE:-$(adb -s "$SERIAL" shell "date '+%m-%d %H:%M:%S.000'" | tr -d '\r')}"
adb -s "$SERIAL" logcat -v time -T "$SINCE" \
  flutter:V '*:S' > "$F" 2>&1 &
LOGCAT=$!
trap 'kill $LOGCAT 2>/dev/null' EXIT
# Structural patterns (our own log tags), case-sensitive on purpose.
WANT='cancelprobe|dropped; next turn'
seen=0
t0=$(date +%s)
while true; do
  n=$(grep -E -c "$WANT" "$F" 2>/dev/null || true)
  if [ "${n:-0}" -gt "$seen" ]; then
    grep -E "$WANT" "$F" | tail -n $((n - seen)) | cut -c1-300
    seen=$n
  fi
  if grep -E -q 'cancelprobe\] (DONE|FAILED)' "$F"; then echo "END log=$F"; break; fi
  pid=$(adb -s "$SERIAL" shell pidof ai.graiai.sensorium 2>/dev/null | tr -d '\r' || true)
  if [ -z "$pid" ]; then echo "APP DEAD log=$F"; break; fi
  if [ $(($(date +%s) - t0)) -gt 840 ]; then echo "TIMEOUT 14min log=$F"; break; fi
  sleep 5
done
