#!/usr/bin/env python3
"""Spot-weld baseline (PLAN 9.7): run the production prompt on Linux LiteRT-LM.

Same engine path as thalamus/harness/run_section_probe_linux.py, the one the
Linux note-arm baselines came from: flutter_gemma's desktop LiteRT-LM server
(the jar in this repo's Linux debug bundle) loading the same int4
gemma-4-E4B-it.litertlm the phone runs (sha256 checked below against
tool/push_models.sh), over gRPC.

Settings copied from LlmService.generateStream, read 2026-10-15:
  * maxTokens 8192 (LlmService.loadModel).
  * temperature 0.1 on topK 1: greedy.
  * No system turn: LlmService splits on the literal 'Transcript:' and the
    spot-weld prompt never contains it (spot_weld_io.dart records
    systemSplitAt = -1 for every fixture), so the whole prompt is one user
    turn.
  * The loop guard: LlmService checks hasRepetition every 15 tokens and
    silences everything after the first hit. Mirrored with the Python twin
    (thalamus/harness/guards.py, 15 shared fixtures), counting one streamed
    response as one token, the way the Dart loop counts TextResponse events.
  * Backend CPU. The phone's default is now GPU float32
    (loadModelWithFallback); this Linux path is CPU, like every Linux
    baseline. That is a stated difference, not a measured one.

The prompt itself comes from prompts.jsonl, written by spot_weld_io.dart
from ClinicalPrompts.spotWeld, so there is one definition of it.

Writes one JSON line per fixture, flushed. Never resumes: a re-run writes a
new file, so no row can be a replay of an older one.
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
from guards import has_repetition  # noqa: E402
from litertlm import litertlm_pb2 as pb  # noqa: E402
from litertlm import litertlm_pb2_grpc as pbg  # noqa: E402
from run_section_probe_linux import DEFAULT_MODEL, JAR, free_port, start_server  # noqa: E402

# tool/push_models.sh GEMMA_SHA256: the official HF artifact the phone runs.
SHIPPED_SHA256 = '0b2a8980ce155fd97673d8e820b4d29d9c7d99b8fa6806f425d969b145bd52e0'
GUARD_EVERY = 15  # LlmService.generateStream: tokenCount % 15 == 0
SAMPLER = dict(top_k=1, top_p=1.0, temperature=0.1)


def sha256(path: Path) -> str:
    """Hash a file in 16 MB blocks."""
    h = hashlib.sha256()
    with path.open('rb') as fh:
        for block in iter(lambda: fh.read(1 << 24), b''):
            h.update(block)
    return h.hexdigest()


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument('--prompts', type=Path,
                    default=SENSORIUM / 'results/spot_weld_baseline/prompts.jsonl')
    ap.add_argument('--out', type=Path, required=True)
    ap.add_argument('--ids', nargs='*',
                    help='run only these fixture ids (default: all in --prompts)')
    args = ap.parse_args()
    if args.out.exists():
        sys.exit(f'{args.out} exists; this runner never resumes')

    model_sha = sha256(DEFAULT_MODEL)
    if model_sha != SHIPPED_SHA256:
        sys.exit(f'{DEFAULT_MODEL} sha256 {model_sha} is not the shipped file')
    rows = [json.loads(line) for line in args.prompts.read_text().splitlines()
            if line.strip()]
    if args.ids:
        unknown = set(args.ids) - {r['id'] for r in rows}
        if unknown:
            sys.exit(f'no such fixture: {sorted(unknown)}')
        rows = [r for r in rows if r['id'] in set(args.ids)]
    for r in rows:
        if r['systemSplitAt'] != -1:
            sys.exit(f"{r['id']}: prompt carries the system split mark")
    git = subprocess.run(['git', '-C', str(SENSORIUM), 'rev-parse', 'HEAD'],
                         capture_output=True, text=True, check=True).stdout.strip()

    port = free_port()
    log = args.out.with_suffix('.server.log')
    print(f'starting LiteRT-LM server on {port}, log {log}', flush=True)
    proc = start_server(port, log)
    try:
        ch = grpc.insecure_channel(
            f'127.0.0.1:{port}',
            options=[('grpc.max_receive_message_length', 100 * 1024 * 1024)])
        stub = pbg.LiteRtLmServiceStub(ch)
        t0 = time.time()
        init = stub.Initialize(pb.InitializeRequest(
            model_path=str(DEFAULT_MODEL), backend='cpu', max_tokens=8192))
        if not init.success:
            raise RuntimeError(f'Initialize failed: {init.error}')
        load_s = time.time() - t0
        print(f'model loaded in {load_s:.0f}s  {init.model_info}', flush=True)

        with args.out.open('w') as fh:
            for i, r in enumerate(rows, 1):
                conv = stub.CreateConversation(pb.CreateConversationRequest(
                    sampler_config=pb.SamplerConfig(**SAMPLER)))
                if conv.error:
                    raise RuntimeError(f'CreateConversation: {conv.error}')
                sw = time.time()
                text, err = [], None
                tokens, silenced_at = 0, 0
                try:
                    for resp in stub.Chat(pb.ChatRequest(
                            conversation_id=conv.conversation_id,
                            text=r['prompt'], enable_thinking=False)):
                        if resp.error:
                            err = resp.error
                            break
                        tokens += 1
                        if silenced_at:
                            continue
                        text.append(resp.text)
                        if tokens % GUARD_EVERY == 0 and has_repetition(''.join(text)):
                            silenced_at = tokens
                except grpc.RpcError as e:
                    err = str(e)
                stub.CloseConversation(pb.CloseConversationRequest(
                    conversation_id=conv.conversation_id))
                ms = int((time.time() - sw) * 1000)
                out = ''.join(text)
                fh.write(json.dumps({
                    'id': r['id'], 'prior': r['prior'],
                    'dictation': r['dictation'], 'rawOutput': out,
                    # Prompt files built before 2026-10-17 carry no variant.
                    'variant': r.get('variant', 'unrecorded'),
                    'priorChars': len(r['prior']), 'outputChars': len(out),
                    'promptChars': len(r['prompt']), 'streamedResponses': tokens,
                    'loopGuardSilencedAt': silenced_at, 'wallClockMs': ms,
                    'error': err, 'runtime': 'linux-litertlm-cpu-8192',
                    'sampler': 'topk1-topp1.0-t0.1', 'modelSha256': model_sha,
                    'serverJar': str(JAR), 'sensoriumHead': git,
                    'modelLoadSeconds': round(load_s, 1),
                    'finishedUtc': datetime.now(timezone.utc).isoformat(),
                }) + '\n')
                fh.flush()
                print(f"[{i}/{len(rows)}] {r['id']}: {len(out)}c "
                      f"(prior {len(r['prior'])}c) in {ms / 1000:.0f}s"
                      f"{' LOOP@' + str(silenced_at) if silenced_at else ''}"
                      f"{' ERROR ' + err if err else ''}", flush=True)
        print(f'DONE -> {args.out}', flush=True)
    finally:
        proc.terminate()
        try:
            proc.wait(timeout=20)
        except subprocess.TimeoutExpired:
            proc.kill()


if __name__ == '__main__':
    main()
