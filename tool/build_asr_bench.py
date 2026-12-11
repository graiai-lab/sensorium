#!/usr/bin/env python3
"""Build the bundle the /asr-bench dev screen decodes on the phone.

Cuts the named files into the pieces of ossicles' phone cut
(benchmark_results_<dataset>/phone_vad/segments.tsv), exactly as
ossicles harness/run_matrix.py --segments does (each segment's sample ranges
concatenated, from the file's 16 kHz samples), and writes each piece as raw
float32 little-endian, the values the harness decoded. Then a tar of
asr_bench/: manifest.jsonl (id, dataset, file_id, seg, n_samples, path) and
pieces/.

Run with ossicles' venv (it imports ossicles' own loaders):
  /home/grey/dev/graiai/ossicles/venv/bin/python tool/build_asr_bench.py \\
      --out <dir> primock57:day1_consultation01 figshare-osce:CAR0001
Push with tool/push_asr_bench.sh <serial> <dir>/asr_bench.tar.
"""
import argparse
import json
import sys
import tarfile
from pathlib import Path

import numpy as np

OSSICLES = Path(__file__).resolve().parents[2] / 'ossicles'
sys.path.insert(0, str(OSSICLES / 'scripts'))
sys.path.insert(0, str(OSSICLES / 'harness'))
from evaluate_benchmark import DATASETS, discover_files, read_wav  # noqa: E402
from run_matrix import load_segments  # noqa: E402

SAMPLE_RATE = 16000


def main() -> int:
    p = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    p.add_argument('--out', type=Path, required=True,
                   help='folder for asr_bench/ and asr_bench.tar')
    p.add_argument('files', nargs='+', help='dataset:file_id, in run order')
    args = p.parse_args()
    root = args.out / 'asr_bench'
    (root / 'pieces').mkdir(parents=True, exist_ok=True)
    manifest = root / 'manifest.jsonl'
    total = 0
    with manifest.open('w') as fh:
        for spec in args.files:
            ds, file_id = spec.split(':', 1)
            segments = load_segments(
                OSSICLES / f'benchmark_results_{ds}' / 'phone_vad' /
                'segments.tsv')
            entry = next(f for f in discover_files(DATASETS[ds])
                         if f['file_id'] == file_id)
            sr, samples = read_wav(entry['audio'])
            if sr != SAMPLE_RATE:
                sys.exit(f'{spec}: {sr} Hz, not {SAMPLE_RATE}')
            for seg, ranges in enumerate(segments[file_id]):
                piece = np.concatenate([samples[a:b] for a, b in ranges])
                name = f'pieces/{ds}__{file_id}__{seg:04d}.f32'
                piece.astype('<f4').tofile(root / name)
                fh.write(json.dumps({
                    'id': f'{ds}/{file_id}/{seg}', 'dataset': ds,
                    'file_id': file_id, 'seg': seg,
                    'n_samples': int(piece.size), 'path': name}) + '\n')
                fh.flush()
                total += piece.size
            print(f'{spec}: {len(segments[file_id])} pieces', flush=True)
    tar_path = args.out / 'asr_bench.tar'
    with tarfile.open(tar_path, 'w') as tar:
        tar.add(root, arcname='asr_bench')
    print(f'{total / SAMPLE_RATE / 60:.1f} min of pieces -> {tar_path}',
          flush=True)
    return 0


if __name__ == '__main__':
    sys.exit(main())
