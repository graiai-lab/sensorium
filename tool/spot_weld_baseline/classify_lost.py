"""Split each lost prior line of a spot-weld ADD run: still inside an edited line, or gone.

score_adds.py counts a prior line as lost when no edited line equals it. A
line the model extended in place (a fact appended to it) is counted too,
though its text is all still there. This reads every lost line and says
which: 'extended' when the stripped line is a substring of one edited line,
else 'gone'.

Usage:
  python3 tool/spot_weld_baseline/classify_lost.py --applied <applied.jsonl> \\
      --score <score.tsv> --out <out.tsv>
"""
import argparse
import json
from pathlib import Path


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument('--applied', type=Path, required=True)
    ap.add_argument('--score', type=Path, required=True)
    ap.add_argument('--out', type=Path, required=True)
    args = ap.parse_args()
    applied = {}
    for line in args.applied.read_text().splitlines():
        if line.strip():
            r = json.loads(line)
            applied[r['id']] = [x.strip() for x in r['editedNote'].splitlines()]
    n = {'extended': 0, 'gone': 0}
    with args.out.open('w') as out:
        for line in args.score.read_text().splitlines():
            if not line.strip():
                continue
            r = json.loads(line)
            for lost in r['lostLines']:
                text = lost.strip().lstrip('*- ').strip()
                kind = 'extended' if any(text in e for e in applied[r['id']]) else 'gone'
                n[kind] += 1
                out.write(f"{r['id']}\t{kind}\t{lost.strip()}\n")
                out.flush()
    print(n, flush=True)


if __name__ == '__main__':
    main()
