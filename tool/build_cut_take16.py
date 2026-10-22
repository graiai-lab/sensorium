#!/usr/bin/env python3
"""Assemble the admission H&P cut from take-16 footage + reusable narration.

Take 16 (2026-10-21) replaces take 14: the note editor shows the note
formatted (Phase 17), streams sections in display order, never raises the
keyboard, and the A&P writes code status as 'Full code'. The script was
build_cut_take14.py; every narration line keeps the cut time it had there,
re-anchored on take 16's own beats. Take 14's numbers are in git history.

Shape (Grey, 2026-10-17): a short opener that says what the app is, Rec and the first transcript lines
in real time, the rest of the visit fast-forwarded, the last seconds of the
visit in real time, then Stop, Generate and the whole generation in real
time with the bulk of the narration over it.

Timeline sources:
  video  demo_recordings/take16_20261021_193407.mp4  (scrcpy, 1272x2772)
  visit  demo_recordings/take08_playback.wav         (the clean file the
         phone heard through the Fosi; t=0 is the paplay start)
  vo     demo_recordings/narration/admission_vo_2026-10-21*.wav  (Grey's
         reads of review/demo_script_take14.txt)

Beats in VIDEO time, every one read off frames at 10 fps (the step log's
wall times are written after uiautomator dumps and drift by up to 10 s, so
they place nothing):
  22.1 Conversation screen | 35.15 Rec (button green 35.1, red 35.2) |
  930.4 Stop (button back to Rec) | 936.6 Generate (spinner replaces the
  sparkle) | 1043.6 note done (sparkle back) | 1058.88 end of video
Playback starts 1.0 s after the Rec frame, as in take 14: tool/av_sync.py
puts the Rec tap at the same place against the visit audio in both takes
(4.10 s into the visit padded by 10 s, 85% and 86% overlap).

The script holds only lines true of THIS take: no "real conversation" (the
visit is scripted and played to the phone; a caption says so), no billing
line (MDM was not run).

Writes a step log to disk incrementally. Usage:
    python3 tool/build_cut_take16.py [--dry-run]
"""

import argparse
import re
import subprocess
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
VO = VO_DIR / 'admission_vo_2026-10-21.wav'
VO_B = VO_DIR / 'admission_vo_2026-10-21b.wav'  # lines 2, 4 re-read
VO_C = VO_DIR / 'admission_vo_2026-10-21c.wav'  # line 5, shortened wording
VO_D = VO_DIR / 'admission_vo_2026-10-21d.wav'  # line 6 re-read
WORK = REC_DIR / 'cut_take16_work'

VIDEO = REC_DIR / 'take16_20261021_193407.mp4'
VISIT = REC_DIR / 'take08_playback.wav'
OUT = REC_DIR / 'cut_take16.mp4'

PLAYBACK_AT = 36.15  # video time of VISIT t=0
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
    # into Conversation (screen changes at 22.1). The idle Conversation
    # screen 27.0-33.95 is cut: a personal text's banner covers the top of
    # the screen from 27.5 to 28.5 (Grey 2026-10-21: cut it). Rec lands at
    # 18.1 s, during the 14.5 s intro read; the visit's first words come
    # ~2.4 s after the intro ends.
    Segment('home_intro', 10.1, 27.0, 1.0, False),
    # Cut back in 1.2 s before Rec; the visit's first words land ~7 s later
    # (the playback file opens with ~4.8 s of quiet).
    Segment('open_and_first_lines', 33.95, 62.45, 1.0, True),
    # 52x (Grey 2026-10-21: 12 s of silence after line 3 at 32x was too long;
    # 52x ends the fast-forward ~1.5 s after the line).
    # Split around 665.2-671.2: a T-Mobile billing banner showing part of
    # Grey's account number (665.36-671.01, tool/find_banners.py). Grey
    # 2026-10-21: cut it. Costs 0.12 s of cut time.
    Segment('fast_forward', 62.45, 665.2, 52.0, False),
    Segment('fast_forward_2', 671.2, 901.0, 52.0, False),
    # The visit's last 14 s in real time, from "Try to get some rest
    # tonight" (playback 864.85) through "...get through this together"
    # (878.76, video 914.91), captioned: cutting in at "You're welcome"
    # did not read as the conversation (Grey 2026-10-21). After it, quiet
    # until Stop (930.4) and Generate (936.6); that stretch plays at 1.5x
    # so line 4 covers both taps with little dead air.
    Segment('visit_end', 901.0, 916.45, 1.0, True),
    Segment('stop_and_generate', 916.45, 936.6, 1.5, False),
    # Real time while narration runs over the streaming note, through the
    # end of line 7; the rest of the generation is sped up.
    Segment('generation', 936.6, 978.9, 1.0, False),
    # 32x (Grey 2026-10-21: 12 s of silence between line 7 and the reveal
    # at 8x was too long).
    Segment('generation_fast', 978.9, 1042.5, 32.0, False),
    # To the last frame: Save's snackbar, then the video ends at 1058.88.
    Segment('note_done_and_save', 1042.5, 1058.8, 1.0, False),
]

# Clip.at is VIDEO time; it is mapped through SEGMENTS to output time.
# In/out points are the measured speech blocks in narration/speech_check/
# (the same picks build_roughcut.py uses where the line is the same).
EDL: List[Clip] = [
    # Grey's 2026-10-21 re-read of review/demo_script_take14.txt, the LAST
    # take of each line (he read line 4 twice); lines 2 and 4 from his
    # second session that day (VO_B), line 5 reworded from his third (VO_C),
    # line 6 from his fourth (VO_D: one read, "With Sensorium, there's no
    # account..." 20.96-36.90 by word times). In/out points are measured
    # speech blocks (speech_check --threshold -45 --merge-gap 0.35); which
    # block is which line comes from per-window word transcripts.
    Clip('hook', VO, 98.00, 105.00, 10.1),
    Clip('intro', VO_B, 54.50, 69.50, 17.4),
    # Over the fast-forward (62.45-901.0 maps at 1/52): the transcript
    # scrolls.
    Clip('colors', VO, 138.50, 152.75, 78.45),
    # From the visit's last speech through Stop (930.4), Generate (936.6)
    # and the note streaming in section by section.
    # ~2.4 s of quiet after the visit's last words (Grey 2026-10-21).
    Clip('stakes', VO_B, 90.00, 102.50, 917.45),
    Clip('howitworks', VO_C, 366.25, 376.75, 938.7),
    Clip('no_vendor', VO_D, 20.75, 37.25, 950.4),
    Clip('why_this_model', VO, 255.25, 265.00, 968.1),
    Clip('reveal', VO, 271.25, 279.50, 1043.6),
    Clip('closer', VO, 284.50, 289.00, 1052.6),
]

CAPTIONS = [  # (video start, video end, text)
    (33.95, 62.45, 'Scripted visit, played to the phone'),
    (62.45, 901.0, 'Visit fast-forwarded 52x'),
    (901.0, 915.05, 'Back to the visit, real time'),
    (916.45, 936.6, 'Sped up 1.5x'),
    (978.9, 1042.5, 'Generation sped up 32x'),
]

NARRATION_LUFS = -16.0
VISIT_CEILING = 0.79  # -2 dBFS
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

def lufs(path: Path, start: float = 0.0, length: float = 0.0) -> float:
    """Integrated loudness (EBU R128) of a file, or of one window of it."""
    window = ['-ss', f'{start:.3f}', '-t', f'{length:.3f}'] if length else []
    proc = subprocess.run(['ffmpeg', '-hide_banner', *window, '-i', str(path),
                           '-af', 'ebur128', '-f', 'null', '-'],
                          capture_output=True, text=True, check=True)
    return float(re.findall(r'I:\s+(-?[\d.]+) LUFS', proc.stderr)[-1])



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
    log_fh.write(f'take16 cut, {duration:.2f} s\n')
    log_fh.flush()
    print(f'cut length {duration:.1f} s', flush=True)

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

    # 2. Visit audio for the real-time segments only, matched to the
    #    narration's measured loudness (Grey 2026-10-19: equally loud).
    #    loudnorm cannot get there: the visit's peaks sit 20 dB above its
    #    loudness, so its true-peak ceiling stalled it at -21 LUFS against
    #    the narration's -17. Gain to the target, then a limiter at -2 dBFS;
    #    the limiter costs loudness, so one measured correction pass.
    #    Delays go in the final mix (adelay before atrim+asetpts loses the
    #    lead silence; see build_roughcut.py).
    target = (sum(lufs(p) for _, p in clip_paths) / len(clip_paths)
              if not args.dry_run else NARRATION_LUFS)
    print(f'  visit target {target:.1f} LUFS (narration mean)', flush=True)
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
        gain = target - (lufs(VISIT, v_in - PLAYBACK_AT, length)
                         if not args.dry_run else target)
        for _ in range(2):
            run([
                'ffmpeg', '-y', '-ss', f'{v_in - PLAYBACK_AT:.3f}', '-t', f'{length:.3f}',
                '-i', str(VISIT),
                '-af', f'volume={gain:.2f}dB,'
                       f'alimiter=limit={VISIT_CEILING}:attack=5:release=50:level=disabled,'
                       f'afade=t=in:st=0:d=0.4,'
                       f'afade=t=out:st={length - 0.6:.3f}:d=0.6',
                '-ar', '48000', '-ac', '2', str(dest),
            ], log_fh, args.dry_run)
            if args.dry_run:
                break
            gain += target - lufs(dest)
        got = lufs(dest) if not args.dry_run else target
        visit_parts.append((out_time(v_in), dest))
        msg = f'  visit {seg.name}: {length:.1f}s @ cut {out_time(v_in):.1f}s, {got:.1f} LUFS'
        log_fh.write(msg + '\n')
        log_fh.flush()
        print(msg, flush=True)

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

    # The smaller copy for sharing, 720 wide, audio untouched.
    small = OUT.with_name(OUT.stem + '_720.mp4')
    run(['ffmpeg', '-y', '-i', str(OUT), '-vf', 'scale=720:-2',
         '-c:v', 'libx264', '-preset', 'medium', '-crf', '23',
         '-pix_fmt', 'yuv420p', '-c:a', 'copy', '-movflags', '+faststart',
         str(small)], log_fh, args.dry_run)

    # Landscape 1920x1080, the phone centred: a vertical video under 3 min
    # uploads to YouTube as a Short.
    wide = OUT.with_name(OUT.stem + '_1080p_landscape.mp4')
    run(['ffmpeg', '-y', '-i', str(OUT),
         '-vf', 'scale=-2:1080,pad=1920:1080:(ow-iw)/2:0:color=0x111614',
         '-c:v', 'libx264', '-preset', 'medium', '-crf', '18',
         '-pix_fmt', 'yuv420p', '-c:a', 'copy', '-movflags', '+faststart',
         str(wide)], log_fh, args.dry_run)

    log_fh.write(f'done -> {OUT}, {small}, {wide}\n')
    log_fh.close()
    print(f'\nlog -> {log_path}', flush=True)
    print(f'OUTPUT -> {OUT}', flush=True)
    return 0


if __name__ == '__main__':
    sys.exit(main())
