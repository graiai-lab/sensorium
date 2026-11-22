#!/bin/bash
# Start a demo take: scrcpy screen capture + external mic audio, in parallel.
#
# Two separate files by design — scrcpy's own audio track records PLAYBACK
# (digital silence here), so the room audio comes from the Arctis boom mic and
# gets synced in post with tool/av_sync.py (see demo_recordings/ notes).
#
# Usage:  tool/record_take.sh take07            # start
#         tool/stop_take.sh                     # stop both cleanly
#
# Sync ritual: after both processes report running, CLAP ONCE in front of the
# mic before touching the app. That clap is the coarse sync anchor; av_sync.py
# then refines against the encounter's ASR segment intervals.

set -euo pipefail

NAME="${1:-take$(date +%y%m%d_%H%M%S)}"
SERIAL="${2:-${ANDROID_SERIAL:?pass the device serial or set ANDROID_SERIAL}}"

DIR=/home/grey/dev/graiai/sensorium/demo_recordings
STAMP=$(date +%Y%m%d_%H%M%S)
MP4="${DIR}/${NAME}_${STAMP}.mp4"
WAV="${DIR}/${NAME}_audio.wav"
PIDFILE="${DIR}/.recording.pids"

MIC=alsa_input.usb-SteelSeries_SteelSeries_Arctis_7-00.mono-chat

if [ -f "$PIDFILE" ]; then
  echo "ERROR: $PIDFILE exists — a take may already be running. Run stop_take.sh first." >&2
  exit 1
fi
for f in "$MP4" "$WAV"; do
  [ -e "$f" ] && { echo "ERROR: $f already exists, refusing to overwrite." >&2; exit 1; }
done

mkdir -p "$DIR"

# nohup, NOT setsid: setsid forks, so $! is the wrapper and the recorded PID
# never matches the real process — that cost a take on 2026-08-02 (stop_take
# signalled a dead wrapper, scrcpy kept running, mp4 had no moov atom).
# nohup execs in place, so $! is the real PID and it still survives the shell.
#
# Audio first: 48 kHz stereo s16 = 192,000 bytes/sec = 11.5 MB/min.
nohup ffmpeg -hide_banner -nostdin -f pulse -i "$MIC" -c:a pcm_s16le "$WAV" \
  > "${DIR}/${NAME}_audio.ffmpeg.log" 2>&1 &
AUDIO_PID=$!

# Video: native portrait H.264 25 Mbps. Byte rate is NOT a health signal here —
# a static phone screen encodes to almost nothing (478 s of home screen = 1.1 MB).
nohup scrcpy --serial "$SERIAL" \
       --video-codec=h264 --video-bit-rate=25M \
       --max-fps=60 --no-audio-playback \
       --record="$MP4" \
  > "${DIR}/${NAME}_scrcpy.log" 2>&1 &
VIDEO_PID=$!

printf 'audio %s\nvideo %s\nmp4 %s\nwav %s\n' \
  "$AUDIO_PID" "$VIDEO_PID" "$MP4" "$WAV" > "$PIDFILE"

# Health check: liveness + MEASURED audio growth rate over a 10 s window.
# Existence alone proves nothing; the wav must grow at 192,000 B/s.
sleep 5
SIZE1=$(stat -c %s "$WAV" 2>/dev/null || echo 0)
sleep 10
SIZE2=$(stat -c %s "$WAV" 2>/dev/null || echo 0)
RATE=$(( (SIZE2 - SIZE1) / 10 ))

FAIL=0
kill -0 "$AUDIO_PID" 2>/dev/null || { echo "AUDIO DIED — see ${NAME}_audio.ffmpeg.log" >&2; FAIL=1; }
kill -0 "$VIDEO_PID" 2>/dev/null || { echo "VIDEO DIED — see ${NAME}_scrcpy.log" >&2; FAIL=1; }
[ -s "$MP4" ] || { echo "NO VIDEO BYTES" >&2; FAIL=1; }
if [ "$RATE" -lt 180000 ] || [ "$RATE" -gt 200000 ]; then
  echo "AUDIO RATE ${RATE} B/s — expected ~192000. Mic path is wrong." >&2
  FAIL=1
fi

echo "mp4: $MP4"
echo "wav: $WAV  (growing at ${RATE} B/s)"
ls -l "$MP4" "$WAV"
[ "$FAIL" = 0 ] && echo "BOTH RUNNING — clap once, then start the take." || exit 1
