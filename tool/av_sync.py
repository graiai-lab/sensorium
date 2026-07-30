#!/usr/bin/env python3
"""Find where a take's Rec tap sits inside an externally recorded audio file.

The demo takes record two independent streams: the phone screen (scrcpy) and
the room voice (Arctis, via ffmpeg). scrcpy's audio track captures device
PLAYBACK, which is digital silence during a take, so the two files cannot be
cross-correlated on sound. But the saved encounter JSON carries every ASR
segment with a start/end offset in milliseconds from the Rec tap, and the
external recording has measurable speech blocks. Sliding one interval set over
the other and maximising overlap recovers the offset using ALL segments, not a
single assumed pairing.

Output offset is `rec_tap_at`: the time, in the external audio file, of the
Rec tap. Convert any encounter-relative time to audio time by adding it, and
to video time with `--rec-video-t` (the video timestamp of the Rec tap, read
off the on-screen elapsed timer):

    video_t = audio_t - rec_tap_at + rec_video_t

Usage:
    python3 tool/av_sync.py <encounter.json> <blocks.tsv> [--rec-video-t 77.0]

`blocks.tsv` is produced by tool/speech_check.py. Writes the full offset scan
to disk incrementally, one row per candidate offset.
"""

import argparse
import json
import sys
from pathlib import Path
from typing import List, Tuple

SEARCH_MIN_S = 0.0
SEARCH_MAX_S = 300.0
SEARCH_STEP_S = 0.05


def load_asr_intervals(encounter_path: Path) -> List[Tuple[float, float]]:
    """Return (start_s, end_s) per ASR segment, relative to the Rec tap."""
    data = json.loads(encounter_path.read_text())
    return [
        (seg['startTime'] / 1000.0, seg['endTime'] / 1000.0)
        for seg in data['segments']
    ]


def load_blocks(blocks_path: Path) -> List[Tuple[float, float]]:
    """Return (start_s, end_s) per detected speech block."""
    blocks = []
    for i, line in enumerate(blocks_path.read_text().splitlines()):
        if i == 0 or not line.strip():
            continue
        parts = line.split('\t')
        blocks.append((float(parts[0]), float(parts[1])))
    return blocks


def overlap(a: List[Tuple[float, float]], b: List[Tuple[float, float]]) -> float:
    """Total seconds of intersection between two interval lists."""
    total = 0.0
    j = 0
    for a_start, a_end in a:
        while j < len(b) and b[j][1] < a_start:
            j += 1
        k = j
        while k < len(b) and b[k][0] < a_end:
            total += max(0.0, min(a_end, b[k][1]) - max(a_start, b[k][0]))
            k += 1
    return total


def main() -> int:
    """Scan candidate offsets and report the best alignment."""
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('encounter', type=Path, help='saved encounter JSON')
    parser.add_argument('blocks', type=Path, help='speech_check *_blocks.tsv')
    parser.add_argument('--rec-video-t', type=float, default=None,
                        help='video timestamp of the Rec tap, from the on-screen timer')
    parser.add_argument('--out', type=Path, default=None,
                        help='scan output TSV (default: alongside blocks)')
    args = parser.parse_args()

    asr = load_asr_intervals(args.encounter)
    blocks = load_blocks(args.blocks)
    asr_speech = sum(e - s for s, e in asr)
    print(f'ASR segments: {len(asr)} covering {asr_speech:.1f}s '
          f'(last ends {asr[-1][1]:.1f}s after Rec)', flush=True)
    print(f'audio blocks: {len(blocks)} covering '
          f'{sum(e - s for s, e in blocks):.1f}s', flush=True)

    out_path = args.out or args.blocks.parent / 'av_sync_scan.tsv'
    fh = open(out_path, 'w')
    fh.write('offset_s\toverlap_s\tfrac_of_asr\n')
    fh.flush()

    best_offset = 0.0
    best_overlap = -1.0
    offset = SEARCH_MIN_S
    step_count = 0
    while offset <= SEARCH_MAX_S:
        shifted = [(s + offset, e + offset) for s, e in asr]
        ov = overlap(shifted, blocks)
        fh.write(f'{offset:.2f}\t{ov:.2f}\t{ov / asr_speech:.4f}\n')
        fh.flush()
        if ov > best_overlap:
            best_overlap = ov
            best_offset = offset
        step_count += 1
        if step_count % 200 == 0:
            print(f'  scanned to offset {offset:.1f}s  (best so far '
                  f'{best_offset:.2f}s, {best_overlap:.1f}s overlap)', flush=True)
        offset += SEARCH_STEP_S
    fh.close()

    print(f'\nscan -> {out_path}', flush=True)
    print('\n=== RESULT ===', flush=True)
    print(f'rec_tap_at    {best_offset:.2f}s into the external audio', flush=True)
    print(f'overlap       {best_overlap:.1f}s of {asr_speech:.1f}s ASR speech '
          f'({best_overlap / asr_speech * 100:.0f}%)', flush=True)
    if args.rec_video_t is not None:
        shift = args.rec_video_t - best_offset
        print(f'\nvideo_t = audio_t {shift:+.2f}s', flush=True)
        print(f'  (Rec tap: audio {best_offset:.2f}s = video '
              f'{args.rec_video_t:.2f}s)', flush=True)
    if best_overlap / asr_speech < 0.5:
        print('\nWARNING: weak alignment (<50% of ASR speech matched). '
              'Check the block threshold or the encounter file.', flush=True)
        return 1
    return 0


if __name__ == '__main__':
    sys.exit(main())
