#!/usr/bin/env python3
"""Two counts over Dart source, for finding one decision written many times.

1. CALLS: for every function or method name called, how many FILES call it.
   A name called from many files is one decision spread across the codebase
   (Grey, 2026-09-22). Flutter/Dart built-ins and locally defined names are
   reported together; the caller reads the list.
2. DECLARATIONS: every name declared in more than one file. A private helper
   (_name) declared in N files is N copies of that helper.

Unlike a repeated-lines census this needs no identical text, so it finds a
prelude written seven different ways.

Writes both TSVs row by row, flushed.
Usage: call_census.py <out_stem> <root> [root ...]
"""
import collections
import pathlib
import re
import sys

SKIP = ('/build/', '.g.dart', '.freezed.dart', '/third_party/',
        '/generated/', '/l10n/', '/fusion_debug/')

# A call: an identifier followed by '(' that is not a declaration and not a
# keyword taking parentheses.
CALL = re.compile(r'(?<![\w.$])(_?[a-z]\w*)\s*\(')
KEYWORDS = {
    'if', 'for', 'while', 'switch', 'catch', 'return', 'assert', 'await',
    'yield', 'throw', 'print', 'super', 'this', 'do', 'else', 'case', 'on',
    'set', 'get', 'when', 'is', 'as', 'in', 'new', 'sync', 'async',
}
# A declaration: a return type then a name then '(' then a body or =>.
DECL = re.compile(
    r'^\s*(?:@\w+\s+)*(?:static\s+|external\s+|abstract\s+)*'
    r'(?:[\w<>,\s\?\[\]\.]+?\s+)?(_?[a-z]\w*)\s*\([^;{]*\)\s*'
    r'(?:async\*?\s*|sync\*\s*)?(?:\{|=>)'
)


def strip_comments(text: str) -> list:
    out, in_block = [], False
    for line in text.splitlines():
        s = line.strip()
        if in_block:
            if '*/' in s:
                in_block = False
            continue
        if s.startswith('/*'):
            in_block = '*/' not in s
            continue
        if s.startswith('//'):
            continue
        out.append(line)
    return out


def main(argv: list) -> int:
    stem = argv[1]
    calls = collections.defaultdict(set)
    decls = collections.defaultdict(set)
    files = 0
    for root in argv[2:]:
        for path in pathlib.Path(root).rglob('*.dart'):
            s = str(path)
            if any(k in s for k in SKIP):
                continue
            files += 1
            lines = strip_comments(path.read_text(errors='replace'))
            for line in lines:
                m = DECL.match(line)
                if m and m.group(1) not in KEYWORDS:
                    decls[m.group(1)].add(s)
            body = '\n'.join(lines)
            for name in CALL.findall(body):
                if name in KEYWORDS:
                    continue
                calls[name].add(s)
    with open(f'{stem}_calls.tsv', 'w') as fh:
        fh.write('name\tcalling_files\tdeclared_in_files\tfiles\n')
        fh.flush()
        for name, where in sorted(calls.items(), key=lambda kv: -len(kv[1])):
            fh.write(f'{name}\t{len(where)}\t{len(decls.get(name, ()))}\t'
                     f'{" ".join(sorted(where))}\n')
            fh.flush()
    with open(f'{stem}_decls.tsv', 'w') as fh:
        fh.write('name\tdeclared_in_files\tcalling_files\tfiles\n')
        fh.flush()
        for name, where in sorted(decls.items(), key=lambda kv: -len(kv[1])):
            if len(where) < 2:
                continue
            fh.write(f'{name}\t{len(where)}\t{len(calls.get(name, ()))}\t'
                     f'{" ".join(sorted(where))}\n')
            fh.flush()
    print(f'{files} files', flush=True)
    return 0


if __name__ == '__main__':
    sys.exit(main(sys.argv))
