#!/usr/bin/env python3
"""Content-verify a recorded WAV: is there actual SPEECH in this file?

Duration, file size, and growth rate are worthless for audio — a headset that
powered off writes pure digital zeros at exactly the same byte rate as a good
take (two recordings were lost this way, 2026-07-23 and 2026-07-24). The only
valid check is per-window level analysis against an ABSOLUTE threshold.

Never use a floor-relative threshold: the Arctis hardware gate emits pure zeros
when quiet, so the measured floor reads about -200 dBFS and every window then
classifies as speech.

Two uses:
  spoken mic check  — did "test one two" land?      (expect one short block)
  post-take scan    — did the whole read land?      (expect real dynamics)

Usage:
    python3 tool/speech_check.py demo_recordings/take06_audio.wav
    python3 tool/speech_check.py <wav> --threshold -45 --window 0.5
    python3 tool/speech_check.py <wav> --expect-speech 180   # verdict gate

Writes per-window levels and detected speech blocks to disk incrementally
(one row per window, flushed every iteration) so a kill or crash still leaves
usable analysis on disk.
"""

import argparse
import sys
import wave
from pathlib import Path
from typing import List, Optional, Tuple

import numpy as np

SILENCE_DBFS = -200.0
DEFAULT_WINDOW_S = 0.25
DEFAULT_THRESHOLD_DBFS = -40.0
DEFAULT_MIN_BLOCK_S = 0.4
DEFAULT_MERGE_GAP_S = 0.5
DYNAMICS_MIN_DB = 12.0
FULL_SCALE = 32768.0


def to_dbfs(value: float) -> float:
    """Convert a linear 16-bit amplitude to dBFS, clamping digital silence."""
    if value <= 0:
        return SILENCE_DBFS
    return float(20.0 * np.log10(value / FULL_SCALE))


def fmt_time(seconds: float) -> str:
    """Format seconds as m:ss.s for cross-referencing against the editor."""
    minutes = int(seconds // 60)
    return f'{minutes}:{seconds - minutes * 60:04.1f}'


def read_windows(wav_path: Path, window_s: float):
    """Yield (index, t_start, rms_dbfs, peak_dbfs) per window, streaming."""
    with wave.open(str(wav_path), 'rb') as wav:
        n_channels = wav.getnchannels()
        sample_width = wav.getsampwidth()
        framerate = wav.getframerate()
        if sample_width != 2:
            raise ValueError(f'expected 16-bit PCM, got {sample_width * 8}-bit')
        frames_per_window = max(1, int(round(framerate * window_s)))
        index = 0
        while True:
            raw = wav.readframes(frames_per_window)
            if not raw:
                break
            samples = np.frombuffer(raw, dtype='<i2').astype(np.float64)
            if n_channels > 1:
                usable = (samples.size // n_channels) * n_channels
                samples = samples[:usable].reshape(-1, n_channels).mean(axis=1)
            if samples.size == 0:
                break
            rms = float(np.sqrt(np.mean(samples ** 2)))
            peak = float(np.max(np.abs(samples)))
            yield index, index * window_s, to_dbfs(rms), to_dbfs(peak), framerate
            index += 1


def scan(
    wav_path: Path,
    out_dir: Path,
    window_s: float,
    threshold_dbfs: float,
    min_block_s: float,
    merge_gap_s: float,
) -> Tuple[List[Tuple[float, float]], float, float, float, float, float]:
    """Scan a WAV for speech blocks, writing every window and block to disk.

    Returns:
        (blocks, loudest_rms_dbfs, loudest_time_s, peak_dbfs, duration_s,
        median_rms_dbfs)
    """
    out_dir.mkdir(parents=True, exist_ok=True)
    stem = wav_path.stem
    windows_path = out_dir / f'{stem}_windows.tsv'
    blocks_path = out_dir / f'{stem}_blocks.tsv'

    windows_fh = open(windows_path, 'w')
    windows_fh.write('idx\tt_start_s\trms_dbfs\tpeak_dbfs\tis_speech\n')
    windows_fh.flush()
    blocks_fh = open(blocks_path, 'w')
    blocks_fh.write('start_s\tend_s\tdur_s\tstart_mmss\tend_mmss\n')
    blocks_fh.flush()

    blocks: List[Tuple[float, float]] = []
    open_start: Optional[float] = None
    last_speech_end = 0.0
    loudest_rms = SILENCE_DBFS
    loudest_time = 0.0
    peak_dbfs = SILENCE_DBFS
    duration_s = 0.0
    all_rms: List[float] = []  # summary stats only; disk writes stay per-window

    def close_block(end_s: float) -> None:
        """Commit the currently open block to disk if it is long enough."""
        nonlocal open_start
        if open_start is None:
            return
        dur = end_s - open_start
        if dur >= min_block_s:
            blocks.append((open_start, end_s))
            blocks_fh.write(
                f'{open_start:.2f}\t{end_s:.2f}\t{dur:.2f}\t'
                f'{fmt_time(open_start)}\t{fmt_time(end_s)}\n'
            )
            blocks_fh.flush()
            print(
                f'  BLOCK {fmt_time(open_start)} -> {fmt_time(end_s)}  ({dur:.1f}s)',
                flush=True,
            )
        open_start = None

    for idx, t_start, rms_dbfs, win_peak_dbfs, framerate in read_windows(wav_path, window_s):
        is_speech = rms_dbfs > threshold_dbfs
        windows_fh.write(
            f'{idx}\t{t_start:.2f}\t{rms_dbfs:.1f}\t{win_peak_dbfs:.1f}\t{int(is_speech)}\n'
        )
        windows_fh.flush()
        duration_s = t_start + window_s
        all_rms.append(rms_dbfs)
        if rms_dbfs > loudest_rms:
            loudest_rms = rms_dbfs
            loudest_time = t_start
        peak_dbfs = max(peak_dbfs, win_peak_dbfs)
        if is_speech:
            if open_start is None:
                open_start = t_start
            last_speech_end = t_start + window_s
        elif open_start is not None and (t_start - last_speech_end) >= merge_gap_s:
            close_block(last_speech_end)
        if idx % 400 == 0:
            print(
                f'{fmt_time(t_start)}  rms {rms_dbfs:6.1f} dBFS  '
                f'peak {win_peak_dbfs:6.1f}',
                flush=True,
            )

    close_block(last_speech_end)
    windows_fh.close()
    blocks_fh.close()
    print(f'\nwindows -> {windows_path}', flush=True)
    print(f'blocks  -> {blocks_path}', flush=True)
    median_rms = float(np.median(all_rms)) if all_rms else SILENCE_DBFS
    return blocks, loudest_rms, loudest_time, peak_dbfs, duration_s, median_rms


def main() -> int:
    """Entry point: scan one WAV and print a PASS/FAIL verdict."""
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('wav', type=Path, help='WAV file to content-verify')
    parser.add_argument('--window', type=float, default=DEFAULT_WINDOW_S,
                        help=f'analysis window in seconds (default {DEFAULT_WINDOW_S})')
    parser.add_argument('--threshold', type=float, default=DEFAULT_THRESHOLD_DBFS,
                        help=f'ABSOLUTE speech threshold in dBFS '
                             f'(default {DEFAULT_THRESHOLD_DBFS}; -45 for a full-read scan)')
    parser.add_argument('--min-block', type=float, default=DEFAULT_MIN_BLOCK_S,
                        help='minimum block duration to report, seconds')
    parser.add_argument('--merge-gap', type=float, default=DEFAULT_MERGE_GAP_S,
                        help='silence shorter than this does not split a block, seconds')
    parser.add_argument('--expect-speech', type=float, default=0.0,
                        help='fail unless total speech is at least this many seconds')
    parser.add_argument('--out', type=Path, default=None,
                        help='output dir (default: <wav dir>/speech_check/)')
    args = parser.parse_args()

    if not args.wav.exists():
        print(f'FAIL: {args.wav} does not exist', flush=True)
        return 2
    out_dir = args.out or args.wav.parent / 'speech_check'

    print(f'scanning {args.wav} ({args.wav.stat().st_size / 1e6:.1f} MB)', flush=True)
    print(f'threshold {args.threshold} dBFS, window {args.window}s\n', flush=True)
    blocks, loudest_rms, loudest_time, peak_dbfs, duration_s, median_rms = scan(
        args.wav, out_dir, args.window, args.threshold, args.min_block, args.merge_gap
    )

    total_speech = sum(end - start for start, end in blocks)
    coverage = total_speech / duration_s if duration_s else 0.0
    dynamics = loudest_rms - median_rms
    print('\n=== SUMMARY ===', flush=True)
    print(f'duration      {duration_s:.1f}s ({fmt_time(duration_s)})', flush=True)
    print(f'loudest {args.window}s  {loudest_rms:.1f} dBFS at {fmt_time(loudest_time)}', flush=True)
    print(f'median window {median_rms:.1f} dBFS', flush=True)
    print(f'dynamics      {dynamics:.1f} dB (loudest - median)', flush=True)
    print(f'peak          {peak_dbfs:.1f} dBFS', flush=True)
    print(f'speech blocks {len(blocks)}', flush=True)
    print(f'speech total  {total_speech:.1f}s ({coverage * 100:.0f}% of file)', flush=True)

    if loudest_rms <= SILENCE_DBFS + 1:
        print('\nFAIL: file is PURE DIGITAL SILENCE — headset off or wrong source.', flush=True)
        return 1
    if loudest_rms <= args.threshold:
        print(f'\nFAIL: no window exceeds {args.threshold} dBFS — no speech captured.', flush=True)
        return 1
    if coverage > 0.95 and dynamics < DYNAMICS_MIN_DB:
        print(f'\nFAIL: flat signal — {coverage * 100:.0f}% above threshold with only '
              f'{dynamics:.1f} dB of dynamics. This is a noise floor, not speech '
              f'(the take05 room-audio failure mode).', flush=True)
        return 1
    if args.expect_speech and total_speech < args.expect_speech:
        print(f'\nFAIL: only {total_speech:.1f}s of speech, expected '
              f'>= {args.expect_speech:.0f}s.', flush=True)
        return 1
    print('\nPASS: speech present.', flush=True)
    return 0


if __name__ == '__main__':
    sys.exit(main())
