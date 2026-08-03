#!/bin/bash
# Stop the take started by record_take.sh, finalizing both containers.
#
# SIGNALS MATTER, verified 2026-08-02: scrcpy 4.0 detached from a terminal
# IGNORES SIGINT (sat alive through 15 s of it) and needs SIGTERM to write the
# moov atom; ffmpeg finalizes on SIGINT. Never SIGKILL either — that leaves an
# unplayable file. This script verifies both files ffprobe cleanly before it
# claims the take is safe.

set -euo pipefail

DIR=/home/grey/dev/graiai/sensorium/demo_recordings
PIDFILE="${DIR}/.recording.pids"

[ -f "$PIDFILE" ] || { echo "No $PIDFILE — nothing recording." >&2; exit 1; }

AUDIO_PID=$(awk '$1=="audio"{print $2}' "$PIDFILE")
VIDEO_PID=$(awk '$1=="video"{print $2}' "$PIDFILE")
MP4=$(awk '$1=="mp4"{print $2}' "$PIDFILE")
WAV=$(awk '$1=="wav"{print $2}' "$PIDFILE")

kill -TERM "$VIDEO_PID" 2>/dev/null || true
kill -INT "$AUDIO_PID" 2>/dev/null || true

for _ in $(seq 1 30); do
  if ! kill -0 "$VIDEO_PID" 2>/dev/null && ! kill -0 "$AUDIO_PID" 2>/dev/null; then
    break
  fi
  sleep 1
done

FAIL=0
for pid in "$VIDEO_PID" "$AUDIO_PID"; do
  if kill -0 "$pid" 2>/dev/null; then
    echo "WARNING: pid $pid still alive after 30 s — escalating to SIGTERM" >&2
    kill -TERM "$pid" 2>/dev/null || true
    sleep 5
    kill -0 "$pid" 2>/dev/null && { echo "ERROR: pid $pid WILL NOT DIE" >&2; FAIL=1; }
  fi
done

# Anything still recording into these paths would corrupt a later take.
# Bracket the first char so this pgrep cannot match its own command line
# (or a watchdog's) — that false positive failed a good take on 2026-08-03.
pgrep -f "[s]crcpy .*--record" >/dev/null && \
  { echo "ERROR: another scrcpy recorder is still running" >&2; FAIL=1; }

rm -f "$PIDFILE"

echo "=== files ==="
ls -l "$MP4" "$WAV"
echo "=== durations (a failure here means the container never got its trailer) ==="
for f in "$MP4" "$WAV"; do
  D=$(ffprobe -v error -show_entries format=duration -of csv=p=0 "$f" 2>&1) || FAIL=1
  printf '%s  %s\n' "$(basename "$f")" "$D"
  case "$D" in ''|*[!0-9.]*) echo "ERROR: $f is not a readable media file" >&2; FAIL=1 ;; esac
done

[ "$FAIL" = 0 ] && echo "TAKE SAFE ON DISK." || { echo "TAKE IS NOT SAFE — read the errors above." >&2; exit 1; }
