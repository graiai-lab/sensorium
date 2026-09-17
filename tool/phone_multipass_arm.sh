#!/bin/bash
# The phone diff for the multipass port (Phase 15): run the 40 holdout
# through the production NoteGenerationService on the phone and score the
# rows beside the Linux server run.
#
# Steps, each one command:
#   tool/phone_multipass_arm.sh build     # debug APK opening on /harness-arm, autorun
#   tool/phone_multipass_arm.sh install   # adb install -r (keeps app data + models)
#   tool/phone_multipass_arm.sh launch    # start the app; the run starts itself
#   tool/phone_multipass_arm.sh status    # rows so far (newest multipass_arm_*.jsonl)
#   tool/phone_multipass_arm.sh why       # Android's recorded reason for the last deaths
#   tool/phone_multipass_arm.sh pull      # -> thalamus/harness/runs/phone_multipass_group.jsonl
#   tool/phone_multipass_arm.sh score     # harness/score_multipass_arm.sh phone_multipass_group
#
# The run resumes: a kill or a USB drop at case 22 keeps rows 1-21, and the
# next launch skips them. Pull as often as you like; it is a copy.
# Requires a DEBUGGABLE build (run-as). Usage: tool/phone_multipass_arm.sh <step> [serial]

set -euo pipefail

STEP="${1:?step: build|install|launch|status|why|pull|score}"
SERIAL="${2:-3C15B1003EJ00000}"
ADB=(adb -s "$SERIAL")
PKG=ai.graiai.sensorium
HERE="$(cd "$(dirname "$0")/.." && pwd)"
THALAMUS="$HERE/../thalamus"
# ARM names the run file, so a second phone run does not overwrite the first:
#   ARM=multipass_group_openchat tool/phone_multipass_arm.sh pull
ARM="${ARM:-multipass_group}"
OUT="$THALAMUS/harness/runs/phone_$ARM.jsonl"

# adb shell re-splits its argument on the phone, so quoting a compound
# command for run-as is fragile; list the directory and filter here.
newest() {
  "${ADB[@]}" shell "run-as $PKG ls -t app_flutter/debug_captures 2>/dev/null" \
    | tr -d '\r' | { grep '^multipass_arm_.*\.jsonl$' || true; } | head -n 1 \
    | sed 's#^#app_flutter/debug_captures/#'
}

# Copy a phone file here byte-exact: exec-out + dd, stderr silenced (the
# proven way to get an app-private file off the phone).
fetch() {
  "${ADB[@]}" exec-out "run-as $PKG dd if=$1 2>/dev/null"
}

case "$STEP" in
  build)
    cd "$HERE"
    flutter build apk --debug \
      --dart-define=START_ROUTE=/harness-arm --dart-define=AUTORUN=1
    ls -l build/app/outputs/flutter-apk/app-debug.apk
    ;;
  install)
    "${ADB[@]}" install -r "$HERE/build/app/outputs/flutter-apk/app-debug.apk"
    ;;
  launch)
    "${ADB[@]}" shell am start -n "$PKG/.MainActivity"
    echo "launched; first row lands in ~5-8 min. Check with: $0 status"
    ;;
  status)
    f="$(newest)"
    if [ -z "$f" ]; then echo "no multipass_arm file yet"; exit 0; fi
    n="$(fetch "$f" | grep -c .)"
    echo "$f: ${n:-0}/40 rows"
    ;;
  pull)
    f="$(newest)"
    [ -n "$f" ] || { echo "no multipass_arm file on the phone"; exit 1; }
    # exec-out + dd, stderr silenced: the proven way to get an app-private
    # file off the phone byte-exact (see memory calyx_capture_system).
    fetch "$f" > "$OUT"
    python3 - "$OUT" <<'PY'
import json, sys
p = sys.argv[1]
rows = [l for l in open(p) if l.strip()]
bad = 0
for l in rows:
    try:
        json.loads(l)
    except json.JSONDecodeError:
        bad += 1
print(f'{p}: {len(rows)} rows, {bad} unparseable', flush=True)
PY
    ;;
  score)
    cd "$THALAMUS" && harness/score_multipass_arm.sh "phone_$ARM"
    ;;
  why)
    # Why the app last died. logcat's event buffer rolls over in minutes;
    # ApplicationExitInfo does not. 2026-09-17 it named two killers, both
    # at importance 400 (cached, the app not visible): stock Android's
    # EXCESSIVE CPU USAGE and OxygenOS's o-kill(79).
    "${ADB[@]}" shell dumpsys activity exit-info "$PKG" \
      | grep -E 'timestamp=|reason=|description=' | head -n 9
    ;;
  *) echo "unknown step $STEP"; exit 2 ;;
esac
