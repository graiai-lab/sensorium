#!/bin/bash
# Copy the note-type files from the harness into the app's assets.
# They are one definition: the harness runs them on Linux, the app runs
# them on the phone. thalamus/harness/tests/test_note_types_parity.py
# fails if the two copies differ.
set -eu
HERE="$(cd "$(dirname "$0")/.." && pwd)"
SRC="$HERE/../thalamus/harness/note_types"
DST="$HERE/assets/note_types"
mkdir -p "$DST"
rm -f "$DST"/*.json
cp "$SRC"/*.json "$DST"/
ls -1 "$DST" | sed "s#^#copied #"
