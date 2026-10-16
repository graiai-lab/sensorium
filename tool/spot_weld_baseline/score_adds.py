"""Score spot-weld ADD runs: did each dictated fact land, and was the rest kept?

Inputs: the cases (test/fixtures/spot_weld_adds/cases.jsonl) and the
'apply' output of spot_weld_io.dart, which is what the app would show
(SpotWeldService's editedNote after its own stripping).

Per requirement (rules in adds_match.py):
  placed   a phrase occurs more often in a target section than in the prior
  anywhere a phrase occurs more often in the whole note than in the prior
Per case, preservation of what nobody dictated:
  lost lines     prior content lines (headers and blanks skipped, bullet
                 markers and surrounding space ignored) missing verbatim,
                 counted as a multiset
  lost numbers   numbers in the prior that occur fewer times in the output
  length ratio   output chars / prior chars

Usage:
  python3 tool/spot_weld_baseline/score_adds.py --cases ... --applied ... --out ...
  python3 tool/spot_weld_baseline/score_adds.py --self-test --cases ...
Writes one JSON line per case, flushed, then a summary line to stdout.
"""
import argparse
import json
import re
import sys
from collections import Counter
from pathlib import Path

from adds_match import SECTION_HEADERS
from adds_match import HEADER
from adds_match import count_in
from adds_match import section_text
from adds_match import sections

NUMBER = re.compile(r'(?<![\d.])\d+(?:[.,/]\d+)*')
BULLET = re.compile(r'^\s*(?:[*\-•]|\d+\.)\s*')


def content_lines(note: str) -> list[str]:
    """Prior lines that carry content, normalised for a verbatim check."""
    out = []
    for line in note.splitlines():
        if not line.strip() or HEADER.match(line):
            continue
        out.append(BULLET.sub('', line).strip())
    return [x for x in out if x]


def score_case(case: dict, edited: str) -> dict:
    """Requirement and preservation results for one case."""
    prior = case['prior']
    reqs = []
    for r in case['req']:
        placed = (count_in(section_text(edited, r['sec']), r['any'])
                  > count_in(section_text(prior, r['sec']), r['any']))
        anywhere = count_in(edited, r['any']) > count_in(prior, r['any'])
        reqs.append({'fact': r['fact'], 'placed': placed, 'anywhere': anywhere})
    # A multiset: drafts repeat lines verbatim across sections (va_P441's
    # first HPI line is also its first PMH line), so a set misses a drop.
    lost_lines = sorted((Counter(content_lines(prior))
                         - Counter(content_lines(edited))).elements())
    before, after = Counter(NUMBER.findall(prior)), Counter(NUMBER.findall(edited))
    lost_numbers = sorted((before - after).elements())
    return {
        'id': case['id'],
        'nReq': len(reqs),
        'placed': sum(r['placed'] for r in reqs),
        'anywhere': sum(r['anywhere'] for r in reqs),
        'reqs': reqs,
        'priorLines': len(content_lines(prior)),
        'lostLines': lost_lines,
        'lostNumbers': lost_numbers,
        'lengthRatio': round(len(edited) / len(prior), 3) if prior else None,
        'sectionsKept': sorted(sections(edited)) == sorted(sections(prior)),
    }


def ideal_edit(case: dict) -> str:
    """The prior with the whole dictation added under each requirement's first section.

    Used only by the self-test: every requirement must then be placed.
    """
    lines = case['prior'].splitlines()
    for r in case['req']:
        heads = [i for i, ln in enumerate(lines) if HEADER.match(ln)
                 and r['sec'][0] in sections(ln + '\nx')]
        if not heads:
            heads = [i for i, ln in enumerate(lines) if HEADER.match(ln)
                     and any(k in sections(ln + '\nx') for k in r['sec'])]
        if not heads:
            # A newSection requirement: the app's note has no such section,
            # so the ideal edit writes the heading as well.
            lines += ['', f"## {SECTION_HEADERS[r['sec'][0]][0].title()}"]
            heads = [len(lines) - 1]
        lines.insert(heads[-1] + 1, f"* {case['dictation']}")
    return '\n'.join(lines)


def self_test(cases: list[dict]) -> None:
    """Known answers: ideal edit meets all, unchanged prior meets none, damage is seen."""
    bad = 0
    for c in cases:
        s = score_case(c, ideal_edit(c))
        if s['placed'] != s['nReq'] or s['lostLines'] or s['lostNumbers']:
            print('SELFTEST ideal', c['id'], s['placed'], s['nReq'], s['lostLines'][:2], flush=True)
            bad += 1
        s = score_case(c, c['prior'])
        if s['placed'] or s['anywhere'] or s['lostLines'] or s['lostNumbers']:
            print('SELFTEST unchanged', c['id'], flush=True)
            bad += 1
        lines = c['prior'].splitlines()
        victim = next(i for i, ln in enumerate(lines)
                      if ln.strip() and not HEADER.match(ln))
        dropped = '\n'.join(lines[:victim] + lines[victim + 1:])
        if not score_case(c, dropped)['lostLines']:
            print('SELFTEST dropped-line not caught', c['id'], flush=True)
            bad += 1
        nums = NUMBER.findall(c['prior'])
        if nums:
            changed = NUMBER.sub(lambda m: m.group(0) + '9', c['prior'], count=1)
            if not score_case(c, changed)['lostNumbers']:
                print('SELFTEST changed-number not caught', c['id'], flush=True)
                bad += 1
        wrong = ideal_edit({**c, 'req': [{**c['req'][0], 'sec': ['family']}]}) \
            if 'family' not in c['req'][0]['sec'] and 'family' in sections(c['prior']) else None
        if wrong is not None and score_case(c, wrong)['reqs'][0]['placed']:
            print('SELFTEST wrong-section counted as placed', c['id'], flush=True)
            bad += 1
    print(f'self-test: {len(cases)} cases, {bad} failures', flush=True)
    sys.exit(1 if bad else 0)


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument('--cases', type=Path, required=True)
    ap.add_argument('--applied', type=Path)
    ap.add_argument('--out', type=Path)
    ap.add_argument('--self-test', action='store_true')
    args = ap.parse_args()
    cases = {}
    for line in args.cases.read_text().splitlines():
        if line.strip():
            c = json.loads(line)
            cases[c['id']] = c
    if args.self_test:
        self_test(list(cases.values()))
    totals = Counter()
    with args.out.open('w') as fh:
        for line in args.applied.read_text().splitlines():
            if not line.strip():
                continue
            row = json.loads(line)
            s = score_case(cases[row['id']], row['editedNote'])
            fh.write(json.dumps(s) + '\n')
            fh.flush()
            totals['cases'] += 1
            totals['req'] += s['nReq']
            totals['placed'] += s['placed']
            totals['anywhere'] += s['anywhere']
            totals['allPlaced'] += s['placed'] == s['nReq']
            totals['casesLostLine'] += bool(s['lostLines'])
            totals['lostLines'] += len(s['lostLines'])
            totals['priorLines'] += s['priorLines']
            totals['casesLostNumber'] += bool(s['lostNumbers'])
    print(json.dumps(dict(totals)), flush=True)


if __name__ == '__main__':
    main()
