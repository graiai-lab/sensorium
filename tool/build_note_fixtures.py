#!/usr/bin/env python3
"""Collect generated notes from thalamus harness runs into one test fixture.

The rich-text editor converts each note from markdown and back; that must
give back the note byte for byte (test/note_markdown_roundtrip_test.dart).
This fixture is the set it is proved on: every note the harness generated
for five note types, Linux and phone. consultSpecialty has no saved run, so
it is absent; the test names that gap.

Writes test/fixtures/note_markdown/generated_notes.jsonl, one row per note:
{id, noteType, run, output}. The Dart test renders each output with its
type's display order first, as the app does before showing it.

Usage:
    python3 tool/build_note_fixtures.py
"""

import json
from pathlib import Path

REPO = Path(__file__).resolve().parent.parent
RUNS = REPO.parent / 'thalamus' / 'harness' / 'runs'
OUT = REPO / 'test' / 'fixtures' / 'note_markdown' / 'generated_notes.jsonl'

# run file stem -> note type (assets/note_types/<type>.json)
SOURCES = {
    'linux_admission40_hpiscope': 'admissionHp',
    'phone_admission40_gpu_hpiscope': 'admissionHp',
    'linux_er40_hpiscope': 'erInitial',
    'linux_oi40_hpiscope': 'outpatientInitial',
    'linux_ip40_base': 'inpatientSoap',
    'linux_multipass_group_acibench_v2': 'outpatientFollowup',
    'phone_multipass_group_gpu_f32': 'outpatientFollowup',
}


def main() -> None:
    """Write every error-free generated note to the fixture, flushed per row."""
    OUT.parent.mkdir(parents=True, exist_ok=True)
    n = 0
    with OUT.open('w') as fh:
        for stem, note_type in SOURCES.items():
            for line in (RUNS / f'{stem}.jsonl').read_text().splitlines():
                if not line.strip():
                    continue
                row = json.loads(line)
                if row.get('error') or not row.get('output'):
                    continue
                fh.write(json.dumps({'id': row['id'], 'noteType': note_type, 'run': stem,
                                     'output': row['output']}, ensure_ascii=False) + '\n')
                fh.flush()
                n += 1
    print(f'{n} notes -> {OUT}', flush=True)


if __name__ == '__main__':
    main()
