#!/usr/bin/env python3
"""Verify the immutable baseline for the audit-only Block 01. No network or secrets."""
import hashlib
import json
from pathlib import Path, PurePosixPath
import sys
ROOT = Path(__file__).resolve().parents[1]
MANIFEST = ROOT / 'docs/messenger/block01/baseline.json'

def verify(root, manifest):
    changed = []
    for name, expected in manifest['sha256'].items():
        relative = PurePosixPath(name)
        if relative.is_absolute() or '..' in relative.parts or not relative.parts:
            raise ValueError('Unsafe manifest path')
        path = root.joinpath(*relative.parts)
        if not path.resolve().is_relative_to(root.resolve()) or not path.is_file():
            changed.append((name, 'missing or outside repository'))
        elif hashlib.sha256(path.read_bytes()).hexdigest() != expected:
            changed.append((name, 'modified'))
    return changed

if __name__ == '__main__':
    data = json.loads(MANIFEST.read_text(encoding='utf-8'))
    changes = verify(ROOT, data)
    for name, status in changes:
        print(f'{status}: {name}')
    print(f'Block 01 baseline: {len(data["sha256"])} original files; {len(changes)} changes')
    sys.exit(1 if changes else 0)
