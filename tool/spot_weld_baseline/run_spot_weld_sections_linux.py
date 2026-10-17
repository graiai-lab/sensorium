#!/usr/bin/env python3
"""Spot-weld by section on Linux LiteRT-LM: the note type's turns, asked as edits.

The edit asks and the first turn's context come from turns_sections.jsonl,
written by `spot_weld_io.dart sections` from spot_weld_sections.dart, so
there is one definition of them. Each case is ONE conversation: the context
(existing note + dictation) rides on the first turn with its ask, every
later turn is the ask alone. That is how note writing asks its turns, and
the turns are asked by the note-writing runner's own code
(thalamus/harness/run_section_multipass.py: run_turns, ask, Server): the
same server jar, int4 model, greedy sampler, CPU backend, 8192 context and
per-turn loop guard as every Linux multipass arm.

Writes one JSON line per case, flushed: each turn's answer under
'sections', for `spot_weld_io.dart apply` to assemble with the app's own
assembly (assembleEdit). Never resumes: a re-run writes a new file.

Usage (thalamus venv, from sensorium/):
  ../thalamus/venv/bin/python -u tool/spot_weld_baseline/run_spot_weld_sections_linux.py \\
      --turns results/spot_weld_adds/turns_sections.jsonl --out <raw.jsonl>
"""
import argparse
import hashlib
import json
import subprocess
import sys
import time
from datetime import datetime, timezone
from pathlib import Path

SENSORIUM = Path(__file__).resolve().parents[2]
HARNESS = SENSORIUM.parent / 'thalamus' / 'harness'
sys.path.insert(0, str(HARNESS))

import grpc  # noqa: E402
from litertlm import litertlm_pb2 as pb  # noqa: E402
from litertlm import litertlm_pb2_grpc as pbg  # noqa: E402
import run_section_multipass as mp  # noqa: E402
from run_section_probe_linux import DEFAULT_MODEL, JAR, free_port, start_server  # noqa: E402

# tool/push_models.sh GEMMA_SHA256: the official HF artifact the phone runs.
SHIPPED_SHA256 = '0b2a8980ce155fd97673d8e820b4d29d9c7d99b8fa6806f425d969b145bd52e0'


class Server(mp.Server):
    """The note-writing runner's server, logging beside this run's output."""

    def __init__(self, model: Path, log: Path) -> None:
        self.log = log
        self.load_s = 0.0
        super().__init__(model)

    def start(self) -> None:
        port = free_port()
        print(f'starting LiteRT-LM server on {port}, log {self.log}', flush=True)
        self.proc = start_server(port, self.log)
        self.chan = grpc.insecure_channel(
            f'127.0.0.1:{port}',
            options=[('grpc.max_receive_message_length', 100 * 1024 * 1024)],
        )
        self.stub = pbg.LiteRtLmServiceStub(self.chan)
        t0 = time.time()
        # Same as LlmService.loadModel and mp.Server: cpu backend, 8192 context.
        init = self.stub.Initialize(pb.InitializeRequest(
            model_path=str(self.model), backend='cpu', max_tokens=8192))
        if not init.success:
            raise RuntimeError(f'Initialize failed: {init.error}')
        self.load_s = time.time() - t0
        print(f'model loaded in {self.load_s:.0f}s  {init.model_info}', flush=True)


def sha256(path: Path) -> str:
    """Hash a file in 16 MB blocks."""
    h = hashlib.sha256()
    with path.open('rb') as fh:
        for block in iter(lambda: fh.read(1 << 24), b''):
            h.update(block)
    return h.hexdigest()


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument('--turns', type=Path, required=True)
    ap.add_argument('--out', type=Path, required=True)
    ap.add_argument('--ids', nargs='*', help='run only these case ids')
    args = ap.parse_args()
    if args.out.exists():
        sys.exit(f'{args.out} exists; this runner never resumes')
    model_sha = sha256(DEFAULT_MODEL)
    if model_sha != SHIPPED_SHA256:
        sys.exit(f'{DEFAULT_MODEL} sha256 {model_sha} is not the shipped file')
    rows = [json.loads(line) for line in args.turns.read_text().splitlines()
            if line.strip()]
    if args.ids:
        unknown = set(args.ids) - {r['id'] for r in rows}
        if unknown:
            sys.exit(f'no such case: {sorted(unknown)}')
        rows = [r for r in rows if r['id'] in set(args.ids)]
    git = subprocess.run(['git', '-C', str(SENSORIUM), 'rev-parse', 'HEAD'],
                         capture_output=True, text=True, check=True).stdout.strip()
    print(f'sampler: {mp.SAMPLER_TAG}', flush=True)

    srv = Server(DEFAULT_MODEL, args.out.with_suffix('.server.log'))
    try:
        with args.out.open('w') as fh:
            for i, r in enumerate(rows, 1):
                turns = [(t['section'], t['variant'], t['instruction'])
                         for t in r['turns']]
                sw = time.time()
                sections, secs, err, loops = mp.run_turns(
                    srv, turns, r['context'], r['id'])
                ms = int((time.time() - sw) * 1000)
                fh.write(json.dumps({
                    'id': r['id'], 'noteType': r['noteType'],
                    'prior': r['prior'], 'dictation': r['dictation'],
                    'sections': sections, 'turnSeconds': secs,
                    'loops': loops, 'error': err, 'wallClockMs': ms,
                    'variant': 'sections',
                    'runtime': 'linux-litertlm-cpu-8192',
                    'sampler': mp.SAMPLER_TAG, 'modelSha256': model_sha,
                    'serverJar': str(JAR), 'sensoriumHead': git,
                    'modelLoadSeconds': round(srv.load_s, 1),
                    'finishedUtc': datetime.now(timezone.utc).isoformat(),
                }) + '\n')
                fh.flush()
                print(f"[{i}/{len(rows)}] {r['id']}: {len(sections)} turns, "
                      f"{sum(len(v) for v in sections.values())}c "
                      f"(prior {len(r['prior'])}c) in {ms / 1000:.0f}s"
                      f"{' LOOP ' + ','.join(loops) if loops else ''}"
                      f"{' ERROR ' + err if err else ''}", flush=True)
        print(f'DONE -> {args.out}', flush=True)
    finally:
        srv.stop()


if __name__ == '__main__':
    main()
