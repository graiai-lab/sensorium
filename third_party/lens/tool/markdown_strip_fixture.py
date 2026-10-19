#!/usr/bin/env python3
"""Fixture for every port of the training markdown strip (lens/dart note_text.dart, the Go
server): inputs and what annotate/clean_notes.py clean_markdown makes of them.

Inputs: hand-written edge cases (patterns that only appear after an earlier deletion, runs of
'#', '*' and spaces, text without markdown, non-ASCII), then N generator notes holding markdown,
drawn with seed 42 from lens/generate/generated_notes/<type>/<generator>/<kind>/*.txt (the notes the
training text was made from).

usage: python markdown_strip_fixture.py OUT_JSON [N_NOTES]
"""
from __future__ import annotations

import json
import random
import sys
from pathlib import Path

LENS = Path(__file__).resolve().parent.parent.parent
sys.path.insert(0, str(LENS / 'annotate'))
from clean_notes import clean_markdown  # noqa: E402

EDGE = {
    'empty': '',
    'no_markdown': 'Assessment: community-acquired pneumonia. Plan: ceftriaxone.',
    'bold': '**Assessment:** pneumonia',
    'heading2': '## Plan\nceftriaxone',
    'heading3': '### Plan\nceftriaxone',
    'heading4_leaves_hash': '#### Plan',
    'hash_without_space': '##Plan and #1 problem',
    'odd_stars': '***bold italic*** and * bullet',
    'four_stars': '****',
    'bold_makes_heading': '#**# Plan',
    'heading3_makes_heading2': '#### # x',
    'stars_inside_word': 'K**+** 3.1',
    'non_ascii': '## Évaluation — **fièvre** 38,5 °C 😷',
    'crlf': '## HPI\r\n**CC:** cough\r\n',
    'trailing_pattern': 'end **',
}


def main(argv: list[str]) -> int:
    out = Path(argv[0])
    n = int(argv[1]) if len(argv) > 1 else 20
    cases = [{'name': k, 'input': v, 'stripped': clean_markdown(v)} for k, v in EDGE.items()]
    notes = sorted((LENS / 'generate' / 'generated_notes').glob('*/*/*/*.txt'))
    rng = random.Random(42)
    rng.shuffle(notes)
    for p in notes:
        if len([c for c in cases if c['name'].startswith('note:')]) == n:
            break
        if not p.is_file():
            continue
        text = p.read_text(encoding='utf-8')
        if clean_markdown(text) != text:
            cases.append({'name': f'note:{p.relative_to(LENS)}', 'input': text, 'stripped': clean_markdown(text)})
    out.write_text(json.dumps({'source': 'annotate/clean_notes.py clean_markdown', 'cases': cases},
                              ensure_ascii=False, indent=1), encoding='utf-8')
    print(f'{out}: {len(cases)} cases, {sum(c["name"].startswith("note:") for c in cases)} generator notes',
          flush=True)
    return 0


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
