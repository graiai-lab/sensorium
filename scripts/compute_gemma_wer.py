#!/usr/bin/env python3
"""Compute WER of Gemma-on-phone ASR output vs proportional reference prefix.

For each JSONL result, find the matching reference, take the prefix of
reference words that corresponds to the clip duration (clip_dur / full_dur *
total_words), normalize both, and compute jiwer WER.

Writes results incrementally to a TSV so we never lose data mid-run.
"""
from __future__ import annotations

import json
import sys
import wave
from pathlib import Path

import jiwer
from whisper_normalizer.english import EnglishTextNormalizer

RESULTS_JSONL = Path('/home/grey/dev/graiai/sensorium/results/gemma_asr_2026-04-19T1519.jsonl')
REF_DIR = Path('/home/grey/dev/graiai/sensorium/assets/test_audio')
OSSICLES_AUDIO = Path('/home/grey/dev/graiai/ossicles/assets/audio')
OUT_TSV = Path('/home/grey/dev/graiai/sensorium/results/gemma_asr_wer.tsv')

# Map JSONL asset basename -> full-length source wav for duration
CLIP_TO_FULL = {
    'primock57_30s.wav': OSSICLES_AUDIO / 'primock57' / 'day1_consultation01.wav',
    'nazmulkazi_30s.wav': OSSICLES_AUDIO / 'nazmulkazi' / 'D0420-S1-T02.wav',
    'figshare_osce_30s.wav': OSSICLES_AUDIO / 'figshare-osce' / 'CAR0001.wav',
    'figshare_osce_60s.wav': OSSICLES_AUDIO / 'figshare-osce' / 'CAR0001.wav',
}

NORM = EnglishTextNormalizer()


def audio_duration_s(p: Path) -> float:
    with wave.open(str(p), 'rb') as w:
        return w.getnframes() / w.getframerate()


def main() -> None:
    OUT_TSV.parent.mkdir(parents=True, exist_ok=True)
    fh = OUT_TSV.open('w')
    fh.write('clip\tdur_s\twall_s\trtf\twer\tn_hyp\tn_ref\tref_prefix_words\n')

    for line in RESULTS_JSONL.read_text().splitlines():
        if not line.strip():
            continue
        r = json.loads(line)
        asset_name = Path(r['asset']).name
        clip_dur = r['duration_s']
        hyp = r['transcript']

        # Reference prefix proportional to clip duration
        full_wav = CLIP_TO_FULL[asset_name]
        full_dur = audio_duration_s(full_wav)
        ref_name = asset_name.replace('.wav', '.ref.txt')
        ref_text = (REF_DIR / ref_name).read_text(encoding='utf-8')
        ref_words = ref_text.split()
        prefix_n = int(round(len(ref_words) * clip_dur / full_dur))
        ref_prefix = ' '.join(ref_words[:prefix_n])

        hyp_n = NORM(hyp)
        ref_n = NORM(ref_prefix)
        if not hyp_n.strip() or not ref_n.strip():
            wer = float('nan')
        else:
            wer = jiwer.wer(ref_n, hyp_n)

        wall_s = r['wall_ms'] / 1000.0
        row = (
            f"{r['clip']}\t{clip_dur}\t{wall_s:.2f}\t{r['rtf']:.3f}\t"
            f"{wer:.4f}\t{len(hyp_n.split())}\t{len(ref_n.split())}\t{prefix_n}\n"
        )
        fh.write(row)
        fh.flush()
        print(row.rstrip(), flush=True)

    fh.close()
    print(f'\nResults: {OUT_TSV}', flush=True)


if __name__ == '__main__':
    sys.stdout.reconfigure(line_buffering=True)
    main()
