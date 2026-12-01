import argparse, difflib, json
from pathlib import Path
root = Path(__file__).resolve().parents[2]
parser = argparse.ArgumentParser()
parser.add_argument('--baseline', type=Path, default=root / 'devflow/.artifacts/card-lifecycle-review/baseline')
parser.add_argument('--lcov', type=Path, default=root / 'devflow/.artifacts/card-lifecycle-review/coverage.lcov')
args = parser.parse_args()
coverage = {}
current = None
for line in args.lcov.read_text().splitlines():
    if line.startswith('SF:'):
        current = 'Sources/' + line[3:].split('/Sources/', 1)[1] if '/Sources/' in line[3:] else line[3:]
        coverage.setdefault(current, {})
    elif line.startswith('DA:') and current:
        number, count, *_ = line[3:].split(',')
        coverage[current][int(number)] = max(int(count), coverage[current].get(int(number), 0))
rows = []
for path in sorted((root / 'Sources').rglob('*.swift')):
    relative = path.relative_to(root)
    old = args.baseline / relative
    changed = set()
    for tag, _, _, start, end in difflib.SequenceMatcher(None, old.read_text().splitlines(), path.read_text().splitlines(), autojunk=False).get_opcodes():
        if tag in ('insert', 'replace'): changed.update(range(start + 1, end + 1))
    lines = coverage.get(str(relative), {})
    executable = changed & lines.keys()
    covered = sum(lines[n] > 0 for n in executable)
    rows.append(dict(path=str(relative), changed=len(changed), executable=len(executable), covered=covered, missed=sorted(n for n in executable if lines[n] == 0)))
total = sum(r['executable'] for r in rows)
hit = sum(r['covered'] for r in rows)
result = dict(files=rows, executable=total, covered=hit, percent=100 * hit / total if total else 0)
(root / 'devflow/card-lifecycle-review/changed-coverage.json').write_text(json.dumps(result, indent=2) + '\n')
print(f'Changed executable Swift lines: {hit}/{total} = {result["percent"]:.4f}% (required 90%)')
assert result['percent'] >= 90
