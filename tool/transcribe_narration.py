#!/usr/bin/env python3
"""Transcribe a narration WAV with word times, so lines can be found and cut.

Writes demo_recordings/narration/transcripts/<stem>.words.tsv: one row per
word (start, end, word), flushed per segment. Cut points still come from
speech_check.py's measured silences; these times only say which block is
which line.

Whisper drifts and garbles on a long read (2026-10-18: words merged and
timed seconds off after ~4 min), so a line can be re-checked alone:
--window START END transcribes just that stretch, times still in file
seconds, to <stem>_<START>-<END>.words.tsv.

Run with a Python that has faster-whisper (cochlea's venv):
    ../cochlea/venv/bin/python tool/transcribe_narration.py <wav> [--window S E]
"""

import argparse
import subprocess
import tempfile
from pathlib import Path

from faster_whisper import WhisperModel

REPO = Path(__file__).resolve().parent.parent
OUT_DIR = REPO / 'demo_recordings' / 'narration' / 'transcripts'
MODEL = 'large-v3'


def main() -> None:
    """Transcribe one WAV to a word-level TSV."""
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('wav', type=Path)
    parser.add_argument('--window', type=float, nargs=2, metavar=('START', 'END'))
    args = parser.parse_args()
    src, offset = args.wav, 0.0
    out = OUT_DIR / f'{args.wav.stem}.words.tsv'
    tmp = tempfile.TemporaryDirectory()
    if args.window:
        offset, end = args.window
        out = OUT_DIR / f'{args.wav.stem}_{offset:g}-{end:g}.words.tsv'
        src = Path(tmp.name) / 'window.wav'
        subprocess.run(['ffmpeg', '-loglevel', 'error', '-y', '-ss', f'{offset:.3f}',
                        '-to', f'{end:.3f}', '-i', str(args.wav), str(src)], check=True)
    model = WhisperModel(MODEL, device='cpu', compute_type='int8')
    segments, _ = model.transcribe(str(src), language='en', beam_size=5,
                                   word_timestamps=True, vad_filter=False)
    with out.open('w') as fh:
        fh.write('start\tend\tword\n')
        for seg in segments:
            for w in seg.words:
                fh.write(f'{w.start + offset:.2f}\t{w.end + offset:.2f}\t{w.word.strip()}\n')
            fh.flush()
            print(f'{seg.start + offset:7.2f} {seg.text.strip()}', flush=True)
    print(f'wrote {out}', flush=True)


if __name__ == '__main__':
    main()
