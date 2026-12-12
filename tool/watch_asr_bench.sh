#!/bin/bash
# Watch an /asr-bench run on a phone (see lib/screens/asr_bench_screen.dart):
# keep its logcat, sample memory, and stop the app before the phone runs out.
#
# Start it before launching the app. Every 5 s it reads /proc/meminfo; when
# MemAvailable and SwapFree are both under GUARD_KB it force-stops the app, so
# the phone's low-memory killer does not go on to the owner's other apps.
# Every 30 s it appends the app's `dumpsys meminfo` totals, MemAvailable,
# SwapFree and the last bench line to <out_dir>/meminfo.txt. The phone's full
# logcat from the start goes to <out_dir>/logcat.txt (it holds other apps'
# lines: keep it out of git). It ends when the bench logs DONE, ERROR or a
# failure, when the app dies after starting, or after MAX_MIN minutes.
#
# Usage: tool/watch_asr_bench.sh <serial> <out_dir>
set -uo pipefail
SERIAL="$1"
OUT="$2"
PACKAGE="ai.graiai.sensorium"
GUARD_KB="${GUARD_KB:-200000}"
MAX_MIN="${MAX_MIN:-90}"
ADB=(adb -s "$SERIAL")
# Only the app's own lines: adbd logs every shell command, these included.
BENCH=' flutter +: \[asrbench\] '
END_PATTERN="${BENCH}(DONE|ERROR|NO |GEMMA LOAD FAILED|BENCH_NOTE must|.* FAILED|.*; stopping$)"

mkdir -p "$OUT"
since=$("${ADB[@]}" shell date "'+%m-%d %H:%M:%S.000'")
"${ADB[@]}" logcat -v threadtime -T "$since" > "$OUT/logcat.txt" &
logcat_pid=$!
trap 'kill "$logcat_pid" 2>/dev/null' EXIT

log() { echo "$*" >> "$OUT/meminfo.txt"; }
log "watch start $(date -Iseconds), phone clock $since, guard ${GUARD_KB} kB"

start=$(date +%s)
tick=0
seen_pid=""
while true; do
  mem=$("${ADB[@]}" shell "grep -E '^(MemAvailable|SwapFree):' /proc/meminfo")
  avail=$(awk '/^MemAvailable:/ {print $2}' <<< "$mem")
  swap=$(awk '/^SwapFree:/ {print $2}' <<< "$mem")
  pid=$("${ADB[@]}" shell pidof "$PACKAGE" | tr -d '\r')
  last=$(grep -E "$BENCH" "$OUT/logcat.txt" | tail -n 1)

  if (( tick % 6 == 0 )); then
    log "$(date +%H:%M:%S)"
    if [ -n "$pid" ]; then
      "${ADB[@]}" shell dumpsys meminfo "$PACKAGE" \
        | grep -E 'Native Heap:|TOTAL PSS:' >> "$OUT/meminfo.txt"
    fi
    log "MemAvailable: ${avail} kB"
    log "SwapFree: ${swap} kB"
    log "${last}"
  fi

  if [ -n "$avail" ] && [ -n "$swap" ] \
      && (( avail < GUARD_KB && swap < GUARD_KB )); then
    "${ADB[@]}" shell am force-stop "$PACKAGE"
    log "GUARD $(date +%H:%M:%S): MemAvailable ${avail} kB, SwapFree ${swap} kB; app force-stopped"
    exit 2
  fi
  if grep -qE "$END_PATTERN" "$OUT/logcat.txt"; then
    log "END $(date +%H:%M:%S): $(grep -E "$END_PATTERN" "$OUT/logcat.txt" | tail -n 1)"
    exit 0
  fi
  if [ -n "$pid" ]; then
    seen_pid="$pid"
  elif [ -n "$seen_pid" ]; then
    log "APP GONE $(date +%H:%M:%S): pid ${seen_pid} no longer running"
    exit 3
  fi
  if (( $(date +%s) - start > MAX_MIN * 60 )); then
    log "TIMEOUT $(date +%H:%M:%S) after ${MAX_MIN} min"
    exit 4
  fi
  tick=$((tick + 1))
  sleep 5
done
