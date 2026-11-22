#!/bin/bash
# Pre-generation memory health check for the sensorium phone.
#
# Answers "will Gemma generation crawl?" in ~10s. Run before demos/takes.
# Background: 2026-07-20 — background pressure paged Gemma's weights to
# flash mid-generation (8.7GB swap used, 62% iowait, ~1 token/11s).
# Generation working set is ~5GB (E4B litertlm + ASR isolates).
#
# Usage:
#   tool/phone_memcheck.sh [serial]          # snapshot + verdict
#   tool/phone_memcheck.sh [serial] --watch  # sample iowait/swap every 5s
#                                            # (run DURING generation; a
#                                            # healthy run shows iow ~0)
set -u
SERIAL="${1:-${ANDROID_SERIAL:?pass the device serial or set ANDROID_SERIAL}}"
ADB=(adb -s "$SERIAL")

"${ADB[@]}" get-state >/dev/null 2>&1 || { echo "ERROR: $SERIAL not connected"; exit 1; }

read -r AVAIL SWAPFREE SWAPTOTAL <<< "$("${ADB[@]}" shell \
  "awk '/MemAvailable/{a=\$2} /SwapFree/{f=\$2} /SwapTotal/{t=\$2} END{print a, f, t}' /proc/meminfo")"
AVAIL_GB=$((AVAIL / 1048576))
SWAP_USED_GB=$(( (SWAPTOTAL - SWAPFREE) / 1048576 ))

echo "MemAvailable: ${AVAIL_GB}GB   Swap in use: ${SWAP_USED_GB}GB"
if [ "$AVAIL_GB" -ge 6 ] && [ "$SWAP_USED_GB" -le 2 ]; then
    echo "VERDICT: OK — comfortable headroom for generation."
elif [ "$AVAIL_GB" -ge 4 ]; then
    echo "VERDICT: TIGHT — generation will fit but has little margin."
    echo "  Consider: adb -s $SERIAL shell am kill-all   (clears cached apps; nothing is lost)"
else
    echo "VERDICT: AT RISK — below the ~5GB working set; expect paging/crawl."
    echo "  Fix: adb -s $SERIAL shell am kill-all, or reboot the phone (also clears swap)."
fi

echo
echo "Top memory holders:"
"${ADB[@]}" shell dumpsys meminfo 2>/dev/null | sed -n '/Total RSS by process/,+8p'

if [ "${2:-}" = "--watch" ]; then
    echo
    echo "Sampling every 5s (Ctrl-C to stop). During generation: iow% near 0"
    echo "= healthy; sustained high iow% + falling SwapFree = paging stall."
    while true; do
        "${ADB[@]}" shell \
          "top -b -n 1 2>/dev/null | grep -m1 'cpu' ; awk '/MemAvailable/{printf \"  MemAvail %dMB  \", \$2/1024} /SwapFree/{printf \"SwapFree %dMB\n\", \$2/1024}' /proc/meminfo"
        sleep 5
    done
fi
