#!/bin/bash
# Sample sensorium's memory on a phone every 2 s, for checks that need finer
# timing than tool/watch_asr_bench.sh's 30 s meminfo (a Gemma close takes ~1 s).
# Appends one tab-separated line per sample to <out.tsv>: phone time, app pid,
# app VmRSS kB, app VmSwap kB, MemAvailable kB, SwapFree kB. An empty pid and
# "-" mean the app was not running. Runs until killed.
# Used for the OnePlus 15 sim check of 2026-12-13
# (ossicles harness/phone/oneplus15_sim_gemma_close_2026-12-13_mem.tsv).
#
# Usage: tool/sample_app_mem.sh <serial> <out.tsv>
set -uo pipefail
SERIAL="$1"
OUT="$2"
A=(adb -s "$SERIAL")
echo -e "time\tpid\tVmRSS_kB\tVmSwap_kB\tMemAvailable_kB\tSwapFree_kB" >> "$OUT"
while true; do
  line=$("${A[@]}" shell 'p=$(pidof ai.graiai.sensorium); t=$(date +%H:%M:%S); if [ -n "$p" ]; then r=$(grep VmRSS /proc/$p/status | tr -s " " | cut -d" " -f2); s=$(grep VmSwap /proc/$p/status | tr -s " " | cut -d" " -f2); else r=-; s=-; fi; a=$(grep MemAvailable /proc/meminfo | tr -s " " | cut -d" " -f2); f=$(grep SwapFree /proc/meminfo | tr -s " " | cut -d" " -f2); echo "$t	$p	$r	$s	$a	$f"' 2>/dev/null | tr -d '\r')
  [ -n "$line" ] && echo "$line" >> "$OUT"
  sleep 2
done
