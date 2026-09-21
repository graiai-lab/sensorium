#!/bin/bash
# Wait for arm A (admission prompt, single call) to finish on the phone, save
# its rows, then build, install and launch arm B (the follow-up multipass
# turns) on the same 40 admission cases. Every step logged to LOG.
set -u
P=ai.graiai.sensorium
HERE="$(cd "$(dirname "$0")/.." && pwd)"
RUNS="$HERE/../thalamus/harness/runs"
LOG="$RUNS/phone_admission_arms_chain.log"
log() { echo "$(date +%T) $*" | tee -a "$LOG"; }
count() {  # rows in the newest run file with the given label
  local f; f=$(adb shell "run-as $P ls -t app_flutter/debug_captures" 2>/dev/null | tr -d '\r' | grep -m1 "^multipass_arm_$1_")
  [ -n "$f" ] || { echo 0; return; }
  adb exec-out "run-as $P dd if=app_flutter/debug_captures/$f 2>/dev/null" | grep -c .
}
pull() {  # save the newest file with label $1 to $2, byte count checked
  local f want got
  f=$(adb shell "run-as $P ls -t app_flutter/debug_captures" | tr -d '\r' | grep -m1 "^multipass_arm_$1_")
  want=$(adb shell "run-as $P stat -c %s app_flutter/debug_captures/$f" | tr -d '\r')
  adb exec-out "run-as $P dd if=app_flutter/debug_captures/$f 2>/dev/null" > "$2"
  got=$(stat -c %s "$2"); log "pulled $f -> $2 ($got of $want bytes)"
  [ "$got" = "$want" ]
}
log "waiting for arm A (adm_single_v2) to reach 40 rows"
while true; do
  n=$(count adm_single_v2); pid=$(adb shell pidof $P 2>/dev/null | tr -d '\r')
  [ "${n:-0}" -ge 40 ] && break
  if [ -z "$pid" ] && adb get-state >/dev/null 2>&1; then
    log "arm A app not running at $n/40; relaunching (the run resumes)"; adb shell input keyevent KEYCODE_WAKEUP; adb shell am start -n $P/.MainActivity >/dev/null
  fi
  sleep 60
done
log "arm A complete"
pull adm_single_v2 "$RUNS/phone_admission40_admissionHp_single.jsonl" || { log "ERROR: pull size mismatch"; exit 1; }
cd "$HERE"
flutter build apk --debug --dart-define=START_ROUTE=/harness-arm --dart-define=AUTORUN=1 --dart-define=FGS=1 \
  --dart-define=NOTE_TYPE=outpatientFollowup --dart-define=CASE_PREFIX=adm_ --dart-define=ARM_LABEL=adm_multipass_v2 \
  >> "$LOG" 2>&1 || { log "ERROR: arm B build failed"; exit 1; }
adb shell am force-stop $P; adb install -r build/app/outputs/flutter-apk/app-debug.apk >> "$LOG" 2>&1 || { log "ERROR: install failed"; exit 1; }
adb shell input keyevent KEYCODE_WAKEUP; adb shell am start -n $P/.MainActivity >/dev/null
log "arm B (adm_multipass_v2, follow-up multipass turns) launched"
