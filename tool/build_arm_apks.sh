#!/bin/bash
# Build every APK a tool/phone_arm_chain.sh plan names, each from the git ref
# in the plan's 8th column, so the chain can run unattended.
#
# Each ref is checked out in a worktree beside this repo
# (../sensorium-build-<ref>) so ../lens and ../thalamus resolve as they do
# here. The APK goes to the plan's first column; keep it out of /tmp, which a
# reboot clears (the 2026-10-21 chain lost all four APKs that way).
# BACKEND and ACTIVATION default to cpu / empty (the model's own
# activations), the app's setting since 2026-11-21; a GPU plan builds with
# BACKEND=gpu ACTIVATION=float32.
# Every step is a line in LOG. Usage:
#   LOG=<file> [BACKEND=gpu ACTIVATION=float32] tool/build_arm_apks.sh <plan-file>
set -u
PLAN="${1:?plan file}"
LOG="${LOG:?set LOG}"
HERE="$(cd "$(dirname "$0")/.." && pwd)"
BACKEND="${BACKEND-cpu}"
ACTIVATION="${ACTIVATION-}"
say() { echo "$(date '+%F %T') $*" >> "$LOG"; }

while read -r -u 3 apk label arm note prefix cases ncases ref; do
  [ -z "${apk:-}" ] && continue
  case "$apk" in \#*) continue ;; esac
  [ -z "${ref:-}" ] && { say "$arm: no git ref in column 8; skipping"; continue; }
  tree="$HERE/../sensorium-build-$ref"
  if [ ! -d "$tree" ]; then
    git -C "$HERE" worktree add --detach "$tree" "$ref" >> "$LOG" 2>&1 \
      || { say "$arm: worktree for $ref FAILED"; continue; }
  fi
  say "BUILD $arm ($label, $note, $prefix) from $ref, backend ${BACKEND:-cpu} activation ${ACTIVATION:-default}"
  (cd "$tree" && flutter pub get >> "$LOG" 2>&1 \
    && BACKEND="$BACKEND" ACTIVATION="$ACTIVATION" ARM_LABEL="$label" ARM="$arm" \
       NOTE_TYPE="$note" CASE_PREFIX="$prefix" CASES="$cases" \
       tool/phone_multipass_arm.sh build >> "$LOG" 2>&1) \
    || { say "$arm: BUILD FAILED"; continue; }
  mkdir -p "$(dirname "$apk")"
  cp "$tree/build/app/outputs/flutter-apk/app-debug.apk" "$apk"
  say "$arm: $(stat -c %s "$apk") bytes -> $apk"
done 3< "$PLAN"
say "BUILDS DONE"
