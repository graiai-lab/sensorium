"""Compare spot-weld ADD runs by note type, from their applied and score files.

Per run and note type: requirements placed in their target section, cases
with every requirement placed, notes returned unchanged (isNoop, or equal
to the prior line by line once each line is stripped: section assembly
trims a section's first-line indent), lines of the prior lost, and the
newSection requirements placed.

Usage:
  python3 tool/spot_weld_baseline/compare_adds.py --cases <cases.jsonl> \\
      --run base=<applied.jsonl>:<score.tsv> --run everyFact=... --out <out.tsv>
Writes one TSV line per (run, note type) plus an 'all' line per run, flushed.
"""
import argparse
import json
from collections import defaultdict
from pathlib import Path


def jsonl(path: Path) -> list[dict]:
    """Every row of a JSON-lines file."""
    return [json.loads(line) for line in path.read_text().splitlines() if line.strip()]


def stripped(text: str) -> list[str]:
    """The non-blank lines of text, each stripped."""
    return [x.strip() for x in text.splitlines() if x.strip()]


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument('--cases', type=Path, required=True)
    ap.add_argument('--run', action='append', required=True,
                    help='label=applied.jsonl:score.tsv')
    ap.add_argument('--out', type=Path, required=True)
    args = ap.parse_args()
    cases = {c['id']: c for c in jsonl(args.cases)}
    cols = ['run', 'type', 'cases', 'req', 'placed', 'allPlaced', 'unchanged',
            'casesLostLine', 'lostLines', 'newSectionReq', 'newSectionPlaced']
    with args.out.open('w') as out:
        out.write('\t'.join(cols) + '\n')
        print('\t'.join(cols), flush=True)
        for spec in args.run:
            label, paths = spec.split('=', 1)
            applied_path, score_path = paths.split(':', 1)
            applied = {r['id']: r for r in jsonl(Path(applied_path))}
            scores = {r['id']: r for r in jsonl(Path(score_path))}
            if set(applied) != set(cases) or set(scores) != set(cases):
                raise SystemExit(f'{label}: case ids differ from {args.cases}')
            agg = defaultdict(lambda: defaultdict(int))
            for cid, c in cases.items():
                s, a = scores[cid], applied[cid]
                if len(s['reqs']) != len(c['req']):
                    raise SystemExit(f'{label} {cid}: {len(s["reqs"])} scored reqs, '
                                     f'{len(c["req"])} in cases')
                for key in (c['noteType'], 'all'):
                    g = agg[key]
                    g['cases'] += 1
                    g['req'] += s['nReq']
                    g['placed'] += s['placed']
                    g['allPlaced'] += int(s['placed'] == s['nReq'])
                    same = a.get('isNoop') is True or stripped(a['editedNote']) == stripped(c['prior'])
                    g['unchanged'] += int(same)
                    g['casesLostLine'] += int(bool(s['lostLines']))
                    g['lostLines'] += len(s['lostLines'])
                    for req, sr in zip(c['req'], s['reqs']):
                        if req['newSection']:
                            g['newSectionReq'] += 1
                            g['newSectionPlaced'] += int(sr['placed'])
            for key in sorted(agg, key=lambda k: (k == 'all', k)):
                line = '\t'.join([label, key] + [str(agg[key][c]) for c in cols[2:]])
                out.write(line + '\n')
                out.flush()
                print(line, flush=True)


if __name__ == '__main__':
    main()
