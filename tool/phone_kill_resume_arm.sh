#!/bin/bash
# The kill-and-resume arm (PLAN.md 16.5e): run the 40 holdout through the
# phone, force-stop the app once per case as soon as its generation journal
# holds K finished turns, relaunch, and let the note resume. K cycles
# 1,2,...,7 across the cases (turn 8 finished = a complete note, never
# killed), so one run covers every kill point. Scored against the
# uninterrupted run with harness/score_multipass_arm.sh.
#
# Writes the schedule as it goes, one line per kill, to SCHEDULE (default
# thalamus/harness/runs/phone_kill_resume_schedule.tsv): journal key, kill
# point, time. Run from anywhere; the phone must stay on USB.
# Usage: [KILL_AT=k] [SCHEDULE=file] tool/phone_kill_resume_arm.sh [serial]
set -u
# One watcher at a time: on 2026-09-18 two copies ran and killed the first two
# cases twice each. The lock lives beside the schedule.
SERIAL="${1:-${ANDROID_SERIAL:?pass the device serial or set ANDROID_SERIAL}}"
A=(adb -s "$SERIAL")
PKG=ai.graiai.sensorium
HERE="$(cd "$(dirname "$0")/.." && pwd)"
SCHEDULE="${SCHEDULE:-$HERE/../thalamus/harness/runs/phone_kill_resume_schedule.tsv}"
JDIR=app_flutter/generation_journal

journals() {  # newest first
  "${A[@]}" shell "run-as $PKG ls -t $JDIR 2>/dev/null" | tr -d '\r' | grep -E '^[0-9a-f]{64}\.jsonl$'
}
lines_of() {
  "${A[@]}" exec-out "run-as $PKG dd if=$JDIR/$1 2>/dev/null" | grep -c .
}
rows() {
  "$HERE/tool/phone_multipass_arm.sh" status "$SERIAL" 2>/dev/null | sed -n 's#.*: \([0-9]*\)/40 rows#\1#p'
}

exec 9>"$SCHEDULE.lock"
flock -n 9 || { echo "another watcher holds $SCHEDULE.lock; exiting" >&2; exit 1; }
[ -f "$SCHEDULE" ] || printf 'journal_key\tkill_after_turn\tkilled_at\n' > "$SCHEDULE"
declare -A done_keys
while IFS=$'\t' read -r k _ _; do [ "$k" = journal_key ] || done_keys[$k]=1; done < "$SCHEDULE"
seen=0; for _ in "${!done_keys[@]}"; do seen=$((seen + 1)); done

while true; do
  n=$(rows); n=${n:-0}
  if [ "$n" -ge 40 ]; then echo "$(date +%T) DONE 40/40 rows, $seen kills"; break; fi
  pid=$("${A[@]}" shell pidof "$PKG" 2>/dev/null | tr -d '\r')
  if [ -z "$pid" ]; then
    echo "$(date +%T) app not running at $n/40, relaunching"
    "${A[@]}" shell input keyevent KEYCODE_WAKEUP >/dev/null
    "${A[@]}" shell am start -n "$PKG/.MainActivity" >/dev/null 2>&1
    sleep 20
    continue
  fi
  for j in $(journals); do
    key="${j%.jsonl}"
    [ -n "${done_keys[$key]:-}" ] && continue
    k=${KILL_AT:-$(( seen % 7 + 1 ))}  # KILL_AT=5 pins one kill point
    have=$(lines_of "$j"); have=${have:-0}
    if [ "$have" -ge "$k" ]; then
      "${A[@]}" shell am force-stop "$PKG"
      printf '%s\t%s\t%s\n' "$key" "$k" "$(date -Is)" >> "$SCHEDULE"
      done_keys[$key]=1
      seen=$((seen + 1))
      echo "$(date +%T) kill #$seen: key ${key:0:12} after turn $k (journal had $have), rows $n/40"
      sleep 3
      "${A[@]}" shell input keyevent KEYCODE_WAKEUP >/dev/null
      "${A[@]}" shell am start -n "$PKG/.MainActivity" >/dev/null 2>&1
      sleep 20
    fi
    break  # only the newest journal is the live case
  done
  sleep 1  # a turn can finish in under 5 s; a slower poll overshoots the kill point
done
