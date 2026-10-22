#!/usr/bin/env python3
"""Record narration from the Arctis boom mic, refusing to run on a dead mic.

A listed source is not a working mic: with the headset off or the boom
muted, the Arctis dongle still appears in PipeWire and writes pure digital
zeros at full byte rate. Three takes were lost that way (2026-07-23,
2026-07-24, 2026-10-21, the last 6:14 of Grey reading). So:

  1. The source must be listed, at 85% gain, unmuted.
  2. Mic check: the reader says "test one two" within CHECK_S seconds. If
     fewer than CHECK_WINDOWS windows rise CHECK_OVER_FLOOR_DB above the
     room (and above SPEECH_DBFS), the recording is stopped and deleted
     and the script exits 3. Nobody reads a script into a dead mic.
  3. Every STATUS_S seconds a status line (loudest window since the last
     line) goes to <out>.status, flushed, so a monitor sees a mic that dies
     mid-take.
  4. SIGINT or SIGTERM stops ffmpeg cleanly (the WAV header is finalised).

Levels come from ffmpeg's own astats on the live stream (one RMS value per
0.25 s window, written to <out>.levels as it records).

Usage:
    python3 tool/record_narration.py demo_recordings/narration/<name>.wav
Run it in the background and stop it with kill -INT <pid>.
"""

import argparse
import re
import signal
import subprocess
import sys
import time
from pathlib import Path

SOURCE = 'alsa_input.usb-SteelSeries_SteelSeries_Arctis_7-00.mono-chat'
GAIN = '85%'  # the level every narration pass since 2026-07 used
RATE = 48000
WINDOW_SAMPLES = RATE // 4
SPEECH_DBFS = -45.0  # speech_check.py's threshold for narration
# The mic check needs real speech, not a noisy room: 2026-10-21 the room
# floor was -47 dBFS and one -40 window passed the check before Grey spoke.
CHECK_OVER_FLOOR_DB = 15.0  # above the median window so far
CHECK_WINDOWS = 3  # 0.75 s of speech
# The reader learns the recorder is running from a chat message, so the
# window has to outlast reading it: at 15 s it closed before Grey spoke and
# his whole read was lost (2026-10-21, line 6). A dead headset still
# fails here, just later.
CHECK_S = 300.0
STATUS_S = 10.0
RMS = re.compile(r'RMS_level=(-?[\d.]+|-inf)')


def levels(path: Path) -> list:
    """Every RMS window level written so far, in dBFS (-inf as -200)."""
    if not path.exists():
        return []
    out = []
    for m in RMS.finditer(path.read_text()):
        out.append(-200.0 if m.group(1) == '-inf' else float(m.group(1)))
    return out


def main() -> int:
    """Check the source, record, gate on a spoken mic check, report levels."""
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('out', type=Path)
    parser.add_argument('--check-seconds', type=float, default=CHECK_S,
                        help='how long the mic check waits for speech')
    args = parser.parse_args()
    out = args.out
    level_log = out.with_suffix('.levels')
    status = out.with_suffix('.status')

    listed = subprocess.run(['pactl', 'list', 'short', 'sources'],
                            capture_output=True, text=True, check=True).stdout
    if SOURCE not in listed:
        print(f'NO SOURCE: {SOURCE} is not listed; is the dongle plugged in?', flush=True)
        return 2
    subprocess.run(['pactl', 'set-source-volume', SOURCE, GAIN], check=True)
    subprocess.run(['pactl', 'set-source-mute', SOURCE, '0'], check=True)

    level_log.unlink(missing_ok=True)
    ff = subprocess.Popen(
        ['ffmpeg', '-nostdin', '-y', '-f', 'pulse', '-i', SOURCE,
         '-af', f'asetnsamples=n={WINDOW_SAMPLES},astats=metadata=1:reset=1,'
                f'ametadata=mode=print:key=lavfi.astats.Overall.RMS_level:direct=1:'
                f'file={level_log}',
         '-ac', '1', '-ar', str(RATE), '-c:a', 'pcm_s16le', str(out)],
        stdout=subprocess.DEVNULL, stderr=open(out.with_suffix('.ffmpeg.log'), 'w'))

    stop = {'now': False}

    def on_signal(signum, frame) -> None:
        stop['now'] = True

    signal.signal(signal.SIGINT, on_signal)
    signal.signal(signal.SIGTERM, on_signal)

    fh = status.open('w')
    print(f'RECORDING {out} (pid {ff.pid}); say "test one two" now', flush=True)
    fh.write(f'recording {out}\n')
    fh.flush()
    start = time.time()
    checked = False
    seen = 0
    next_status = start + STATUS_S
    while not stop['now'] and ff.poll() is None:
        time.sleep(0.5)
        lv = levels(level_log)
        floor = sorted(lv)[len(lv) // 2] if lv else -200.0
        bar = max(SPEECH_DBFS, floor + CHECK_OVER_FLOOR_DB)
        if not checked and sum(x > bar for x in lv) >= CHECK_WINDOWS:
            checked = True
            msg = (f'MIC CHECK PASSED at {time.time() - start:.1f}s (loudest {max(lv):.1f} dBFS, '
                   f'room {floor:.1f}, bar {bar:.1f})')
            print(msg, flush=True)
            fh.write(msg + '\n')
            fh.flush()
        if not checked and time.time() - start > args.check_seconds:
            ff.send_signal(signal.SIGINT)
            ff.wait()
            out.unlink(missing_ok=True)
            loudest = max(lv) if lv else -200.0
            msg = (f'MIC CHECK FAILED: no speech in {args.check_seconds:.0f}s (loudest {loudest:.1f} dBFS). '
                   'Headset off or boom muted. Recording deleted.')
            print(msg, flush=True)
            fh.write(msg + '\n')
            fh.close()
            return 3
        if time.time() >= next_status:
            new = lv[seen:]
            seen = len(lv)
            loud = max(new) if new else -200.0
            fh.write(f'{time.time() - start:7.1f}s loudest {loud:7.1f} dBFS'
                     f'{"  (quiet)" if loud <= SPEECH_DBFS else ""}\n')
            fh.flush()
            next_status += STATUS_S
    if ff.poll() is None:
        ff.send_signal(signal.SIGINT)
        ff.wait()
    msg = f'STOPPED after {time.time() - start:.1f}s, ffmpeg exit {ff.returncode}'
    print(msg, flush=True)
    fh.write(msg + '\n')
    fh.close()
    return 0


if __name__ == '__main__':
    sys.exit(main())
