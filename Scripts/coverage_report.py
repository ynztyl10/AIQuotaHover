#!/usr/bin/env python3
"""Report all project Swift sources, including UI, and enforce the line threshold."""
import argparse
import json
from pathlib import Path


def summarize(document, root):
    root = Path(root).resolve()
    sources = {str(p.resolve()) for p in (root / 'Sources').rglob('*.swift')}
    measured = {}
    for dataset in document['data']:
        for item in dataset['files']:
            name = str(Path(item['filename']).resolve())
            if name in sources:
                if name in measured:
                    raise ValueError('Duplicate source coverage: ' + name)
                measured[name] = item['summary']['lines']
    missing = sorted(sources - measured.keys())
    files = []
    for name in sorted(measured):
        row = measured[name]
        count, covered = row['count'], row['covered']
        if not 0 <= covered <= count:
            raise ValueError('Invalid coverage counters: ' + name)
        files.append(dict(path=str(Path(name).relative_to(root)), lines=count, covered=covered,
                          percent=100 * covered / count if count else 100))
    count = sum(row['lines'] for row in files)
    covered = sum(row['covered'] for row in files)
    return dict(files=files, missing=missing, lines=count, covered=covered,
                percent=100 * covered / count if count else 0)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('coverage_json', type=Path)
    parser.add_argument('--root', type=Path, default=Path(__file__).resolve().parent.parent)
    parser.add_argument('--output', type=Path, default=Path('coverage-report/summary.json'))
    parser.add_argument('--minimum', type=float, default=95)
    args = parser.parse_args()
    result = summarize(json.loads(args.coverage_json.read_text()), args.root)
    args.output.parent.mkdir(parents=True, exist_ok=True)
    args.output.write_text(json.dumps(result, ensure_ascii=False, indent=2) + '\n')
    for row in result['files']:
        print(f"{row['percent']:6.2f}%  {row['covered']:5}/{row['lines']:<5}  {row['path']}")
    print(f"TOTAL {result['covered']}/{result['lines']} = {result['percent']:.4f}% (required {args.minimum}%)")
    if result['missing']:
        raise SystemExit('Missing source coverage: ' + ', '.join(result['missing']))
    if result['percent'] < args.minimum:
        raise SystemExit(1)


if __name__ == '__main__':
    main()
