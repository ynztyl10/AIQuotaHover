#!/usr/bin/env python3
"""Reject stale test results when another task edits the shared workspace."""
import argparse
import hashlib
import json
from pathlib import Path


def snapshot(root):
    files = set(root.glob('*.sh'))
    files.update(root / name for name in ('Package.swift', 'Package.resolved') if (root / name).exists())
    for directory in ('Sources', 'Tests', 'Scripts'):
        files.update(p for p in (root / directory).rglob('*') if p.suffix in ('.swift', '.py', '.sh'))
    return {str(p.relative_to(root)): hashlib.sha256(p.read_bytes()).hexdigest() for p in sorted(files)}


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--check', type=Path)
    args = parser.parse_args()
    current = snapshot(Path(__file__).resolve().parent.parent)
    if args.check:
        before = json.loads(args.check.read_text())
        changed = sorted(p for p in before.keys() | current.keys() if before.get(p) != current.get(p))
        if changed:
            raise SystemExit('Sources changed during verification; rerun tests: ' + ', '.join(changed))
    else:
        print(json.dumps(current, sort_keys=True))


if __name__ == '__main__':
    main()
