#!/usr/bin/env python3
"""Build the open-data recording for the SimVadCompactor parity fixture.

The OSCE clips in assets/test_audio/ are continuous speech, so on their own
faster-whisper's VAD returns one segment and the parity test would check
nothing. This joins three of them (CC0, figshare article 16550013) with
digital silences of 5 s, 3 s and 1 s. With faster-whisper's default
VadOptions (min_silence_duration_ms=2000) the 5 s and 3 s gaps split
segments and the 1 s gap does not, so the fixture exercises both the split
and the merge paths.

Usage: python3 make_vad_gap_clip.py <test_audio_dir> <out.wav>
"""

import sys
import wave
from pathlib import Path

import numpy as np

SAMPLE_RATE = 16000
# (clip, silence in seconds after it)
PARTS = [
    ('figshare_osce_30s.wav', 5.0),
    ('osce_quiet_collapse_res0023_130s.wav', 3.0),
    ('figshare_osce_30s.wav', 1.0),
    ('osce_quiet_collapse_res0189_100s.wav', 0.0),
]


def read_pcm16(path: Path) -> np.ndarray:
    """Read a mono 16 kHz 16-bit WAV as int16 samples."""
    with wave.open(str(path), 'rb') as w:
        if (w.getnchannels(), w.getframerate(), w.getsampwidth()) != (1, SAMPLE_RATE, 2):
            raise ValueError(f'{path}: expected mono 16 kHz 16-bit')
        return np.frombuffer(w.readframes(w.getnframes()), dtype=np.int16)


def main() -> int:
    """Write the joined clip."""
    src, out = Path(sys.argv[1]), Path(sys.argv[2])
    pieces = []
    for name, gap in PARTS:
        pieces.append(read_pcm16(src / name))
        pieces.append(np.zeros(int(gap * SAMPLE_RATE), dtype=np.int16))
    audio = np.concatenate(pieces)
    with wave.open(str(out), 'wb') as w:
        w.setnchannels(1)
        w.setsampwidth(2)
        w.setframerate(SAMPLE_RATE)
        w.writeframes(audio.tobytes())
    print(f'{out}: {len(audio)} samples, {len(audio) / SAMPLE_RATE:.2f} s', flush=True)
    return 0


if __name__ == '__main__':
    sys.exit(main())
