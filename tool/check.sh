#!/bin/bash
# The gate. CI runs this file, so "it passed locally" and "it passed in CI"
# cannot mean two different things.
#
# Each step's real exit code gates the next: no pipes, because a pipeline
# reports the LAST command's status and `| tail` succeeds whether the check
# passed or failed.
set -euo pipefail

cd "$(dirname "$0")/.."
fail=0

step() {
  echo "=== $1"
  shift
  if "$@"; then
    echo "    ok"
  else
    echo "    FAILED: $*"
    fail=1
  fi
}

# Formatting is checked, never applied: a gate that rewrites the tree makes
# the working copy differ from what was tested.
step "dart format (check only)" \
  dart format --output=none --set-exit-if-changed lib test

# very_good_analysis plus strict-casts/inference/raw-types. Zero warnings.
step "flutter analyze" flutter analyze

# The WHOLE suite, no file argument: a named-file run is for iterating and is
# never the number reported.
step "flutter test" flutter test

# The app's note types must match the harness's byte for byte, or Linux and
# the phone are running different prompts. Skipped when thalamus is not
# checked out beside this repo, which is the case in CI.
if [ -d ../thalamus/harness/tests ]; then
  step "note type parity" \
    python3 -m unittest discover -s ../thalamus/harness/tests \
    -p 'test_note_types_parity.py'
else
  echo "=== note type parity"
  echo "    skipped: no ../thalamus checkout"
fi

if [ "$fail" -ne 0 ]; then
  echo "CHECK FAILED"
  exit 1
fi
echo "CHECK PASSED"
