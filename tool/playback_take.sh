#!/bin/bash
# Film a demo take from banked audio: screen + room recording, the conversation
# played through the Bluetooth speaker into the phone, the app driven over adb.
# Every step is written to STEPS with a wall-clock time; those times are the
# sync record for the edit (playback start vs Rec tap), checked afterwards with
# tool/av_sync.py against the saved encounter.
# Needs: release app with demo mode OFF, phone unlocked on USB, the speaker as
# a PulseAudio sink, the Arctis connected (record_take.sh records it).
# Usage: tool/playback_take.sh <take-name> <playback.wav> <note-type> [sink]
#   note-type is the label the app shows, e.g. 'Admission H&P' or 'Follow-up'.
#   It is required: take12 (2026-10-15) recorded an admission visit under the
#   default Follow-up because nothing set it.
set -u
NAME="${1:?take name, e.g. take08}"
WAV="${2:?playback wav}"
NOTE="${3:?note type label, e.g. 'Admission H&P'}"
SINK="${4:-bluez_output.F4_4E_FD_E3_EF_0B.1}"
NOTE_XML="${NOTE//&/&amp;}"  # uiautomator escapes & in the dump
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
tap_exact() {  # tap the element whose text or description is exactly $1 (XML-escaped)
  local b; b=$(ui | grep -oE "(text|content-desc)=\"$1\"[^>]*bounds=\"\[[0-9]+,[0-9]+\]\[[0-9]+,[0-9]+\]\"" | head -1 \
    | sed -E 's/.*bounds="\[([0-9]+),([0-9]+)\]\[([0-9]+),([0-9]+)\]"/\1 \2 \3 \4/')
  [ -n "$b" ] || { step "ERROR: no element exactly '$1' on screen"; return 1; }
  read -r x1 y1 x2 y2 <<<"$b"; adb shell input tap $(( (x1+x2)/2 )) $(( (y1+y2)/2 ))
}
# The phone ignores stay_on_while_plugged_in (dumpsys power: mStayOn=false while
# powered, 2026-10-15) and locks after screen_off_timeout; raise it for the take
# and put it back however the script ends.
OLD_TIMEOUT=$(adb shell settings get system screen_off_timeout | tr -d '\r')
adb shell settings put system screen_off_timeout 1800000
# Not restored on exit: restoring 60 s after each take let the phone sleep
# between dry runs (2026-10-15). Put it back by hand after the session:
#   adb shell settings put system screen_off_timeout $OLD_TIMEOUT
dur=$(ffprobe -v error -show_entries format=duration -of csv=p=0 "$WAV"); step "playback file $WAV, ${dur}s, sink $SINK"
adb shell input keyevent KEYCODE_WAKEUP; adb shell settings put global stay_on_while_plugged_in 2
# A locked phone still passes the home-screen check below for a few seconds,
# then the keyguard covers the app and the first tap finds nothing; take11
# (2026-10-15) recorded 39 s of lock screen that way and never played audio.
adb shell dumpsys window | grep -q 'isKeyguardShowing=true' && { step "ERROR: phone is locked; unlock it first"; exit 1; }
adb shell am force-stop $P; adb shell am start -n $P/.MainActivity >/dev/null
until ui | grep -q 'Record doctor-patient'; do sleep 2; done
ui | grep -q 'DEMO' && { step "ERROR: demo mode is on"; exit 1; }
"$HERE/tool/record_take.sh" "$NAME" | tee -a "$STEPS"; step "recording started"
sleep 5
tap_label 'Conversation' || exit 1; step "Conversation opened"
until ui | grep -qE '(text|content-desc)="Rec'; do sleep 1; done
# Note type: the selector's label is the current type; open it, pick NOTE,
# and refuse to record unless the screen then shows NOTE.
if ! ui | grep -q "content-desc=\"$NOTE_XML\""; then
  cur=$(ui | grep -oE 'content-desc="(Note type|Follow-up|New patient|ED|Admission H&amp;P|Inpatient SOAP|Consult)"' | head -1 | sed -E 's/content-desc="(.*)"/\1/')
  [ -n "$cur" ] || { step "ERROR: note type selector not found"; exit 1; }
  tap_exact "$cur" || exit 1; sleep 1.5
  tap_exact "$NOTE_XML" || exit 1; sleep 1.5
fi
ui | grep -q "content-desc=\"$NOTE_XML\"" || { step "ERROR: note type is not '$NOTE'"; exit 1; }
step "NOTE TYPE $NOTE"
sleep 3
tap_label 'Rec' || exit 1
sleep 1; ui | grep -qE '(text|content-desc)="Stop' || { step "ERROR: no Stop button after Rec; not recording"; exit 1; }
step "REC TAPPED"
sleep 1
# Playback: paplay's --device lost to the sound server's remembered route for
# 'paplay' on 2026-10-15 (take12 played into the headphones). Start it, move
# the stream to SINK, and check where it actually is.
# --volume always: the sound server restores the last volume used by
# 'paplay', and a silent test at --volume=0 made dry15 inaudible
# (2026-10-15). The stream's own volume is checked below as well.
paplay --volume=65536 --device="$SINK" "$WAV" & PLAY=$!
step "PLAYBACK START"
sleep 0.5
# Find the stream by its media name (paplay sets it to the file path),
# retrying for 5 s: by process id it was not found on 2026-10-15 (dry14).
IDX=""
for _ in $(seq 1 10); do
  IDX=$(pactl list sink-inputs | awk -v w="$WAV" '/^Sink Input #/{i=substr($3,2)} index($0,"media.name = \""w"\"")>0{print i}' | tail -n 1)
  [ -n "$IDX" ] && break
  sleep 0.5
done
[ -n "$IDX" ] || { kill $PLAY; step "ERROR: paplay stream not found"; exit 1; }
pactl move-sink-input "$IDX" "$SINK"
WANT=$(pactl list short sinks | awk -v n="$SINK" '$2==n{print $1}')
GOT=$(pactl list short sink-inputs | awk -v i="$IDX" '$1==i{print $2}')
[ "$GOT" = "$WANT" ] || { kill $PLAY; step "ERROR: playback on sink $GOT, not $SINK ($WANT)"; exit 1; }
VOL=$(pactl list sink-inputs | awk -v i="$IDX" '/^Sink Input #/{c=(substr($3,2)==i)} c&&/^\tVolume:/{print $5; exit}')
[ "$VOL" = "100%" ] || { kill $PLAY; step "ERROR: playback volume $VOL, not 100%"; exit 1; }
step "PLAYBACK ON $SINK (sink $WANT, input $IDX, volume $VOL)"
wait $PLAY; step "PLAYBACK END (exit $?)"
sleep 3
tap_label 'Stop' || exit 1; step "STOP TAPPED"
sleep 4
tap_label 'Generate' || exit 1; step "GENERATE TAPPED"
# The note is done when Generate is enabled again: the button is disabled
# for the whole generation (enabled="false" during, "true" after, read on
# dry16 2026-10-15). "Screen unchanged 30 s" fired mid-generation in take12.
t0=$(date +%s); sleep 10
while true; do
  st=$(ui | grep -oE '<node[^>]*content-desc="Generate"[^>]*>' | grep -oE 'enabled="[a-z]+"' | head -n 1)
  el=$(( $(date +%s)-t0 ))
  [ "$st" = 'enabled="true"' ] && break
  [ $el -ge 900 ] && { step "note wait TIMEOUT 900 s"; break; }
  sleep 3
done
step "NOTE DONE ($(( $(date +%s)-t0 ))s after Generate, Generate enabled again)"
sleep 5
tap_label 'Save' && step "SAVE TAPPED"
sleep 6
"$HERE/tool/stop_take.sh" | tee -a "$STEPS"; step "done"
