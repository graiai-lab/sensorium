#!/usr/bin/env python3
"""Extract short test clips for Gemma ASR on-device testing.

Bundles 30s PCM clips into sensorium assets. PCM 16kHz 16-bit mono matches
flutter_gemma's audio input format (Gemma 3n E4B expected).
"""
import sys
import wave
from pathlib import Path

sys.stdout.reconfigure(line_buffering=True)

OSSICLES_AUDIO = Path('/home/grey/dev/graiai/ossicles/assets/audio')
OUT_DIR = Path('/home/grey/dev/graiai/sensorium/assets/test_audio')
OUT_DIR.mkdir(parents=True, exist_ok=True)

CLIPS = [
    # (source_subdir, source_file, output_name, duration_seconds)
    ('primock57', 'day1_consultation01.wav', 'primock57_30s.wav', 30),
    ('nazmulkazi', 'D0420-S1-T02.wav', 'nazmulkazi_30s.wav', 30),
    ('figshare-osce', 'CAR0001.wav', 'figshare_osce_30s.wav', 30),
    ('figshare-osce', 'CAR0001.wav', 'figshare_osce_60s.wav', 60),
]


def extract(src: Path, dst: Path, duration_s: int):
    with wave.open(str(src), 'rb') as w_in:
        sr = w_in.getframerate()
        nch = w_in.getnchannels()
        sw = w_in.getsampwidth()
        nframes_want = min(duration_s * sr, w_in.getnframes())
        frames = w_in.readframes(nframes_want)

    # Confirm PCM 16kHz 16-bit mono for flutter_gemma compatibility
    assert sr == 16000, f'{src.name}: sample rate {sr} != 16000'
    assert sw == 2, f'{src.name}: sample width {sw} != 2 (16-bit)'
    assert nch == 1, f'{src.name}: channels {nch} != 1 (mono)'

    with wave.open(str(dst), 'wb') as w_out:
        w_out.setnchannels(1)
        w_out.setsampwidth(2)
        w_out.setframerate(16000)
        w_out.writeframes(frames)

    size = dst.stat().st_size
    print(f'  {src.name} → {dst.name}: {duration_s}s, {size/1024:.1f} KB', flush=True)


for subdir, fname, out_name, duration in CLIPS:
    src = OSSICLES_AUDIO / subdir / fname
    dst = OUT_DIR / out_name
    if not src.exists():
        print(f'SKIP: {src} not found', flush=True)
        continue
    extract(src, dst, duration)

# Also write reference transcripts for user-side WER computation
for subdir, fname, out_name, duration in CLIPS:
    src_txt = OSSICLES_AUDIO / subdir / fname.replace('.wav', '.txt')
    dst_txt = OUT_DIR / out_name.replace('.wav', '.ref.txt')
    if src_txt.exists():
        # Copy full reference (we'll compute WER against proportional substring heuristically
        # — the full reference is fine for reader comparison).
        dst_txt.write_text(src_txt.read_text(encoding='utf-8'), encoding='utf-8')
        print(f'  reference: {dst_txt.name}', flush=True)

print('\nFiles in assets/test_audio/:', flush=True)
for p in sorted(OUT_DIR.iterdir()):
    print(f'  {p.name} ({p.stat().st_size/1024:.1f} KB)', flush=True)
