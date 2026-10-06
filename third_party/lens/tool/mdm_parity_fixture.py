#!/usr/bin/env python3
"""Write the reference MDM NER output for the parity notes.

The Dart FFI path must produce exactly what the reference produces. The
reference is the same one the decode study validated (results/mdm_decode_study):
ONNX emissions from server/models/mdm-ner.onnx, CRF Viterbi with
crf_transitions.json, IOB2 spans trimmed to characters. Its numpy Viterbi
matched pytorch-crf on 499/500 notes (the one diff was float32 accumulation),
and ONNX matched PyTorch to 3.5e-5 at real note length.

Only the tokenizer differs between the arms, and that is covered separately by
tokenizer_parity_test.dart, so a difference here is the Dart inference or
decode drifting from the reference.

Run from lens/dart:
    ../venv/bin/python tool/mdm_parity_fixture.py

Reads the notes from test/fixtures/tokenizer_parity.json so both fixtures
describe the same text. Writes test/fixtures/mdm_parity.json, one case at a
time, flushed as it goes.
"""
import json
import sys
from pathlib import Path

import numpy as np
import onnxruntime as ort
from tokenizers import Tokenizer

LENS = Path('/home/grey/dev/graiai/lens')
sys.path.insert(0, str(LENS / 'training'))
sys.path.insert(0, str(LENS / 'results' / 'mdm_decode_study'))
import logging                                                   # noqa: E402
logging.disable(logging.INFO)
from clinical_mdm_crf import ID2LABEL                            # noqa: E402
from endtoend_compare import char_spans_iob2, viterbi            # noqa: E402

MODELS = LENS / 'server' / 'models'
HERE = Path(__file__).resolve().parent.parent
FIXTURE_IN = HERE / 'test' / 'fixtures' / 'tokenizer_parity.json'
FIXTURE_OUT = HERE / 'test' / 'fixtures' / 'mdm_parity.json'


def main() -> int:
    crf = json.loads((MODELS / 'crf_transitions.json').read_text())
    trans = np.array(crf['transitions'], dtype=np.float32)
    start = np.array(crf['start_transitions'], dtype=np.float32)
    end = np.array(crf['end_transitions'], dtype=np.float32)
    tok = Tokenizer.from_file(str(MODELS / 'tokenizer.json'))
    opts = ort.SessionOptions()
    sess = ort.InferenceSession(str(MODELS / 'mdm-ner.onnx'), opts,
                                providers=['CPUExecutionProvider'])
    cases_in = json.loads(FIXTURE_IN.read_text())['cases']
    # Plus real notes from the decode study, spanning the length range: six
    # short notes detected only 3 of 6 argmax mutations (2026-09-20), so the
    # fixture needs longer ones too.
    study = LENS / 'results' / 'mdm_decode_study' / 'parity_notes.jsonl'
    if study.exists():
        rows = [json.loads(l) for l in study.read_text().splitlines() if l.strip()]
        rows.sort(key=lambda r: len(r['text']))
        step = max(1, len(rows) // 12)
        for r in rows[::step][:12]:
            cases_in.append({'name': r['file'], 'text': r['text']})

    out = {
        'note': ('Reference MDM output: ONNX emissions + CRF Viterbi + IOB2 spans, '
                 'from tool/mdm_parity_fixture.py. The Dart path must match exactly. '
                 'The CRF sequence is [CLS] + real tokens, [SEP] excluded, as trained.'),
        'model': 'server/models/mdm-ner.onnx',
        'cases': [],
    }
    for case in cases_in:
        enc = tok.encode(case['text'])
        ids = np.array([enc.ids], dtype=np.int64)
        emissions = sess.run(None, {'input_ids': ids,
                                    'attention_mask': np.ones_like(ids)})[0][0]
        # [SEP] is excluded: training masked it out (crf_mask = labels != -100).
        keep = len(enc.ids) - 1
        path = viterbi(emissions[:keep], trans, start, end)
        labels = [ID2LABEL[p] for p in path]
        spans = char_spans_iob2(labels, enc.offsets[:keep], case['text'])
        out['cases'].append({
            'name': case['name'],
            'text': case['text'],
            'tokens': keep,
            # char_spans_iob2 yields None where a span trims to nothing.
            'entities': sorted([[case['text'][s:e], t] for span in spans if span for s, e, t in [span]]),
        })
        FIXTURE_OUT.write_text(json.dumps(out, indent=1))
        print(f'{case["name"]}: {keep} tokens, {len(out["cases"][-1]["entities"])} entities',
              flush=True)
    print(f'wrote {FIXTURE_OUT}', flush=True)
    return 0


if __name__ == '__main__':
    sys.exit(main())
