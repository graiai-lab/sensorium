#!/bin/bash
# Film a demo take from banked audio: screen + room recording, the conversation
# played through the Bluetooth speaker into the phone, the app driven over adb.
# Every step is written to STEPS with a wall-clock time; those times are the
# sync record for the edit (playback start vs Rec tap), checked afterwards with
# tool/av_sync.py against the saved encounter.
# Needs: release app with demo mode OFF, phone unlocked on USB, the speaker as
# a PulseAudio sink, the Arctis connected (record_take.sh records it).
# Usage: tool/playback_take.sh <take-name> <playback.wav> [sink]
set -u
NAME="${1:?take name, e.g. take08}"
WAV="${2:?playback wav}"
SINK="${3:-bluez_output.F4_4E_FD_E3_EF_0B.1}"
P=ai.graiai.sensorium
HERE="$(cd "$(dirname "$0")/.." && pwd)"
STEPS="$HERE/demo_recordings/${NAME}_steps.log"
: > "$STEPS"
step() { echo "$(date +%T.%3N) $*" | tee -a "$STEPS"; }
ui() { adb shell uiautomator dump /sdcard/ui.xml >/dev/null 2>&1; adb shell cat /sdcard/ui.xml; }
tap_label() {  # tap the centre of the first element whose text or description starts with $1
  local b; b=$(ui | grep -oE "(text|content-desc)=\"$1[^\"]*\"[^>]*bounds=\"\[[0-9]+,[0-9]+\]\[[0-9]+,[0-9]+\]\"" | head -1 \
    | sed -E 's/.*bounds="\[([0-9]+),([0-9]+)\]\[([0-9]+),([0-9]+)\]"/\1 \2 \3 \4/')
  [ -n "$b" ] || { step "ERROR: no element '$1' on screen"; return 1; }
  read -r x1 y1 x2 y2 <<<"$b"; adb shell input tap $(( (x1+x2)/2 )) $(( (y1+y2)/2 ))
}
dur=$(ffprobe -v error -show_entries format=duration -of csv=p=0 "$WAV"); step "playback file $WAV, ${dur}s, sink $SINK"
adb shell input keyevent KEYCODE_WAKEUP; adb shell settings put global stay_on_while_plugged_in 2
adb shell am force-stop $P; adb shell am start -n $P/.MainActivity >/dev/null
until ui | grep -q 'Record doctor-patient'; do sleep 2; done
ui | grep -q 'DEMO' && { step "ERROR: demo mode is on"; exit 1; }
"$HERE/tool/record_take.sh" "$NAME" | tee -a "$STEPS"; step "recording started"
sleep 5
tap_label 'Conversation' || exit 1; step "Conversation opened"
until ui | grep -qE '(text|content-desc)="Rec'; do sleep 1; done
sleep 3
tap_label 'Rec' || exit 1; step "REC TAPPED"
sleep 2
step "PLAYBACK START"; paplay --device="$SINK" "$WAV"; step "PLAYBACK END (exit $?)"
sleep 3
tap_label 'Rec' || exit 1; step "REC TAPPED TO STOP"
sleep 4
tap_label 'Generate' || exit 1; step "GENERATE TAPPED"
# The note is done when the screen stops changing for 30 s, after at least 60 s.
prev=""; same=0; t0=$(date +%s)
while true; do
  cur=$(ui | md5sum); if [ "$cur" = "$prev" ]; then same=$((same+5)); else same=0; fi; prev=$cur
  el=$(( $(date +%s)-t0 ))
  [ $el -ge 60 ] && [ $same -ge 30 ] && break
  [ $el -ge 900 ] && { step "note wait TIMEOUT 900 s"; break; }
  sleep 5
done
step "NOTE SETTLED ($(( $(date +%s)-t0 ))s after Generate, screen unchanged 30 s)"
sleep 5
tap_label 'Save' && step "SAVE TAPPED"
sleep 6
"$HERE/tool/stop_take.sh" | tee -a "$STEPS"; step "done"
