#!/bin/bash
# Run several phone harness arms back to back, unattended, from prebuilt APKs.
#
# Each arm is one line of the plan file:
#   <apk> <ARM_LABEL> <ARM> <NOTE_TYPE> <CASE_PREFIX> <CASES> <N_CASES> [<git ref>]
# (the APK built by `tool/phone_multipass_arm.sh build` with the same
# ARM_LABEL, NOTE_TYPE and CASE_PREFIX; build bakes them in). The git ref is
# what tool/build_arm_apks.sh builds the APK from; the chain ignores it.
# For each arm: wait for the phone, install, launch, poll every 60 s until
# N_CASES rows, relaunching when the app has died (the run resumes at the
# first missing row), then pull and score. At the end FINAL_APK, if set, is
# installed so the phone is left on the normal app.
#
# Every poll is a line in LOG, flushed. Usage:
#   LOG=<file> FINAL_APK=<apk> [PAUSE_AT="5 15 30"] tool/phone_arm_chain.sh <plan-file>
# With PAUSE_AT the run stops at each of those row counts, every arm,
# until $LOG.go is created.
set -u
PLAN="${1:?plan file}"
LOG="${LOG:?set LOG}"
HERE="$(cd "$(dirname "$0")/.." && pwd)"
PKG=ai.graiai.sensorium
MAX_RELAUNCH=5
# Every adb call targets the phone by serial. A bare `adb` fails with "more
# than one device" as soon as anything else attaches: on 2026-11-19 an
# emulator another session started at 17:01 made get-state fail, and the
# chain sat "waiting for the phone" while the phone was still connected.
SERIAL="${SERIAL:-${ANDROID_SERIAL:?pass the device serial or set ANDROID_SERIAL}}"
export ANDROID_SERIAL="$SERIAL"
say() { echo "$(date '+%F %T') $*" >> "$LOG"; }
# The chain's own pid, for stopping it: `$!` after `cmd && nohup chain &` is
# the pid of the backgrounded list, not of this script, and killing that one
# left the loop running for 7 h on 2026-11-25 (it relaunched the app twice).
echo $$ > "$LOG.pid"
say "chain pid $$ (also in $LOG.pid; stop with kill $$)"

# The first row count in PAUSE_AT (space-separated, e.g. "5 15 30")
# above $1, or nothing.
pause_after() {
  local p
  for p in ${PAUSE_AT:-}; do
    [ "$p" -gt "${1:-0}" ] && { echo "$p"; return; }
  done
}

wait_phone() {
  local n=0
  until [ "$(adb get-state 2>/dev/null)" = device ]; do
    [ $((n % 10)) -eq 0 ] && say "waiting for the phone $SERIAL: $(adb get-state 2>&1 | tr -d '\r')"
    n=$((n + 1)); sleep 60
  done
}

rows_now() {
  "$HERE/tool/phone_multipass_arm.sh" status "$SERIAL" 2>/dev/null | tail -n 1 \
    | sed -nE 's#.*: ([0-9]+)/40 rows#\1#p'
}

# The plan is read on fd 3: adb shell reads stdin, and on 2026-11-02 it
# swallowed the rest of the plan after the first arm.
while read -r -u 3 apk label arm note prefix cases ncases _ref; do
  [ -z "${apk:-}" ] && continue
  case "$apk" in \#*) continue ;; esac
  export ARM_LABEL="$label" ARM="$arm" NOTE_TYPE="$note" CASE_PREFIX="$prefix" CASES="$cases"
  say "ARM $arm ($label, $note, $prefix) from $apk"
  wait_phone
  adb shell am force-stop $PKG
  adb install -r "$apk" > /dev/null 2>&1 || { say "INSTALL FAILED for $arm; skipping"; continue; }
  adb shell input keyevent KEYCODE_WAKEUP
  adb shell am start -n "$PKG/.MainActivity" > /dev/null
  relaunched=0; last=""; next_pause="$(pause_after "$(rows_now)")"
  while true; do
    sleep 60
    wait_phone
    n="$(rows_now)"; n="${n:-0}"
    alive="$(adb shell pidof $PKG | tr -d '\r')"
    [ "$n" != "$last" ] && say "$arm: $n/$ncases rows${alive:+ (running)}"
    last="$n"
    [ "$n" -ge "$ncases" ] && break
    # A checkpoint the run cannot pass unchecked: at each row count in
    # PAUSE_AT the app is stopped until $LOG.go exists (the checker creates
    # it after reading the rows). On 2026-11-25 an arm meant to be checked
    # every 10 rows ran all 80 because nothing made it wait.
    if [ -n "$next_pause" ] && [ "$n" -ge "$next_pause" ]; then
      adb shell am force-stop $PKG
      say "$arm: PAUSED at $n rows for the checkpoint; touch $LOG.go to continue"
      until [ -e "$LOG.go" ]; do sleep 30; done
      rm -f "$LOG.go"
      next_pause="$(pause_after "$n")"
      say "$arm: checkpoint passed at $n rows; next pause ${next_pause:-none}"
      adb shell input keyevent KEYCODE_WAKEUP
      adb shell am start -n "$PKG/.MainActivity" > /dev/null
      continue
    fi
    if [ -z "$alive" ]; then
      if [ "$relaunched" -ge "$MAX_RELAUNCH" ]; then
        say "$arm: app dead $relaunched times; giving up at $n rows"; break
      fi
      relaunched=$((relaunched + 1))
      say "$arm: app not running at $n rows; relaunch $relaunched"
      adb shell input keyevent KEYCODE_WAKEUP
      adb shell am start -n "$PKG/.MainActivity" > /dev/null
    fi
  done
  "$HERE/tool/phone_multipass_arm.sh" pull "$SERIAL" >> "$LOG" 2>&1 || say "$arm: PULL FAILED"
  "$HERE/tool/phone_multipass_arm.sh" score "$SERIAL" >> "$LOG" 2>&1 || say "$arm: SCORE FAILED"
  say "ARM $arm done"
done 3< "$PLAN"

if [ -n "${FINAL_APK:-}" ]; then
  wait_phone
  adb shell am force-stop $PKG
  adb install -r "$FINAL_APK" > /dev/null 2>&1 && say "normal app reinstalled" || say "FINAL INSTALL FAILED"
fi
say "CHAIN DONE"
