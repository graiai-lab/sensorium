#!/usr/bin/env python3
"""Measure the noise floor under narration, to decide if a re-record helps.

The Arctis hardware gate emits pure digital zeros when fully closed, so those
windows say nothing about the room — they must be excluded or every file looks
silent. The usable floor is the median of the remaining NON-speech windows
(gate open or in transition).

Do NOT measure the floor as a low percentile of speech windows: those are all
above the speech threshold by construction, so the result is bounded by the
threshold and just measures quiet syllables. That circular metric scored files
at 7-13 dB SNR that are independently known to be ~38 dB.

Reports, per file:
  speech   median RMS of speech windows
  floor    median RMS of non-speech windows, gate-zeros excluded
  SNR      speech - floor
  peak     headroom

An SNR at or above ~35 dB is clean; a re-record in the same room will not
improve it and the noise is coming from somewhere else (the mix, the bed, or
loudnorm lifting the floor).

Usage:
    python3 tool/noise_floor.py demo_recordings/narration/*.wav
"""

import argparse
import sys
import wave
from pathlib import Path
from typing import List, Tuple

import numpy as np

WINDOW_S = 0.25
SPEECH_THRESHOLD_DBFS = -45.0
SILENCE_DBFS = -200.0
GATE_ZERO_DBFS = -150.0  # below this is the Arctis gate emitting pure zeros
FULL_SCALE = 32768.0


def windows_dbfs(path: Path, window_s: float = WINDOW_S) -> np.ndarray:
    """Per-window RMS in dBFS for a 16-bit PCM wav."""
    with wave.open(str(path), 'rb') as w:
        fr, n, ch = w.getframerate(), w.getnframes(), w.getnchannels()
        raw = w.readframes(n)
    s = np.frombuffer(raw, dtype='<i2').astype(np.float64)
    if ch > 1:
        s = s[: (s.size // ch) * ch].reshape(-1, ch).mean(axis=1)
    per = max(1, int(round(fr * window_s)))
    usable = (s.size // per) * per
    if usable == 0:
        return np.array([])
    frames = s[:usable].reshape(-1, per)
    rms = np.sqrt(np.mean(frames ** 2, axis=1))
    with np.errstate(divide='ignore'):
        db = 20 * np.log10(np.where(rms > 0, rms / FULL_SCALE, 1e-12))
    return np.maximum(db, SILENCE_DBFS)


def speech_runs(db: np.ndarray, thr: float) -> List[Tuple[int, int]]:
    """Contiguous [start, end) window ranges above the speech threshold."""
    runs, start = [], None
    for i, v in enumerate(db):
        if v > thr:
            if start is None:
                start = i
        elif start is not None:
            runs.append((start, i))
            start = None
    if start is not None:
        runs.append((start, len(db)))
    return runs


def main() -> int:
    """Measure and report the under-voice noise floor for each input file."""
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('wavs', nargs='+', type=Path)
    parser.add_argument('--threshold', type=float, default=SPEECH_THRESHOLD_DBFS)
    parser.add_argument('--out', type=Path,
                        default=Path('demo_recordings/narration/noise_floor.tsv'))
    args = parser.parse_args()

    args.out.parent.mkdir(parents=True, exist_ok=True)
    fh = open(args.out, 'w')
    fh.write('file\tspeech_windows\tspeech_dbfs\tunder_voice_dbfs\tsnr_db\tpeak_dbfs\n')
    fh.flush()

    print(f'{"file":<34} {"speech":>8} {"floor":>8} {"SNR":>7}  verdict', flush=True)
    for wav in args.wavs:
        if not wav.exists() or wav.suffix != '.wav':
            continue
        db = windows_dbfs(wav)
        if db.size == 0:
            print(f'{wav.name:<34} (empty)', flush=True)
            continue
        runs = [r for r in speech_runs(db, args.threshold) if r[1] - r[0] >= 4]
        inside = np.concatenate([db[a:b] for a, b in runs]) if runs else np.array([])
        if inside.size == 0:
            fh.write(f'{wav.name}\t0\t\t\t\t\n')
            fh.flush()
            print(f'{wav.name:<34} no speech found', flush=True)
            continue
        speech = float(np.median(inside))
        # The floor must come from NON-speech windows. Taking a low percentile
        # of speech windows only measures quiet syllables and is bounded by
        # the speech threshold itself — a circular metric.
        # Exclude the gate's pure digital zeros: they are a hardware artifact
        # that says nothing about the room.
        quiet = db[(db <= args.threshold) & (db > GATE_ZERO_DBFS)]
        if quiet.size == 0:
            fh.write(f'{wav.name}\t{inside.size}\t{speech:.1f}\tgated\t\t{np.max(db):.1f}\n')
            fh.flush()
            print(f'{wav.name:<34} {speech:>8.1f}  floor fully gated (all zeros)',
                  flush=True)
            continue
        floor = float(np.median(quiet))
        snr = speech - floor
        peak = float(np.max(db))
        verdict = 'CLEAN' if snr >= 35 else ('OK' if snr >= 25 else 'NOISY')
        fh.write(f'{wav.name}\t{inside.size}\t{speech:.1f}\t{floor:.1f}\t'
                 f'{snr:.1f}\t{peak:.1f}\n')
        fh.flush()
        print(f'{wav.name:<34} {speech:>8.1f} {floor:>8.1f} {snr:>7.1f}  {verdict}',
              flush=True)
    fh.close()
    print(f'\nwrote {args.out}', flush=True)
    return 0


if __name__ == '__main__':
    sys.exit(main())
