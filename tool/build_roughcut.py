#!/usr/bin/env python3
"""Assemble the V1 privacy rough cut from take-6 footage + verified narration.

Timeline sources:
  video  demo_recordings/take06_20260728_130200.mp4  (scrcpy, 1272x2772)
  live   demo_recordings/take06_audio.wav            (Arctis, room voice)
  vo     demo_recordings/narration/*.wav             (verified passes)

The live recording and the video are independent captures. tool/av_sync.py
recovered the Rec tap at 112.10s in the Arctis file against video t=77.00,
so `audio_t = video_t + AUDIO_LEAD`. Every time in EDL below is VIDEO time.

Narration clip in/out points come from demo_recordings/narration/NOTES.md and
TRANSCRIPT_REVIEW.md (the graded best-pass picks), except the honesty beat,
which is the 2026-07-28 conditional re-record for take 6.

Writes a step log to disk incrementally. Usage:
    python3 tool/build_roughcut.py [--dry-run]
"""

import argparse
import subprocess
import sys
from pathlib import Path
from typing import List, NamedTuple

REPO = Path(__file__).resolve().parent.parent
REC_DIR = REPO / 'demo_recordings'
VO_DIR = REC_DIR / 'narration'
WORK = REC_DIR / 'roughcut_work'

VIDEO = REC_DIR / 'take06_20260728_130200.mp4'
LIVE = REC_DIR / 'take06_audio.wav'
OUT = REC_DIR / 'v1_roughcut_take06.mp4'

AUDIO_LEAD = 35.10  # audio_t = video_t + AUDIO_LEAD  (from tool/av_sync.py)

CUT_IN = 68.0
CUT_OUT = 378.0

# The live bed exists ONLY during the read. Before Rec the Arctis boom mic
# (a couple of finger-widths from the mouth) picks up setup handling, breath
# and mouth noise at -17..-35 dBFS with peaks to -2.0 — it sounds like eating
# under the narration. It is also why loudnorm must be measured on the read
# window alone: run over the whole file it BOOSTS that noise.
READ_IN = 77.0   # Rec tap
READ_OUT = 212.0  # Stop

# Verified beats in video time (encounter metadata + frame checks):
#   77.0 Rec tap | 212.0 Stop | 218.9 Generate | 324.2 note complete
#   ~330 duplicate-guard snackbar | 339.5 note reveal | 369.8 Save


class Clip(NamedTuple):
    """One narration clip placed on the timeline."""

    name: str
    src: Path
    start: float  # seconds into the source wav
    end: float
    at: float  # video time where it should begin


# Every in/out below is snapped to a MEASURED silence boundary from
# tool/speech_check.py (--threshold -45 --merge-gap 0.35), not to whisper's
# segment times: whisper's boundaries drift and cost us a clipped "be" on
# the stakes line and a mid-sentence entry on colors in the first build.
EDL: List[Clip] = [
    # ---- OPEN (9s of home screen, not 49) ----
    Clip('hook', VO_DIR / 'privacy_60s.wav', 257.60, 262.20, 69.0),
    Clip('realconvo', VO_DIR / 'privacy_60s.wav', 199.50, 203.20, 74.2),
    # ---- OVER THE EARLY READ: describes the transcript streaming on screen ----
    Clip('ondevice', VO_DIR / 'privacy_60s.wav', 204.00, 209.20, 88.0),
    Clip('airplane', VO_DIR / 'privacy_60s.wav', 209.80, 211.95, 94.5),
    # ---- GENERATION GAP (218.9 -> 339.5): transcript is on screen ----
    Clip('colors', VO_DIR / 'privacy_3min_additions.wav', 507.60, 519.20, 222.0),
    Clip('stakes', VO_DIR / 'privacy_3min_additions.wav', 160.80, 181.90, 236.0),
    Clip('honesty', VO_DIR / 'honesty_beat_v2.wav', 361.80, 399.20, 260.0),
    Clip('howitworks', VO_DIR / 'privacy_3min_additions.wav', 320.60, 351.80, 301.0),
    # ---- NOTE REVEAL (339.5) + MDM PANEL: each line lands on what's visible ----
    Clip('note_arrives', VO_DIR / 'privacy_60s.wav', 212.55, 220.20, 340.0),
    Clip('every_number', VO_DIR / 'privacy_60s.wav', 220.55, 222.70, 348.5),
    Clip('bp_152', VO_DIR / 'privacy_60s.wav', 223.55, 230.20, 351.5),
    Clip('billing', VO_DIR / 'privacy_60s.wav', 230.80, 236.45, 359.5),
    Clip('closer', VO_DIR / 'privacy_60s.wav', 237.80, 241.20, 366.5),
    # CTA intentionally omitted: variant still undecided (privacy A/B/C).
    # The ~8s tail after the closer is where it drops in.
]

NARRATION_LUFS = -16.0
LIVE_LUFS = -23.0
DUCK_THRESHOLD = 0.05
DUCK_RATIO = 8


def run(cmd: List[str], log_fh, dry: bool) -> None:
    """Run a command, logging it and its status incrementally."""
    log_fh.write(f'$ {" ".join(str(c) for c in cmd)}\n')
    log_fh.flush()
    print(f'$ {" ".join(str(c) for c in cmd)}', flush=True)
    if dry:
        return
    proc = subprocess.run(cmd, capture_output=True, text=True)
    tail = proc.stderr.strip().splitlines()[-1:] if proc.stderr else ['']
    log_fh.write(f'  exit={proc.returncode}  {tail[0][:160]}\n')
    log_fh.flush()
    print(f'  exit={proc.returncode}', flush=True)
    if proc.returncode != 0:
        log_fh.write(proc.stderr[-4000:] + '\n')
        log_fh.flush()
        raise SystemExit(f'FAILED: {" ".join(str(c) for c in cmd)}')


def main() -> int:
    """Extract clips, build the narration bus, duck the live audio, mux."""
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--dry-run', action='store_true')
    args = parser.parse_args()

    for src in (VIDEO, LIVE):
        if not src.exists():
            print(f'MISSING: {src}', flush=True)
            return 2

    WORK.mkdir(parents=True, exist_ok=True)
    log_path = WORK / 'build_log.txt'
    log_fh = open(log_path, 'w')
    log_fh.write(f'rough cut build\ncut {CUT_IN}-{CUT_OUT} video s\n')
    log_fh.flush()

    duration = CUT_OUT - CUT_IN

    # 1. Narration clips, loudness-normalised individually.
    clip_paths = []
    for clip in EDL:
        if not clip.src.exists():
            print(f'MISSING narration source: {clip.src}', flush=True)
            return 2
        dest = WORK / f'vo_{clip.name}.wav'
        run([
            'ffmpeg', '-y', '-ss', f'{clip.start:.3f}', '-to', f'{clip.end:.3f}',
            '-i', str(clip.src),
            '-af', f'loudnorm=I={NARRATION_LUFS}:TP=-1.5:LRA=11,'
                   f'afade=t=in:st=0:d=0.15,'
                   f'afade=t=out:st={clip.end - clip.start - 0.25:.3f}:d=0.25',
            '-ar', '48000', '-ac', '2', str(dest),
        ], log_fh, args.dry_run)
        clip_paths.append((clip, dest))
        print(f'  clip {clip.name}: {clip.end - clip.start:.1f}s @ video '
              f'{clip.at:.1f}s', flush=True)

    # 2. Live room audio — ONLY the read, normalised on the read, then delayed
    #    into place and padded with silence. Everything outside [READ_IN,
    #    READ_OUT] is pre-Rec setup noise or post-Save handling: dead air we
    #    must not lay under narration.
    read_len = READ_OUT - READ_IN
    read_delay_ms = int(round((READ_IN - CUT_IN) * 1000))
    live_cut = WORK / 'live_cut.wav'
    run([
        'ffmpeg', '-y', '-ss', f'{READ_IN + AUDIO_LEAD:.3f}',
        '-t', f'{read_len:.3f}', '-i', str(LIVE),
        # No adelay/atrim here: atrim+asetpts silently DISCARD adelay's leading
        # silence (it shifts PTS, and the trim then re-bases to 0), which put
        # the read 9s early. The delay is applied in the final mix instead.
        '-af', f'loudnorm=I={LIVE_LUFS}:TP=-2.0:LRA=11,'
               f'afade=t=in:st=0:d=0.4,'
               f'afade=t=out:st={read_len - 0.6:.3f}:d=0.6',
        '-ar', '48000', '-ac', '2', str(live_cut),
    ], log_fh, args.dry_run)

    # 3. Narration bus: delay each clip to its slot, mix, pad to full length.
    inputs: List[str] = []
    for _, path in clip_paths:
        inputs += ['-i', str(path)]
    parts = []
    for idx, (clip, _) in enumerate(clip_paths):
        delay_ms = int(round((clip.at - CUT_IN) * 1000))
        parts.append(f'[{idx}:a]adelay={delay_ms}|{delay_ms}[d{idx}]')
    mix_in = ''.join(f'[d{i}]' for i in range(len(clip_paths)))
    parts.append(
        f'{mix_in}amix=inputs={len(clip_paths)}:normalize=0:dropout_transition=0'
        f'[vomix]'
    )
    parts.append(f'[vomix]apad,atrim=0:{duration:.3f},asetpts=N/SR/TB[vo]')
    vo_bus = WORK / 'narration_bus.wav'
    run(['ffmpeg', '-y'] + inputs + [
        '-filter_complex', ';'.join(parts), '-map', '[vo]',
        '-ar', '48000', '-ac', '2', str(vo_bus),
    ], log_fh, args.dry_run)

    # 4. Duck the live bed under narration, mix, mux with the trimmed video.
    filt = (
        f'[1:a]adelay={read_delay_ms}|{read_delay_ms}[bed];'
        f'[bed][2:a]sidechaincompress=threshold={DUCK_THRESHOLD}:'
        f'ratio={DUCK_RATIO}:attack=20:release=400[ducked];'
        f'[ducked][2:a]amix=inputs=2:normalize=0:dropout_transition=0,'
        # level=disabled: alimiter's auto level (on by default) scales the
        # output back up to 0 dBFS, so the 0.8 limit never held and the AAC
        # decode clipped (85 full-scale samples in the take-14 cut, 2026-10-17).
        f'alimiter=limit=0.8:level=disabled[aout]'  # ~-1.9 dBFS
    )
    run([
        'ffmpeg', '-y',
        # OUTPUT-side seek (-ss AFTER -i). scrcpy writes long GOPs, and an
        # input-side -ss lands on the preceding keyframe and keeps the
        # pre-roll: CUT_IN=68 actually started at ~58, putting the whole
        # video track 10s behind the audio for the entire cut.
        '-i', str(VIDEO), '-ss', f'{CUT_IN:.3f}',
        '-i', str(live_cut), '-i', str(vo_bus),
        '-filter_complex', filt,
        '-map', '0:v', '-map', '[aout]',
        # Output-side -t as well: scrcpy's variable frame rate makes the
        # input-side trim overshoot, which left a silent black tail.
        '-t', f'{duration:.3f}',
        '-c:v', 'libx264', '-preset', 'medium', '-crf', '20',
        '-pix_fmt', 'yuv420p', '-c:a', 'aac', '-b:a', '192k',
        '-movflags', '+faststart', str(OUT),
    ], log_fh, args.dry_run)

    log_fh.write(f'done -> {OUT}\n')
    log_fh.close()
    print(f'\nlog -> {log_path}', flush=True)
    print(f'OUTPUT -> {OUT}', flush=True)
    return 0


if __name__ == '__main__':
    sys.exit(main())
