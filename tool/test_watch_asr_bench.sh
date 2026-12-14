#!/bin/bash
# Tests tool/watch_asr_bench.sh's end-of-run detection against a stub adb.
#   1. An app process already running when the watch starts is force-stopped,
#      then the run's process starts: the watch must go on (2026-12-13 it
#      ended at that force-stop with "APP GONE", exit 3).
#   2. No process at the start; the run's process starts, then dies: the
#      watch must end with exit 3.
# Takes about 45 s. Usage: tool/test_watch_asr_bench.sh
set -u
WATCH="$(cd "$(dirname "$0")" && pwd)/watch_asr_bench.sh"
mkdir -p "/tmp/claude-$(id -u)"
T=$(mktemp -d -p "/tmp/claude-$(id -u)" watch_test.XXXXXX)
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin"
cat > "$T/bin/adb" <<'STUB'
#!/bin/bash
# Stub adb: the app's pid is read from $STUB/pid (empty = not running).
shift 2
case "$*" in
  logcat*) exec sleep 300 ;;
  "shell date"*) echo "12-13 10:00:00.000" ;;
  *pidof*) cat "$STUB/pid" ;;
  *"/proc/meminfo"*) printf 'MemAvailable: 5000000 kB\nSwapFree: 8000000 kB\n' ;;
  *dumpsys*) echo "TOTAL PSS: 1" ;;
  *force-stop*) echo "force-stop" >> "$STUB/actions" ;;
esac
STUB
chmod +x "$T/bin/adb"
fails=0

export STUB="$T/case1"; mkdir -p "$STUB"; echo 111 > "$STUB/pid"
PATH="$T/bin:$PATH" MAX_MIN=1 "$WATCH" SERIAL "$STUB/out" & w=$!
sleep 7; : > "$STUB/pid"; sleep 6; echo 222 > "$STUB/pid"; sleep 9
if kill -0 "$w" 2>/dev/null; then
  echo "PASS 1: a process from before the watch ends nothing"; kill "$w"; wait "$w" 2>/dev/null
else
  wait "$w"; echo "FAIL 1: watch exited $? ($(grep 'APP GONE' "$STUB/out/meminfo.txt"))"; fails=1
fi

export STUB="$T/case2"; mkdir -p "$STUB"; : > "$STUB/pid"
PATH="$T/bin:$PATH" MAX_MIN=1 "$WATCH" SERIAL "$STUB/out" & w=$!
sleep 3; echo 222 > "$STUB/pid"; sleep 6; : > "$STUB/pid"; sleep 9
if kill -0 "$w" 2>/dev/null; then
  echo "FAIL 2: watch still running after the run's process died"; kill "$w"; wait "$w" 2>/dev/null; fails=1
else
  wait "$w"; rc=$?
  if [ "$rc" = 3 ]; then echo "PASS 2: the run's process dying ends the watch (exit 3)"
  else echo "FAIL 2: exit $rc, expected 3"; fails=1; fi
fi
exit "$fails"
