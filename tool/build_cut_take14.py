#!/usr/bin/env python3
"""Assemble the admission H&P cut from take-14 footage + reusable narration.

Shape (Grey, 2026-10-17): a short opener that says what the app is, Rec and the first transcript lines
in real time, the rest of the visit fast-forwarded, the last seconds of the
visit in real time, then Stop, Generate and the whole generation in real
time with the bulk of the narration over it.

Timeline sources:
  video  demo_recordings/take14_20261017_231609.mp4  (scrcpy, 1272x2772)
  visit  demo_recordings/take08_playback.wav         (the clean file the
         phone heard through the Fosi; t=0 is the paplay start)
  vo     demo_recordings/narration/*.wav             (take-6 era passes)

Beats in VIDEO time. Rec and Stop/Generate were read off frames (Rec button
green at 34.5, red at 35.0); the rest come from take14_steps.log wall times
with video t = wall - 23:16:13.46 (fixed by the Rec frame):
  34.7 Rec | 35.7 playback starts | 920.3 playback ends | 927.8 Stop |
  934.2 Generate | 1052.6 note done | 1060.0 Save

Only narration lines true of THIS take are used: no "follow-up note", no
"real conversation" (this visit is scripted and played to the phone; a
caption says so), no billing line (MDM was not run). The reveal line for an
admission note does not exist yet; its slot is NEW_LINES below.

Writes a step log to disk incrementally. Usage:
    python3 tool/build_cut_take14.py [--dry-run]
"""

import argparse
import sys
from pathlib import Path
from typing import List
from typing import NamedTuple

sys.path.insert(0, str(Path(__file__).resolve().parent))
from build_roughcut import Clip  # noqa: E402
from build_roughcut import run  # noqa: E402

REPO = Path(__file__).resolve().parent.parent
REC_DIR = REPO / 'demo_recordings'
VO_DIR = REC_DIR / 'narration'
WORK = REC_DIR / 'cut_take14_work'

VIDEO = REC_DIR / 'take14_20261017_231609.mp4'
VISIT = REC_DIR / 'take08_playback.wav'
OUT = REC_DIR / 'cut_take14.mp4'

PLAYBACK_AT = 35.7  # video time of VISIT t=0
FONT = '/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf'
FPS = 30


class Segment(NamedTuple):
    """A stretch of source video and the speed it plays at."""

    name: str
    start: float  # video time
    end: float
    speed: float
    visit_audio: bool  # lay the visit under it (real-time segments only)


SEGMENTS: List[Segment] = [
    # The opener (Grey, 2026-10-18: say what the app is before recording):
    # hook and intro over the home screen's four mode tiles, through the tap
    # into Conversation at 22.1. The idle Conversation screen 22.6-33.5 is
    # cut, so Rec lands at 17.0 s (Grey: intro ends, a few seconds of quiet,
    # then the visit).
    Segment('home_intro', 6.8, 22.6, 1.0, False),
    # Cut back in 1.2 s before Rec; the visit's first words land ~7 s later
    # (the playback file opens with ~4.8 s of quiet).
    Segment('open_and_first_lines', 33.5, 62.0, 1.0, True),
    Segment('fast_forward', 62.0, 912.0, 32.0, False),
    # Real time while narration runs over the streaming note.
    Segment('visit_end_and_generation', 912.0, 1010.0, 1.0, True),
    # No narration recorded for 1010-1050 yet; sped up rather than silent.
    Segment('generation_fast', 1010.0, 1050.0, 8.0, False),
    Segment('note_done_and_save', 1050.0, 1064.0, 1.0, False),
]

# Clip.at is VIDEO time; it is mapped through SEGMENTS to output time.
# In/out points are the measured speech blocks in narration/speech_check/
# (the same picks build_roughcut.py uses where the line is the same).
EDL: List[Clip] = [
    Clip('hook', VO_DIR / 'privacy_60s.wav', 257.60, 262.20, 6.8),
    # Over the fast-forward (62-912 maps at 1/32): the transcript scrolls.
    Clip('colors', VO_DIR / 'privacy_3min_additions.wav', 507.60, 519.20, 78.0),
    Clip('ondevice', VO_DIR / 'privacy_60s.wav', 204.00, 209.20, 478.0),
    Clip('airplane', VO_DIR / 'privacy_60s.wav', 209.80, 211.95, 670.0),
    # From the visit's last words (920.3) through Stop (927.8), Generate
    # (934.2) and the note streaming in section by section.
    Clip('stakes', VO_DIR / 'privacy_3min_additions.wav', 160.80, 181.90, 921.0),
    Clip('howitworks', VO_DIR / 'privacy_3min_additions.wav', 320.60, 339.60, 943.0),
    Clip('nothing_leaves', VO_DIR / 'privacy_3min_additions.wav', 346.30, 351.80, 963.0),
    Clip('vendor', VO_DIR / 'privacy_90s_additions.wav', 127.30, 152.95, 969.5),
    Clip('dozen_models', VO_DIR / 'privacy_3min_additions.wav', 302.30, 312.45, 996.0),
    Clip('every_number', VO_DIR / 'privacy_60s.wav', 220.55, 222.70, 1007.0),
    Clip('closer', VO_DIR / 'privacy_60s.wav', 237.80, 241.20, 1054.0),
]

# Lines Grey has not recorded yet; their slots stay silent in this build.
NEW_LINES = [
    (11.8, 'This is Sensorium, on an ordinary Android phone. It writes a note '
          'from a recorded visit, from dictation, or from changes you dictate '
          'to a note you already have. It also gives feedback after a '
          'simulated code.'),
    (1052.6, "There it is: a complete admission history and physical, "
             "from history to plan, and the vitals and troponins are the ones "
             'that were said.'),
]

CAPTIONS = [  # (video start, video end, text)
    (33.5, 62.0, 'Scripted visit, played to the phone'),
    (62.0, 912.0, 'Visit fast-forwarded 32x'),
    (1010.0, 1050.0, 'Generation sped up 8x'),
]

NARRATION_LUFS = -16.0
VISIT_LUFS = -23.0
DUCK_THRESHOLD = 0.05
DUCK_RATIO = 8


def out_time(video_t: float) -> float:
    """Map a video time to its time in the cut."""
    acc = 0.0
    for seg in SEGMENTS:
        if seg.start <= video_t < seg.end:
            return acc + (video_t - seg.start) / seg.speed
        acc += (seg.end - seg.start) / seg.speed
    raise ValueError(f'video time {video_t} is outside every segment')


def total_length() -> float:
    """Length of the cut in seconds."""
    return sum((s.end - s.start) / s.speed for s in SEGMENTS)


def main() -> int:
    """Cut and retime the video, build the narration and visit beds, mux."""
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--dry-run', action='store_true')
    args = parser.parse_args()

    for src in [VIDEO, VISIT] + [c.src for c in EDL]:
        if not src.exists():
            print(f'MISSING: {src}', flush=True)
            return 2

    WORK.mkdir(parents=True, exist_ok=True)
    log_path = WORK / 'build_log.txt'
    log_fh = open(log_path, 'w')
    duration = total_length()
    log_fh.write(f'take14 cut, {duration:.2f} s\n')
    log_fh.flush()
    print(f'cut length {duration:.1f} s', flush=True)
    for at, text in NEW_LINES:
        msg = f'  UNRECORDED slot @ video {at:.1f} (cut {out_time(at):.1f}): {text}'
        log_fh.write(msg + '\n')
        print(msg, flush=True)

    # 1. Narration clips, loudness-normalised individually.
    clip_paths = []
    for clip in EDL:
        dest = WORK / f'vo_{clip.name}.wav'
        run([
            'ffmpeg', '-y', '-ss', f'{clip.start:.3f}', '-to', f'{clip.end:.3f}',
            '-i', str(clip.src),
            '-af', f'loudnorm=I={NARRATION_LUFS}:TP=-1.5:LRA=11,'
                   f'afade=t=in:st=0:d=0.15,'
                   f'afade=t=out:st={clip.end - clip.start - 0.25:.3f}:d=0.25',
            '-ar', '48000', '-ac', '2', str(dest),
        ], log_fh, args.dry_run)
        at = out_time(clip.at)
        clip_paths.append((at, dest))
        print(f'  clip {clip.name}: {clip.end - clip.start:.1f}s @ cut {at:.1f}s',
              flush=True)

    # 2. Visit audio for the real-time segments only, each normalised on its
    #    own window. Delays go in the final mix (adelay before atrim+asetpts
    #    loses the lead silence; see build_roughcut.py).
    visit_parts = []
    for seg in SEGMENTS:
        if not seg.visit_audio:
            continue
        v_in = max(seg.start, PLAYBACK_AT)
        v_out = min(seg.end, PLAYBACK_AT + 884.5)
        if v_out <= v_in:
            continue
        dest = WORK / f'visit_{seg.name}.wav'
        length = v_out - v_in
        run([
            'ffmpeg', '-y', '-ss', f'{v_in - PLAYBACK_AT:.3f}', '-t', f'{length:.3f}',
            '-i', str(VISIT),
            '-af', f'loudnorm=I={VISIT_LUFS}:TP=-2.0:LRA=11,'
                   f'afade=t=in:st=0:d=0.4,'
                   f'afade=t=out:st={length - 0.6:.3f}:d=0.6',
            '-ar', '48000', '-ac', '2', str(dest),
        ], log_fh, args.dry_run)
        visit_parts.append((out_time(v_in), dest))
        print(f'  visit {seg.name}: {length:.1f}s @ cut {out_time(v_in):.1f}s',
              flush=True)

    # 3. Video: each segment rendered to its own file, retimed at a fixed
    #    frame rate. One graph that trims [0:v] three ways buffers every
    #    decoded frame the later branches have not reached: 50 GB and an OOM
    #    kill on 2026-10-17. The cut is a trim filter BEFORE setpts: an
    #    output-side -ss/-t applies to the retimed clock, and on the 32x
    #    segment it skipped past the end and wrote an empty file.
    seg_paths = []
    for i, seg in enumerate(SEGMENTS):
        dest = WORK / f'seg{i}_{seg.name}.mp4'
        pts = 'PTS-STARTPTS' if seg.speed == 1 else f'(PTS-STARTPTS)/{seg.speed}'
        run([
            'ffmpeg', '-y', '-i', str(VIDEO), '-an',
            '-vf', f'trim={seg.start}:{seg.end},setpts={pts},fps={FPS}',
            '-c:v', 'libx264', '-preset', 'medium', '-crf', '16',
            '-pix_fmt', 'yuv420p', str(dest),
        ], log_fh, args.dry_run)
        seg_paths.append(dest)
        print(f'  segment {seg.name}: {(seg.end - seg.start) / seg.speed:.1f}s',
              flush=True)
    n_seg = len(seg_paths)
    vparts = [''.join(f'[{i}:v]' for i in range(n_seg))
              + f'concat=n={n_seg}:v=1:a=0[vcat]']
    chain = '[vcat]'
    for i, (v_in, v_out, text) in enumerate(CAPTIONS):
        c_in, c_out = out_time(v_in), out_time(v_out - 1e-3)
        nxt = f'[cap{i}]'
        vparts.append(
            f"{chain}drawtext=fontfile={FONT}:text='{text}':fontsize=56:"
            f'fontcolor=white:box=1:boxcolor=black@0.6:boxborderw=24:'
            f"x=(w-text_w)/2:y=h-360:enable='between(t,{c_in:.3f},{c_out:.3f})'{nxt}")
        chain = nxt

    # 4. Audio: narration bus and visit bed, visit ducked under narration.
    inputs = []
    for path in seg_paths:
        inputs += ['-i', str(path)]
    for _, path in clip_paths + visit_parts:
        inputs += ['-i', str(path)]
    aparts = []
    n_vo = len(clip_paths)
    for idx, (at, _) in enumerate(clip_paths + visit_parts, start=n_seg):
        ms = int(round(at * 1000))
        aparts.append(f'[{idx}:a]adelay={ms}|{ms}[d{idx}]')
    vo_in = ''.join(f'[d{i}]' for i in range(n_seg, n_seg + n_vo))
    bed_in = ''.join(f'[d{i}]' for i in range(n_seg + n_vo,
                                              n_seg + n_vo + len(visit_parts)))
    aparts.append(f'{vo_in}amix=inputs={n_vo}:normalize=0:dropout_transition=0,'
                  f'apad,atrim=0:{duration:.3f},asplit=2[vo][vokey]')
    aparts.append(f'{bed_in}amix=inputs={len(visit_parts)}:normalize=0:'
                  f'dropout_transition=0,apad,atrim=0:{duration:.3f}[bed]')
    aparts.append(f'[bed][vokey]sidechaincompress=threshold={DUCK_THRESHOLD}:'
                  f'ratio={DUCK_RATIO}:attack=20:release=400[ducked]')
    aparts.append('[ducked][vo]amix=inputs=2:normalize=0:dropout_transition=0,'
                  'alimiter=limit=0.8:level=disabled[aout]')  # level: see build_roughcut.py

    run(['ffmpeg', '-y'] + inputs + [
        '-filter_complex', ';'.join(vparts + aparts),
        '-map', chain, '-map', '[aout]',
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
