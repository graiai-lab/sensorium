"""Write the spot-weld ADD dictations as a plain review file for Grey.

One block per case: the dictation, what each requirement checks, and every
missed fact left out (with why) or folded into another requirement.

Usage:
  python3 tool/spot_weld_baseline/render_dictations.py
Writes /home/grey/dev/graiai/review/spot_weld_dictations.txt.
"""
import json
from pathlib import Path

SCRIPT_DIR = Path(__file__).resolve().parent
AUTHORED = SCRIPT_DIR.parent.parent / 'test' / 'fixtures' / 'spot_weld_adds' / 'authored.jsonl'
OUT = SCRIPT_DIR.parents[2] / 'review' / 'spot_weld_dictations.txt'


def main() -> None:
    rows = [json.loads(x) for x in AUTHORED.read_text().splitlines() if x.strip()]
    n_req = sum(len(r['req']) for r in rows)
    n_drop = sum(len(r['drop']) for r in rows)
    n_merged = sum(len(r.get('merged', [])) for r in rows)
    with OUT.open('w') as fh:
        fh.write(
            'Spot-weld ADD dictations, for your check before they count.\n'
            f'{len(rows)} cases, by note type: '
            + ', '.join(f'{p} {sum(r["id"].startswith(p) for r in rows)}'
                        for p in ('va_', 'adm_', 'er_', 'ip_', 'oi_'))
            + ' (follow-up, admission, ED, inpatient, new patient).\n'
            'Each draft is the best Linux run of its type; consult has no data.\n'
            f'{n_req} dictated facts. {n_drop} missed facts left out, each with why. '
            f'{n_merged} folded into another requirement.\n'
            'A case with no dictation has nothing the draft truly missed; it is not run.\n'
            'Corrections of wrong statements are out (add-only, your call 2026-10-15); '
            'where a missed fact would contradict the draft it is left out and says so.\n'
            'REQ line: the sections it must land in, then the words that count (any one).\n'
            'What to check: is each dictation clinically right, and would you say it this way?\n\n')
        for r in rows:
            fh.write(f"=== {r['id']}\n")
            fh.write(f"DICTATION: {r['dictation'] or '(none)'}\n")
            for q in r['req']:
                fh.write(f"  REQ  {q['fact']}  [{', '.join(q['sec'])}]  "
                         f"{' | '.join(q['any'])}\n")
            for d in r['drop']:
                fh.write(f"  LEFT OUT  {d['fact']}  -- {d['why']}\n")
            for m in r.get('merged', []):
                fh.write(f"  FOLDED IN  {m}\n")
            fh.write('\n')
            fh.flush()
    print(f'wrote {OUT}', flush=True)


if __name__ == '__main__':
    main()
