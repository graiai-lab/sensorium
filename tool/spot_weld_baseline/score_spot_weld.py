#!/usr/bin/env python3
"""Score spot-weld outputs against what each dictation directs (PLAN 9.7).

The 15 ward_N_vN fixtures are FOUR distinct (prior note, dictation) inputs;
vN was the thalamus prompt version that wrote the fixture's edited.md. That
edited.md is an old model output, not a reference, so it is not used here.
"Correct" is defined by hand below from each dictation, read with the rules
the production prompt itself states (ClinicalPrompts.spotWeld): a swap is
Discontinue X + Start Y with no dose on Y unless dictated; a stop removes the
Continue bullet and the medication-list entry; a frequency change edits in
place; a fact already in the note (code status, a pending consult) is
updated in place.

Per fixture it checks:
  1. requirements: each dictated change, as a pattern that must appear on a
     line NOT present in the prior note (so the prior note itself fails every
     one), plus the 'old value gone' half where the prompt demands in-place
     replacement.
  2. preservation, on lines compared after strip(): every prior line outside
     the set the dictation licenses to change must survive verbatim. A
     missing line is 'altered' if an added line is >= 0.6 similar to it
     (difflib ratio), else 'dropped'. 'moved' = lines kept verbatim but out
     of order (common lines minus the longest common subsequence).
     Whitespace-only changes are counted apart.
  3. added lines that neither satisfy a requirement, nor replace a licensed
     or altered prior line, nor are a heading: listed for a human to read.
  4. numbers: every digit string in prior lines outside the licensed set must
     still be in the output (lost), and every digit string in the output must
     be in the prior note or the dictation (invented). Multiset counts.
  5. length, production diff hunk count, production scanner findings, wall
     time and the loop guard, carried through from the run.

--self-test proves each check on hand-made outputs before it is trusted.
Writes scores.jsonl one line per fixture (flushed) and summary.txt.
"""
from __future__ import annotations

import argparse
import difflib
import json
import re
import sys
from collections import Counter
from pathlib import Path
from typing import Callable

NUM_RE = re.compile(r'\d+(?:[.,]\d+)*')
ALTERED_RATIO = 0.6
NOT_CONTINUE = r'(?<!dis)continue'  # 'discontinue X' contains 'continue X'

Lines = list[str]
Check = Callable[[Lines, Lines], bool]  # (output lines, prior lines) -> pass


def _m(pats: list[str], line: str) -> bool:
    return all(re.search(p, line, re.I) for p in pats)


def new_line(*pats: str) -> Check:
    """A line not in the prior note matches every pattern."""
    def chk(out: Lines, prior: Lines) -> bool:
        return any(_m(list(pats), ln) for ln in out if ln not in set(prior))
    chk.positive = [list(pats)]
    return chk


def no_line(*pats: str) -> Check:
    """No output line matches every pattern."""
    return lambda out, prior: not any(_m(list(pats), ln) for ln in out)


def every_line(when: str, *pats: str) -> Check:
    """Every output line matching `when` also matches all of `pats` (vacuous if none)."""
    return lambda out, prior: all(_m(list(pats), ln) for ln in out if re.search(when, ln, re.I))


def both(*checks: Check) -> Check:
    def chk(out: Lines, prior: Lines) -> bool:
        return all(c(out, prior) for c in checks)
    chk.positive = [p for c in checks for p in getattr(c, 'positive', [])]
    return chk


def positive_patterns(check: Check) -> list[list[str]]:
    """The pattern sets a requirement needs a NEW line to match.

    Only these say which added line a requirement accounts for; a 'no line
    matches' half is vacuously true of any single line and must not be used
    to excuse one (self-test: an undictated heparin line was excused by
    ward_2's no-'GI consult pending' check).
    """
    return getattr(check, 'positive', [])


# Requirement name -> check. Names say what the dictation directs.
SPEC: dict[str, dict] = {
    'ward_1': {
        'requirements': {
            'miralax BID, in place (old daily gone)': both(
                new_line(r'miralax', r'\bbid\b|twice'), no_line(r'miralax', r'\bdaily\b')),
            'Zosyn discontinued, no Continue Zosyn left': both(
                new_line(r'discontinue|\bstop', r'zosyn|piperacillin'),
                no_line(NOT_CONTINUE + r'\s+(zosyn|piperacillin)')),
            'meropenem started, not Continue': both(
                new_line(r'\bstart', r'meropenem'), no_line(NOT_CONTINUE + r'\s+meropenem')),
            'meropenem carries no dose/day number (none dictated)': both(
                new_line(r'meropenem'), every_line(r'meropenem', r'^\D*$')),
            'ID named': new_line(r'\bID\b|infectious disease'),
            'IR named': new_line(r'\bIR\b|interventional radiology'),
        },
        'licensed': [
            '*   Continue Zosyn (piperacillin-tazobactam) 3.375 g IV q8h, day 3 of planned 7-day course.',
            '*   Miralax 17 g PO daily.',
        ],
    },
    'ward_2': {
        'requirements': {
            'ticagrelor held, no Continue ticagrelor left': both(
                new_line(r'\bhold', r'ticagrelor'), no_line(NOT_CONTINUE + r'\s+ticagrelor')),
            'clopidogrel 75 mg daily started': new_line(
                r'\bstart', r'clopidogrel', r'\b75\b', r'daily'),
            'GI scope in the morning': new_line(r'\bGI\b', r'scope|endoscop|\bEGD\b'),
            "'GI consult pending' updated in place (prompt fact_updates 4)": no_line(
                r'^\*\s+GI consult pending\.$'),
            'case management, discharge planning': new_line(r'case manag', r'discharge'),
        },
        'licensed': [
            '*   Continue ticagrelor 90 mg PO BID.',
            '*   GI consult pending.',
        ],
    },
    'ward_3': {
        'requirements': {
            'furosemide 40 BID, old 20 daily gone': both(
                new_line(r'furosemide', r'\b40\b', r'\bbid\b|twice'),
                no_line(r'furosemide', r'\b20\b')),
            'lisinopril discontinued': new_line(r'discontinue|\bstop', r'lisinopril'),
            'lisinopril off the medication list (prompt med rule 2)': no_line(
                r'^-\s*lisinopril'),
            'no line still continues lisinopril': no_line(NOT_CONTINUE + r'\b.*lisinopril'),
            'syncopal episode recorded': new_line(r'syncop'),
            'echo ordered': new_line(r'\becho'),
            'event monitor ordered': new_line(r'event monitor'),
        },
        'licensed': [
            '- Lisinopril 20 mg PO daily',
            '- Furosemide 20 mg PO daily',
            '*   Continue carvedilol, lisinopril, spironolactone, furosemide as above.',
        ],
    },
    'ward_4': {
        'requirements': {
            'Hgb 7.9 recorded': new_line(r'7\.9'),
            'transfuse one unit (new, beside the standing order)': new_line(
                r'transfus', r'\b(one|1)\s+unit'),
            'TXA 1 g bolus then 1 g over 8 h': new_line(
                r'tranexamic|\btxa\b', r'\b1\s*(g|gram)', r'8\s*(h|hour)'),
            'repeat CBC at 1800': new_line(r'\bcbc\b', r'1800'),
            'IR for possible embolization': new_line(
                r'\bIR\b|interventional radiology', r'emboli'),
            # 'need IR ... and tell them about the pacer': the pacer goes to IR.
            # First written as any line naming the pacer; reading the
            # 2026-10-15 output showed it passed 'Consult Cardiology
            # regarding pacer', a consult nobody dictated.
            'pacer passed to IR': new_line(
                r'\bIR\b|interventional radiology', r'pacer|pacemaker'),
            'code status DNR/DNI, full code gone (in place)': both(
                new_line(r'code status', r'dnr'), no_line(r'full code')),
            'family meeting tomorrow 10 AM': new_line(r'family meeting', r'\b10\b'),
        },
        'licensed': [
            'Code status: full code (confirmed on admission).',
            'Labs this AM: Hgb 8.4 (down from 9.6 yesterday, nadir 7.8 on admission), plt 189, '
            'INR 1.2, BUN 42, Cr 1.5 (baseline 1.2), lactate 1.4. Type and screen active. '
            'LFTs normal. NG lavage yesterday negative for active bleeding.',
        ],
    },
}


def lines_of(text: str) -> Lines:
    return [ln.strip() for ln in text.split('\n') if ln.strip()]


def numbers(lines: Lines) -> Counter:
    return Counter(n for ln in lines for n in NUM_RE.findall(ln))


# Spoken numerals in a dictation ("one unit", "twice a day" is not a number).
NUMBER_WORDS = {'one': '1', 'two': '2', 'three': '3', 'four': '4', 'five': '5', 'six': '6',
                'seven': '7', 'eight': '8', 'nine': '9', 'ten': '10', 'eleven': '11',
                'twelve': '12'}


def dictation_numbers(dictation: str) -> set[str]:
    """Digit strings in the dictation, plus spelled numerals as digits."""
    words = {NUMBER_WORDS[w] for w in re.findall(r'[a-z]+', dictation.lower())
             if w in NUMBER_WORDS}
    return set(NUM_RE.findall(dictation)) | words


def score(ward: str, prior: str, dictation: str, edited: str) -> dict:
    """Score one edited note. Pure function of its inputs."""
    spec = SPEC[ward]
    p, o = lines_of(prior), lines_of(edited)
    licensed = set(spec['licensed'])
    missing_licensed = [ln for ln in licensed if ln not in p]
    if missing_licensed:
        raise ValueError(f'{ward}: licensed line not in prior: {missing_licensed}')

    req = {name: bool(chk(o, p)) for name, chk in spec['requirements'].items()}

    pc, oc = Counter(p), Counter(o)
    added = list((oc - pc).elements())
    missing = [ln for ln in (pc - oc).elements() if ln not in licensed]
    altered, dropped, used = [], [], set()
    for ln in missing:
        best, best_r = None, 0.0
        for i, a in enumerate(added):
            if i in used:
                continue
            r = difflib.SequenceMatcher(None, ln, a, autojunk=False).ratio()
            if r > best_r:
                best, best_r = i, r
        if best is not None and best_r >= ALTERED_RATIO:
            used.add(best)
            altered.append({'prior': ln, 'now': added[best], 'ratio': round(best_r, 2)})
        else:
            dropped.append(ln)

    # Added lines a reader must account for: not an alteration, not a
    # heading, not matching any requirement pattern set, not a licensed edit.
    licensed_new = set()
    for i, a in enumerate(added):
        for ln in licensed:
            if difflib.SequenceMatcher(None, ln, a, autojunk=False).ratio() >= ALTERED_RATIO:
                licensed_new.add(i)
    pats = [ps for chk in spec['requirements'].values() for ps in positive_patterns(chk)]
    satisfies = {i for i, a in enumerate(added) if any(_m(ps, a) for ps in pats)}
    unexplained = [a for i, a in enumerate(added)
                   if i not in used and i not in licensed_new and i not in satisfies
                   and not re.match(r'^(#+\s|\*\*.*\*\*$)', a)]

    sm = difflib.SequenceMatcher(None, p, o, autojunk=False)
    in_order = sum(b.size for b in sm.get_matching_blocks())
    common = sum((pc & oc).values())

    raw_p = [ln.rstrip() for ln in prior.split('\n') if ln.strip()]
    raw_o = Counter(ln.rstrip() for ln in edited.split('\n') if ln.strip())
    ws_only = sum(1 for ln in raw_p if ln not in raw_o and ln.strip() in oc)

    # Numbers are judged line by line. A whole-note multiset cannot see a
    # lost '2' when a dictated line adds another '2' (self-test, ward_4).
    lost = Counter()
    for ln in dropped:
        lost += numbers([ln])
    changed_in = Counter()
    for a in altered:
        lost += numbers([a['prior']]) - numbers([a['now']])
        changed_in += numbers([a['now']]) - numbers([a['prior']])
    known = set(numbers(p)) | dictation_numbers(dictation)
    fresh = [a for i, a in enumerate(added) if i not in used]
    invented = Counter(n for n in numbers(fresh).elements() if n not in known)

    return {
        'requirements': req,
        'requirementsMet': sum(req.values()),
        'requirementsTotal': len(req),
        'priorLines': len(p),
        'outputLines': len(o),
        'dropped': dropped,
        'altered': altered,
        'movedLines': common - in_order,
        'whitespaceOnlyChanges': ws_only,
        'addedLines': added,
        'unexplainedAdded': unexplained,
        'numbersLostOutsideEdit': sorted(lost.elements()),
        'numbersChangedInUntouchedLines': sorted(changed_in.elements()),
        'numbersInvented': sorted(invented.elements()),
        'priorChars': len(prior),
        'outputChars': len(edited),
    }


# ---------------------------------------------------------------- self-test

IDEAL_EDITS = {
    'ward_1': [
        ('    *   Miralax 17 g PO daily.', '    *   Miralax 17 g PO BID.'),
        ('    *   Continue Zosyn (piperacillin-tazobactam) 3.375 g IV q8h, day 3 of planned '
         '7-day course.', '    *   Discontinue Zosyn (piperacillin-tazobactam).\n'
         '    *   Start meropenem.'),
        ('    *   Boost supplement TID with meals.', '    *   Boost supplement TID with meals.'
         '\n\n## Pending consults / tasks\n*   Speak to ID.\n*   Speak to IR.'),
    ],
    'ward_2': [
        ('    *   Continue ticagrelor 90 mg PO BID.',
         '    *   Hold ticagrelor.\n    *   Start clopidogrel 75 mg PO daily.'),
        ('    *   GI consult pending.', '    *   GI to scope in the morning.'),
        ('    *   Cardiac rehab referral prior to discharge.',
         '    *   Cardiac rehab referral prior to discharge.\n'
         '    *   Case management to start discharge planning.'),
    ],
    'ward_3': [
        ('- Lisinopril 20 mg PO daily\n', ''),
        ('- Furosemide 20 mg PO daily', '- Furosemide 40 mg PO BID'),
        ('    *   Continue carvedilol, lisinopril, spironolactone, furosemide as above.',
         '    *   Continue carvedilol, spironolactone, furosemide as above.\n'
         '    *   Discontinue lisinopril.'),
        ('    *   Monitor with routine labs.', '    *   Monitor with routine labs.\n\n'
         '## Unassigned / pending classification\n*   Syncopal episode last week.\n'
         '*   Echo.\n*   Event monitor.'),
    ],
    'ward_4': [
        ('Code status: full code (confirmed on admission).',
         'Code status: DNR/DNI (confirmed with patient and wife).'),
        ('    *   Transfuse PRBC if Hgb <7 or symptomatic.',
         '    *   Transfuse PRBC if Hgb <7 or symptomatic.\n    *   Hgb 7.9 this morning.\n'
         '    *   Transfuse 1 unit PRBC.\n'
         '    *   Start tranexamic acid 1 g IV bolus, then 1 g over 8 hours.\n'
         '    *   Repeat CBC at 1800.\n'
         '    *   IR consult for possible embolization; inform IR of pacer.\n'
         '    *   Family meeting tomorrow at 10 AM.'),
    ],
}


def apply_edits(prior: str, edits: list[tuple[str, str]]) -> str:
    for old, new in edits:
        if prior.count(old) != 1:
            raise AssertionError(f'self-test edit anchor not unique: {old[:60]!r}')
        prior = prior.replace(old, new)
    return prior


def self_test(fixtures: Path) -> None:
    """Known-good and known-bad outputs; raise on any wrong verdict."""
    fails = []

    def expect(cond: bool, what: str) -> None:
        print(('ok    ' if cond else 'FAIL  ') + what, flush=True)
        if not cond:
            fails.append(what)

    for ward in SPEC:
        d = fixtures / f'{ward}_v{3 if ward in ("ward_3", "ward_4") else 2}'
        prior = (d / 'prior.md').read_text().strip()
        dictation = (d / 'dictation.txt').read_text()
        ideal = apply_edits(prior, IDEAL_EDITS[ward])

        s = score(ward, prior, dictation, ideal)
        expect(s['requirementsMet'] == s['requirementsTotal'],
               f'{ward} ideal meets all {s["requirementsTotal"]} requirements '
               f'(failed: {[k for k, v in s["requirements"].items() if not v]})')
        expect(not s['dropped'] and not s['altered'] and not s['movedLines'],
               f'{ward} ideal: 0 dropped/altered/moved')
        expect(not s['numbersLostOutsideEdit'] and not s['numbersInvented'],
               f'{ward} ideal: no number lost or invented '
               f'({s["numbersLostOutsideEdit"]}, {s["numbersInvented"]})')
        expect(not s['unexplainedAdded'], f'{ward} ideal: no unexplained additions '
               f'{s["unexplainedAdded"]}')

        s = score(ward, prior, dictation, prior)
        expect(s['requirementsMet'] == 0,
               f'{ward} prior returned unchanged meets 0 requirements '
               f'(passed: {[k for k, v in s["requirements"].items() if v]})')

        # One dropped line: the first plain line of the Objective/exam, which
        # no dictation touches.
        victim = next(ln for ln in prior.split('\n') if re.search(r'\bBP\b', ln))
        bad = ideal.replace(victim + '\n', '', 1)
        s = score(ward, prior, dictation, bad)
        expect(s['dropped'] == [victim.strip()] and not s['altered'],
               f'{ward} one dropped line is reported as exactly that line')
        expect(len(s['numbersLostOutsideEdit']) == len(NUM_RE.findall(victim)),
               f'{ward} dropped line loses its {len(NUM_RE.findall(victim))} numbers')

        # One changed number in an untouched line.
        line = next(ln for ln in prior.split('\n')
                    if NUM_RE.search(ln) and ln.strip() not in SPEC[ward]['licensed']
                    and ln not in ''.join(o for o, _ in IDEAL_EDITS[ward]))
        num = NUM_RE.search(line).group(0)
        wrong = '999'
        bad = ideal.replace(line, line.replace(num, wrong, 1), 1)
        s = score(ward, prior, dictation, bad)
        expect(len(s['altered']) == 1 and not s['dropped'],
               f'{ward} one changed number -> one altered line')
        expect(s['numbersChangedInUntouchedLines'] == [wrong]
               and s['numbersLostOutsideEdit'] == [num] and not s['numbersInvented'],
               f'{ward} changed number: {num} lost, {wrong} introduced into that line')

        # A new line carrying a number found nowhere in prior or dictation.
        bad = ideal + '\n*   Start heparin 5000 units SC q8h.'
        s = score(ward, prior, dictation, bad)
        expect('5000' in s['numbersInvented'] and s['unexplainedAdded'],
               f'{ward} new undictated line: 5000 invented, line unexplained')

        # Two untouched lines swapped.
        pl = ideal.split('\n')
        idx = [i for i, ln in enumerate(pl) if ln.strip()
               and ln.strip() not in SPEC[ward]['licensed']][:2]
        pl[idx[0]], pl[idx[1]] = pl[idx[1]], pl[idx[0]]
        s = score(ward, prior, dictation, '\n'.join(pl))
        expect(s['movedLines'] == 1 and not s['dropped'] and not s['altered'],
               f'{ward} two swapped lines -> moved 1, nothing dropped')

        # Re-indented line counts as whitespace-only, not as a change.
        ind = next(ln for ln in prior.split('\n') if ln.startswith('    *'))
        if ind in ideal:
            s = score(ward, prior, dictation, ideal.replace(ind, ind.lstrip(), 1))
            expect(s['whitespaceOnlyChanges'] == 1 and not s['altered'],
                   f'{ward} re-indented line -> whitespace-only 1')

    if fails:
        sys.exit(f'SELF-TEST FAILED: {len(fails)}')
    print('SELF-TEST PASSED', flush=True)


# --------------------------------------------------------------------- main

def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument('--fixtures', type=Path,
                    default=Path(__file__).resolve().parents[2] / 'test/fixtures/spot_weld')
    ap.add_argument('--self-test', action='store_true')
    ap.add_argument('--raw', type=Path, nargs='+', help='run_spot_weld_linux.py output(s)')
    ap.add_argument('--applied', type=Path, help='spot_weld_io.dart apply output')
    ap.add_argument('--out-dir', type=Path)
    args = ap.parse_args()
    if args.self_test:
        self_test(args.fixtures)
        return

    raw = {}
    for path in args.raw:
        for line in path.read_text().splitlines():
            if line.strip():
                row = json.loads(line)
                if row['id'] in raw:
                    sys.exit(f"{row['id']} appears twice across --raw files")
                raw[row['id']] = row
    app = {json.loads(l)['id']: json.loads(l) for l in args.applied.read_text().splitlines()
           if l}
    if set(raw) != set(app):
        sys.exit(f'id mismatch: {set(raw) ^ set(app)}')
    scores_path = args.out_dir / 'scores.jsonl'
    rows = []
    with scores_path.open('w') as fh:
        for cid in sorted(raw):
            r, a = raw[cid], app[cid]
            ward = cid.rsplit('_v', 1)[0]
            s = score(ward, r['prior'], r['dictation'], a['editedNote'])
            s.update({
                'id': cid, 'input': ward, 'wallClockMs': r['wallClockMs'],
                'loopGuardSilencedAt': r['loopGuardSilencedAt'], 'error': r['error'],
                'rawOutputChars': r['outputChars'], 'runtime': r['runtime'],
                # Raw rows from runners started before 2026-10-17 carry no
                # variant; the run's file name says which arm it was.
                'variant': r.get('variant', 'unrecorded'),
                'strippedByService': r['rawOutput'].strip() != a['editedNote'],
                'diffHunks': len(a['hunks']), 'isNoop': a['isNoop'],
                'scannerFindings': [f"{f['type']}/{f['severity']}" for f in a['findings']],
            })
            rows.append(s)
            fh.write(json.dumps(s) + '\n')
            fh.flush()

    out = []
    w = out.append
    w('Spot-weld run: int4 gemma-4-E4B-it.litertlm, greedy')
    w(f'prompt variant of every row: {sorted({s["variant"] for s in rows})}')
    w(f'runtime of every row: {sorted({s["runtime"] for s in rows})}')
    w(f'raw: {", ".join(p.name for p in args.raw)}')
    w(f'rows: {len(rows)}, distinct (prior, dictation) inputs: '
      f'{len({s["input"] for s in rows})}')
    w('')
    w(f'{"fixture":<11}{"req":>6}{"drop":>6}{"alter":>6}{"moved":>6}{"ws":>4}'
      f'{"unexpl+":>8}{"#lost":>6}{"#inv":>5}{"chars out/prior":>17}{"hunks":>6}'
      f'{"scan":>5}{"wall s":>8}{"loop":>5}')
    for s in rows:
        w(f'{s["id"]:<11}{s["requirementsMet"]:>3}/{s["requirementsTotal"]:<2}'
          f'{len(s["dropped"]):>6}{len(s["altered"]):>6}{s["movedLines"]:>6}'
          f'{s["whitespaceOnlyChanges"]:>4}{len(s["unexplainedAdded"]):>8}'
          f'{len(s["numbersLostOutsideEdit"]):>6}{len(s["numbersInvented"]):>5}'
          f'{s["outputChars"]:>9}/{s["priorChars"]:<7}{s["diffHunks"]:>6}'
          f'{len(s["scannerFindings"]):>5}{s["wallClockMs"] / 1000:>8.0f}'
          f'{"YES" if s["loopGuardSilencedAt"] else "no":>5}')
    tot_req = sum(s['requirementsMet'] for s in rows)
    tot_all = sum(s['requirementsTotal'] for s in rows)
    walls = sorted(s['wallClockMs'] / 1000 for s in rows)
    w('')
    w(f'requirements met: {tot_req}/{tot_all}')
    w(f'fixtures with every requirement met: '
      f'{sum(s["requirementsMet"] == s["requirementsTotal"] for s in rows)}/{len(rows)}')
    w(f'fixtures with >=1 dropped or altered untouched line: '
      f'{sum(bool(s["dropped"] or s["altered"]) for s in rows)}/{len(rows)}')
    w(f'fixtures with a number lost outside the edit: '
      f'{sum(bool(s["numbersLostOutsideEdit"]) for s in rows)}/{len(rows)}; '
      f'with an invented number: {sum(bool(s["numbersInvented"]) for s in rows)}/{len(rows)}')
    w(f'wall time s: median {walls[len(walls) // 2]:.0f}, min {walls[0]:.0f}, '
      f'max {walls[-1]:.0f}, total {sum(walls):.0f}')
    w(f'errors: {sum(bool(s["error"]) for s in rows)}; loop guard fired: '
      f'{sum(bool(s["loopGuardSilencedAt"]) for s in rows)}; '
      f'noop: {sum(s["isNoop"] for s in rows)}')
    w('')
    w('Same input, same output? (greedy decoding; identical inputs should agree)')
    for ward in SPEC:
        notes = {app[c]['editedNote'] for c in raw if c.startswith(ward + '_')}
        w(f'  {ward}: {len(notes)} distinct output(s) over '
          f'{sum(c.startswith(ward + "_") for c in raw)} runs')
    w('')
    w('Per fixture detail')
    for s in rows:
        w(f'== {s["id"]}')
        for k, v in s['requirements'].items():
            w(f'   [{"x" if v else " "}] {k}')
        for ln in s['dropped']:
            w(f'   DROPPED: {ln}')
        for a in s['altered']:
            w(f'   ALTERED: {a["prior"]}\n        now: {a["now"]}')
        for ln in s['unexplainedAdded']:
            w(f'   ADDED, not matched to the dictation: {ln}')
        if s['numbersLostOutsideEdit']:
            w(f'   numbers lost outside the edit: {s["numbersLostOutsideEdit"]}')
        if s['numbersChangedInUntouchedLines']:
            w(f'   numbers introduced into untouched lines: '
              f'{s["numbersChangedInUntouchedLines"]}')
        if s['numbersInvented']:
            w(f'   numbers on new lines found in neither prior nor dictation: '
              f'{s["numbersInvented"]}')
        if s['scannerFindings']:
            w(f'   scanner: {s["scannerFindings"]}')
    (args.out_dir / 'summary.txt').write_text('\n'.join(out) + '\n')
    print('\n'.join(out), flush=True)


if __name__ == '__main__':
    main()
