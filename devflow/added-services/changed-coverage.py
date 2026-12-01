#!/usr/bin/env python3
"""Check instrumented changed lines against the saved working-tree baseline."""
import argparse
import difflib
import json
from pathlib import Path

parser = argparse.ArgumentParser()
parser.add_argument('lcov', type=Path)
parser.add_argument('--source-root', type=Path, required=True)
parser.add_argument('--baseline', type=Path, required=True)
parser.add_argument('--output', type=Path, required=True)
args = parser.parse_args()
root = args.source_root.resolve()
coverage = {}
for row in args.lcov.read_text().splitlines():
    if row.startswith('SF:'):
        path = Path(row[3:]).resolve()
        coverage.setdefault(path, {})
    elif row.startswith('DA:'):
        line, hits, *_ = row[3:].split(',')
        coverage[path][int(line)] = int(hits)

rows = []
for old in sorted(args.baseline.rglob('*.swift')):
    rel = old.relative_to(args.baseline)
    new = root / rel
    added = set()
    matcher = difflib.SequenceMatcher(None, old.read_text().splitlines(), new.read_text().splitlines(), autojunk=False)
    for op, _, _, first, end in matcher.get_opcodes():
        if op in ('replace', 'insert'):
            added.update(range(first + 1, end + 1))
    if new not in coverage:
        raise SystemExit('Missing coverage: ' + str(rel))
    executable = added & coverage[new].keys()
    missed = sorted(i for i in executable if coverage[new][i] == 0)
    rows.append(dict(path=str(rel), changed=len(added), executable=len(executable),
                     covered=len(executable) - len(missed), missed=missed))
count = sum(row['executable'] for row in rows)
covered = sum(row['covered'] for row in rows)
if count == 0:
    raise SystemExit('No instrumented changed lines; verify the baseline and report')
result = dict(files=rows, covered=covered, total=count, percent=100 * covered / count, threshold=90)
args.output.write_text(json.dumps(result, indent=2) + '\n')
print(json.dumps(result, indent=2))
raise SystemExit(0 if covered / count >= .9 else 1)
