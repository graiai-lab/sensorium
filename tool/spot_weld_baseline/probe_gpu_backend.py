#!/usr/bin/env python3
"""Can the Linux desktop LiteRT-LM server run the shipped E4B on the GPU?

Asks Initialize for backend 'gpu' (the proto: Vulkan on Linux), then one
short generation, and writes the outcome as one JSON line. The desktop
InitializeRequest has no activation-type field, so the phone's GPU float32
setting cannot be requested on this path whatever the answer.
"""
import json
import sys
import time
from pathlib import Path

SENSORIUM = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(SENSORIUM.parent / 'thalamus' / 'harness'))

import grpc  # noqa: E402
from litertlm import litertlm_pb2 as pb  # noqa: E402
from litertlm import litertlm_pb2_grpc as pbg  # noqa: E402
from run_section_probe_linux import DEFAULT_MODEL, free_port, start_server  # noqa: E402


def main() -> None:
    out = Path(sys.argv[1])
    port = free_port()
    log = out.with_suffix('.server.log')
    proc = start_server(port, log)
    row = {'backendRequested': 'gpu', 'model': str(DEFAULT_MODEL)}
    try:
        stub = pbg.LiteRtLmServiceStub(grpc.insecure_channel(f'127.0.0.1:{port}'))
        t0 = time.time()
        init = stub.Initialize(pb.InitializeRequest(
            model_path=str(DEFAULT_MODEL), backend='gpu', max_tokens=8192))
        row.update(initSuccess=init.success, initError=init.error,
                   modelInfo=init.model_info, initSeconds=round(time.time() - t0, 1))
        if init.success:
            conv = stub.CreateConversation(pb.CreateConversationRequest(
                sampler_config=pb.SamplerConfig(top_k=1, top_p=1.0, temperature=0.1)))
            t0 = time.time()
            text, err = [], None
            try:
                for resp in stub.Chat(pb.ChatRequest(
                        conversation_id=conv.conversation_id,
                        text='Reply with the single word OK.', enable_thinking=False)):
                    if resp.error:
                        err = resp.error
                        break
                    text.append(resp.text)
            except grpc.RpcError as e:
                err = str(e)
            row.update(chatOutput=''.join(text), chatError=err or conv.error,
                       chatSeconds=round(time.time() - t0, 1))
    finally:
        proc.terminate()
        proc.wait(timeout=20)
    with out.open('w') as fh:
        fh.write(json.dumps(row) + '\n')
        fh.flush()
    print(json.dumps(row), flush=True)


if __name__ == '__main__':
    main()
