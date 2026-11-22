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
#
# The arm is CHOSEN BY ENVIRONMENT, and every one of these must be set on
# BOTH `build` and `pull`/`score`, because build bakes them into the APK and
# pull/score name the file they land in:
#
#   NOTE_TYPE    a note type id, e.g. admissionHp (required)
#   CASE_PREFIX  which bundled cases to run: va_, adm_, er_, ip_, oi_ (required)
#   CASES        the matching harness case set for scoring (required)
#   ARM          names the pulled file, harness/runs/phone_<ARM>.jsonl (required)
# None has a default: defaults of follow-up ran other note types' work as
# follow-up without a word (audit 2026-10-15).
#   ARM_LABEL    names the file ON THE PHONE, so two arms over the same
#                cases never resume each other's rows
#   BACKEND / ACTIVATION  empty = CPU at the model's own activations, the
#                         app's default since 2026-11-21; gpu / float32 for
#                         a GPU arm
#
# Admission H&P on the GPU (the app's default 2026-10-06 to 2026-11-21):
#   BACKEND=gpu ACTIVATION=float32 NOTE_TYPE=admissionHp CASE_PREFIX=adm_ \
#     ARM_LABEL=admgpu ARM=admission40_gpu_a511ea8 \
#     CASES=harness/cases_admission40.jsonl tool/phone_multipass_arm.sh build

set -euo pipefail

STEP="${1:?step: build|install|launch|status|why|pull|score}"
SERIAL="${2:-${ANDROID_SERIAL:?pass the device serial or set ANDROID_SERIAL}}"
ADB=(adb -s "$SERIAL")
PKG=ai.graiai.sensorium
HERE="$(cd "$(dirname "$0")/.." && pwd)"
THALAMUS="$HERE/../thalamus"
# ARM names the run file, so a second phone run does not overwrite the first:
#   ARM=multipass_group_openchat tool/phone_multipass_arm.sh pull
ARM="${ARM:?set ARM}"
NOTE_TYPE="${NOTE_TYPE:?set NOTE_TYPE}"
CASE_PREFIX="${CASE_PREFIX:?set CASE_PREFIX}"
OUT="$THALAMUS/harness/runs/phone_$ARM.jsonl"
# The case set the run was MADE from. score_multipass_arm.sh reads the
# transcripts from it, so a follow-up set against an admission run makes
# every id miss and reports clean notes as exemplar leaks (measured on
# admission arm C2, 5 hits against 0 real ones, 2026-09-23).
CASES="${CASES:?set CASES}"

# adb shell re-splits its argument on the phone, so quoting a compound
# command for run-as is fragile; list the directory and filter here.
newest() {
  "${ADB[@]}" shell "run-as $PKG ls -t app_flutter/debug_captures 2>/dev/null" \
    | tr -d '\r' | { grep "^multipass_arm_${ARM_LABEL:+${ARM_LABEL}_}.*\.jsonl$" || true; } | head -n 1 \
    | sed 's#^#app_flutter/debug_captures/#'
}

# Copy a phone file here byte-exact: exec-out + dd, stderr silenced (the
# proven way to get an app-private file off the phone).
# Verified against the file's size on the phone and retried: on 2026-09-18 a
# single exec-out returned 14 rows of a 29-row, 343,002-byte file right after
# the phone reconnected, and `status` reported 14/40.
fetch() {
  local want got tmp
  want="$("${ADB[@]}" shell "run-as $PKG stat -c %s $1" | tr -d '\r')"
  tmp="$(mktemp)"
  for _ in 1 2 3 4 5; do
    "${ADB[@]}" exec-out "run-as $PKG dd if=$1 2>/dev/null" > "$tmp"
    got="$(stat -c %s "$tmp")"
    if [ -n "$want" ] && [ "$got" = "$want" ]; then cat "$tmp"; rm -f "$tmp"; return 0; fi
    sleep 2
  done
  rm -f "$tmp"
  echo "fetch: got $got bytes, phone has $want" >&2
  return 1
}

case "$STEP" in
  build)
    cd "$HERE"
    # BACKEND and ACTIVATION pass through to the arm screen, which ABORTS if
    # it asks for the GPU and gets CPU. Default empty = CPU, the app's default.
    #   BACKEND=gpu ACTIVATION=float32 tool/phone_multipass_arm.sh build
    flutter build apk --debug \
      --dart-define=START_ROUTE=/harness-arm --dart-define=AUTORUN=1 \
      --dart-define=BACKEND="${BACKEND:-}" \
      --dart-define=ACTIVATION="${ACTIVATION:-}" \
      --dart-define=NOTE_TYPE="$NOTE_TYPE" \
      --dart-define=CASE_PREFIX="$CASE_PREFIX" \
      --dart-define=ARM_LABEL="${ARM_LABEL:-}"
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
    cd "$THALAMUS" && harness/score_multipass_arm.sh "phone_$ARM" "$CASES"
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
