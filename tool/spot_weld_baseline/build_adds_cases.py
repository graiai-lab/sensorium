"""Build the spot-weld ADD cases: Gemma's draft + a dictation of what it missed.

Spot-weld here means adding what the draft left out (Grey, 2026-10-15:
"for now, we'll just add things"). Each case is:

  prior      Gemma's saved draft for one harness case, from the best Linux
             run of its note type (ARMS below; consult has no data)
  dictation  the facts that draft missed, as a clinician would say them,
             hand-written from the anchor scorer's miss list
  req        one requirement per dictated fact: target sections and
             any-of phrases, at least one of which must appear

The authored file (test/fixtures/spot_weld_adds/authored.jsonl) also keeps,
per case, every missed fact NOT dictated (drop, with the reason) and every
missed fact folded into another requirement (merged), so all 501 anchor
misses are accounted for.

Gates, run on every requirement before a case is written (matching rules
in adds_match.py):
  absent     no any-of phrase already appears in the requirement's target
             sections of the prior, so the requirement cannot be met by
             incidental rewording of text that was already there
  reachable  at least one any-of phrase appears in the dictation, so a
             model that copies the dictation verbatim can meet it
  sections   every target section key is a known section, and the prior
             has at least one of them as a header

Usage:
  python3 tool/spot_weld_baseline/build_adds_cases.py
Writes test/fixtures/spot_weld_adds/cases.jsonl, one line per case, flushed.
Exits 1 if any gate fails, listing every failure.
"""
import hashlib
import json
import sys
from pathlib import Path

from adds_match import SECTION_HEADERS
from adds_match import count_in
from adds_match import section_text
from adds_match import sections

SCRIPT_DIR = Path(__file__).resolve().parent
REPO = SCRIPT_DIR.parent.parent
FIXTURES = REPO / 'test' / 'fixtures' / 'spot_weld_adds'
RUNS = REPO.parent / 'thalamus' / 'harness' / 'runs'
# The best Linux run of each note type with drafts. Consult has no
# conversation data, so no drafts and no cases.
ARMS = {'va_': 'linux_multipass_group', 'adm_': 'linux_admission40_C2',
        'er_': 'linux_er40_base', 'ip_': 'linux_ip40_base',
        'oi_': 'linux_oi40_base'}


def drafts(arm: str) -> dict[str, str]:
    """Every case's draft note in one saved harness run."""
    out = {}
    for line in (RUNS / f'{arm}.jsonl').read_text().splitlines():
        if line.strip():
            d = json.loads(line)
            out[d['id']] = d.get('note') or d.get('output') or ''
    return out


def main() -> None:
    notes = {}
    for arm in ARMS.values():
        notes.update(drafts(arm))
    failures = []
    n_cases = n_req = 0
    with (FIXTURES / 'cases.jsonl').open('w') as out:
        for line in (FIXTURES / 'authored.jsonl').read_text().splitlines():
            a = json.loads(line)
            arm = next(v for k, v in ARMS.items() if a['id'].startswith(k))
            prior = notes[a['id']].strip()
            prior_secs = sections(prior)
            for r in a['req']:
                unknown = [k for k in r['sec'] if k not in SECTION_HEADERS]
                if unknown or not any(k in prior_secs for k in r['sec']):
                    failures.append(f"{a['id']}: '{r['fact']}' sections {r['sec']} not in prior")
                target = section_text(prior, r['sec'])
                present = [p for p in r['any'] if count_in(target, [p])]
                if present:
                    failures.append(f"{a['id']}: '{r['fact']}' already in prior via {present}")
                if not count_in(a['dictation'], r['any']):
                    failures.append(f"{a['id']}: '{r['fact']}' unreachable from dictation")
            if not a['req']:
                continue
            out.write(json.dumps({
                'id': a['id'],
                'arm': arm,
                'priorSha256': hashlib.sha256(prior.encode()).hexdigest(),
                'prior': prior,
                'dictation': a['dictation'],
                'req': a['req'],
            }, ensure_ascii=False) + '\n')
            out.flush()
            n_cases += 1
            n_req += len(a['req'])
    print(f'{n_cases} cases, {n_req} requirements', flush=True)
    for f in failures:
        print('GATE', f, flush=True)
    sys.exit(1 if failures else 0)


if __name__ == '__main__':
    main()
