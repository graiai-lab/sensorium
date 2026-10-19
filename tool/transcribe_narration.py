#!/usr/bin/env python3
"""Transcribe a narration WAV with word times, so lines can be found and cut.

Writes demo_recordings/narration/transcripts/<stem>.words.tsv: one row per
word (start, end, word), flushed per segment. Cut points still come from
speech_check.py's measured silences; these times only say which block is
which line.

Run with a Python that has faster-whisper (cochlea's venv):
    ../cochlea/venv/bin/python tool/transcribe_narration.py <wav>
"""

import argparse
from pathlib import Path

from faster_whisper import WhisperModel

REPO = Path(__file__).resolve().parent.parent
OUT_DIR = REPO / 'demo_recordings' / 'narration' / 'transcripts'
MODEL = 'large-v3'


def main() -> None:
    """Transcribe one WAV to a word-level TSV."""
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('wav', type=Path)
    args = parser.parse_args()
    out = OUT_DIR / f'{args.wav.stem}.words.tsv'
    model = WhisperModel(MODEL, device='cpu', compute_type='int8')
    segments, _ = model.transcribe(str(args.wav), language='en', beam_size=5,
                                   word_timestamps=True, vad_filter=False)
    with out.open('w') as fh:
        fh.write('start\tend\tword\n')
        for seg in segments:
            for w in seg.words:
                fh.write(f'{w.start:.2f}\t{w.end:.2f}\t{w.word.strip()}\n')
            fh.flush()
            print(f'{seg.start:7.2f} {seg.text.strip()}', flush=True)
    print(f'wrote {out}', flush=True)


if __name__ == '__main__':
    main()
