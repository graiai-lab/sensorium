#!/usr/bin/env python3
"""Write a SimVadCompactor parity fixture from faster-whisper's Silero VAD.

For one recording, writes faster-whisper's per-window speech probabilities
and the segments its get_speech_timestamps makes from them (default
VadOptions). test/services/asr/sim_vad_compactor_test.dart checks that the
Dart port turns the same probabilities into exactly the same segments.

Needs faster-whisper (tested with 1.2.1, onnxruntime 1.32.0).

Usage: python3 dump_vad_probs_fixture.py <audio> <out_dir> <name>
Writes <out_dir>/<name>_probs.txt and <out_dir>/<name>_expected_segments.tsv.
"""

import sys
from pathlib import Path

import faster_whisper
import numpy as np
from faster_whisper.audio import decode_audio
from faster_whisper.vad import VadOptions
from faster_whisper.vad import get_speech_timestamps
from faster_whisper.vad import get_vad_model

SAMPLE_RATE = 16000
WINDOW = 512
FLUSH_EVERY = 5000


def main() -> int:
    """Write the probabilities and segments for one recording."""
    audio, out_dir, name = Path(sys.argv[1]), Path(sys.argv[2]), sys.argv[3]
    out_dir.mkdir(parents=True, exist_ok=True)
    samples = decode_audio(str(audio), sampling_rate=SAMPLE_RATE)
    padded = np.pad(samples, (0, WINDOW - samples.shape[0] % WINDOW))
    probs = get_vad_model()(padded)

    with (out_dir / f'{name}_probs.txt').open('w', encoding='utf-8') as fh:
        fh.write(
            f'# silero probs, one per {WINDOW}-sample window; '
            f'audio_len={len(samples)}; source={audio.name}; '
            f'faster-whisper {faster_whisper.__version__}\n'
        )
        for i, p in enumerate(probs):
            fh.write(f'{float(p):.6f}\n')
            if i % FLUSH_EVERY == 0:
                fh.flush()
                print(f'  {i} windows', flush=True)

    segs = get_speech_timestamps(samples, VadOptions())
    seg_path = out_dir / f'{name}_expected_segments.tsv'
    with seg_path.open('w', encoding='utf-8') as sh:
        sh.write('start_sample\tend_sample\n')
        for s in segs:
            sh.write(f"{s['start']}\t{s['end']}\n")
            sh.flush()
    print(
        f'{len(probs)} probs, {len(segs)} segments, audio_len={len(samples)}',
        flush=True,
    )
    return 0


if __name__ == '__main__':
    sys.exit(main())
