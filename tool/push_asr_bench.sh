#!/bin/bash
# Put the /asr-bench bundle (tool/build_asr_bench.py) into the app's
# documents folder, replacing any earlier one. Needs a debuggable build
# (run-as); app storage is not writable by adb directly, so the tar goes to
# /data/local/tmp and is unpacked through run-as.
#
# Usage: tool/push_asr_bench.sh <serial> <asr_bench.tar>
set -euo pipefail
SERIAL="$1"
TAR="$2"
PACKAGE="ai.graiai.sensorium"
ADB=(adb -s "$SERIAL")
"${ADB[@]}" push "$TAR" /data/local/tmp/asr_bench.tar
"${ADB[@]}" shell "run-as $PACKAGE rm -rf app_flutter/asr_bench"
"${ADB[@]}" shell "cat /data/local/tmp/asr_bench.tar | run-as $PACKAGE sh -c 'cd app_flutter && tar xf -'"
"${ADB[@]}" shell rm -f /data/local/tmp/asr_bench.tar
local_n=$(tar tf "$TAR" | grep -c '\.f32$')
device_n=$("${ADB[@]}" shell "run-as $PACKAGE ls app_flutter/asr_bench/pieces" | grep -c '\.f32' || true)
echo "pieces: local ${local_n}, device ${device_n}"
[ "$local_n" = "$device_n" ]
