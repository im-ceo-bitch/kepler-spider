#!/usr/bin/env python3
"""Verify the exact cumulative candidate, not obsolete historical hashes.
This is a source integrity check, not an authenticity signature or release approval.
"""
import hashlib
import json
import os
from pathlib import Path, PurePosixPath
import re
import sys

ROOT = Path(__file__).resolve().parents[1]
MANIFEST = 'docs/messenger/production-experience/block08/current-source-sha256.json'
# Sources and resources consumed by the app or native build; no generated caches.
STRICT_DIRS = ('Console', 'Config', 'Packages', 'Shared', 'modules', 'ci', 'deploy', 'Extensions', 'Features', 'Tests', 'tools')
GENERATED_DIRS = frozenset(('.build', 'target', '__pycache__', '.git'))


def valid_path(name):
    if not isinstance(name, str) or '\\' in name or '\x00' in name:
        return False
    p = PurePosixPath(name)
    return bool(p.parts) and not p.is_absolute() and '..' not in p.parts and p.as_posix() == name and name not in ('.', MANIFEST)


def verify(root, manifest, strict_dirs=STRICT_DIRS):
    errors = []
    if not isinstance(manifest, dict) or manifest.get('schema') != 1 or manifest.get('production_ready') is not False or not isinstance(manifest.get('sha256'), dict) or not manifest['sha256']:
        return ['invalid candidate manifest']
    expected = manifest['sha256']
    for name, digest in expected.items():
        if not valid_path(name) or not isinstance(digest, str) or not re.fullmatch(r'[0-9a-f]{64}', digest):
            errors.append('invalid manifest entry'); continue
        p = root / name
        if any((root.joinpath(*PurePosixPath(name).parts[:i])).is_symlink() for i in range(1, len(PurePosixPath(name).parts)+1)):
            errors.append(f'{name}: symlink forbidden'); continue
        if not p.is_file():
            errors.append(f'{name}: missing'); continue
        if hashlib.sha256(p.read_bytes()).hexdigest() != digest:
            errors.append(f'{name}: SHA-256 mismatch')
    for directory in strict_dirs:
        start = root / directory
        if start.is_symlink():
            errors.append(f'{directory}: symlink forbidden'); continue
        if not start.exists(): continue
        for folder, dirs, files in os.walk(start, followlinks=False):
            dirs[:] = [d for d in dirs if d not in GENERATED_DIRS]
            for name in files + [d for d in dirs if (Path(folder)/d).is_symlink()]:
                p = Path(folder)/name
                rel = p.relative_to(root)
                if p.name == '.DS_Store': continue
                if rel.as_posix() not in expected:
                    errors.append(f'{rel.as_posix()}: unexpected source/resource')
    return sorted(set(errors))


def main():
    data = json.loads((ROOT / MANIFEST).read_text())
    errors = verify(ROOT, data)
    if errors:
        print('\n'.join(errors), file=sys.stderr)
        raise SystemExit('BLOCKED: source candidate differs from the pinned cumulative snapshot; review changes before updating the manifest')
    print(f"PASS cumulative source snapshot: {len(data['sha256'])} SHA-256 entries; not a production approval")


if __name__ == '__main__':
    main()
