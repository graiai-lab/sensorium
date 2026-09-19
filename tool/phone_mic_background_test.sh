#!/bin/bash
# PLAN.md 16.3: does a recording stay live when the app is backgrounded?
# Opens a Conversation encounter, records 30 s in the foreground, presses
# HOME for BG_SECONDS (default 300), returns for 30 s, stops. The app's
# debug-only [mic-level] lines (RMS, peak, exact-zero share every 5 s) go to
# LEVELS as they arrive; each protocol step goes to STEPS. At the end it
# prints live / silenced / mixed window counts. A silenced window is 100%
# exact zeros: bytes keep flowing at 32,000/s, so a byte count cannot see it.
# Needs demo mode OFF (demo Rec injects a transcript and never records), the
# phone unlocked, and a DEBUG build. Usage: tool/phone_mic_background_test.sh <label>
set -u
LABEL="${1:?label, e.g. recording_service}"
BG_SECONDS="${BG_SECONDS:-300}"
P=ai.graiai.sensorium
HERE="$(cd "$(dirname "$0")/.." && pwd)"
RUNS="$HERE/../thalamus/harness/runs"
LEVELS="$RUNS/phone_mic_background_${LABEL}_levels.log"
STEPS="$RUNS/phone_mic_background_${LABEL}_protocol.log"
: > "$STEPS"
step() { echo "$(date +%T) $*" | tee -a "$STEPS"; }
ui() {  # labelled elements of the current screen
  adb shell uiautomator dump /sdcard/ui.xml >/dev/null 2>&1
  adb shell cat /sdcard/ui.xml | grep -oE '(text|content-desc)="[^"]+"[^>]*bounds="[^"]+"'
}
center_of() {  # y centre of the first element whose label starts with $1
  ui | grep -m1 -E "(text|content-desc)=\"$1" | sed -E 's/.*bounds="\[([0-9]+),([0-9]+)\]\[([0-9]+),([0-9]+)\]"/\1 \2 \3 \4/' \
    | awk '{print int(($1+$3)/2), int(($2+$4)/2)}'
}
demo=$(adb shell "run-as $P cat app_flutter/settings.json")
case "$demo" in *'"isDemoMode":true'*) echo "demo mode is ON; turn it off first" >&2; exit 1;; esac

adb logcat -c
adb logcat -v time -s flutter:I RecordingService:* > "$LEVELS" 2>&1 &
LOGCAT=$!
trap 'kill $LOGCAT 2>/dev/null' EXIT
adb shell am force-stop $P
adb shell input keyevent KEYCODE_WAKEUP
adb shell am start -n $P/.MainActivity >/dev/null
until ui | grep -q 'Record doctor-patient'; do sleep 2; done
read -r x y < <(center_of 'Conversation')
adb shell input tap "$x" "$y"
until ui | grep -q 'text="Rec"\|content-desc="Rec"'; do sleep 1; done
read -r rx ry < <(center_of 'Rec')
adb shell input tap "$rx" "$ry"; step "Rec tapped"
until grep -q 'mic-level\] t=30s' "$LEVELS"; do
  grep -q 'Audio capture started' "$LEVELS" || { sleep 1; continue; }
  sleep 1
done
adb shell input keyevent KEYCODE_HOME; step "HOME pressed"
adb shell dumpsys activity processes $P | grep -m1 'state: cur=' | tee -a "$STEPS"
sleep "$BG_SECONDS"
adb shell dumpsys activity processes $P | grep -m1 'state: cur=' | tee -a "$STEPS"
pid=$(adb shell pidof $P | tr -d '\r'); step "pid ${pid:-DEAD}"
adb shell am start -n $P/.MainActivity >/dev/null; step "foreground again"
sleep 32
adb shell input tap "$rx" "$ry"; step "Rec tapped to stop"
sleep 3
grep -E 'Audio capture stopped|recording service:|RecordingService' "$LEVELS" | tee -a "$STEPS"
python3 - "$LEVELS" <<'PY' | tee -a "$STEPS"
import re, sys
rows = [m.groups() for m in (re.search(r'\[mic-level\] t=(\d+)s rms=([\d.]+) peak=(\d+) zeros=([\d.]+)%', l)
        for l in open(sys.argv[1])) if m]
z = [float(r[3]) for r in rows]
print(f'windows {len(rows)}: live {sum(v < 50 for v in z)}, '
      f'silenced (100% zeros) {sum(v == 100.0 for v in z)}, mixed {sum(50 <= v < 100 for v in z)}', flush=True)
PY
step "done"
