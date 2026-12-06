#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
python3 -m unittest discover -s tests -v
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
python3 - "$work/inner.bin" <<'PY'
import sys,json
from pathlib import Path
sys.path.insert(0,'reference')
import spy_ref as s
f=json.loads(Path('fixtures/password-v1.json').read_text()); e=[s.Entry(x['name'],x['media_type'],bytes.fromhex(x['data_hex'])) for x in f['entries']]
Path(sys.argv[1]).write_bytes(s.encode_entries(e))
PY
swiftc bindings/swift/SpyCodec.swift bindings/swift/SpyRecipientCard.swift tests/swift/main.swift -o "$work/codec"
"$work/codec" "$work/inner.bin" "$PWD/fixtures"
swiftc -typecheck -I bindings/c-api bindings/swift/*.swift
printf '#include "spy_core.h"\nint main(void){SpyBuffer b={0};return (int)b.len;}\n' | clang -x c -fsyntax-only -I bindings/c-api -
bash -n tools/prepare-ios.sh
