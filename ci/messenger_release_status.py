#!/usr/bin/env python3
"""Explicit non-release status for Production Experience 01–08 candidate. Not an attestation system."""
import json
from pathlib import Path
p = Path(__file__).resolve().parents[1] / 'docs/messenger/block10/release-status.json'
status = json.loads(p.read_text())
platform_status = json.loads((p.parents[2] / 'universal-identity/RELEASE_GATE_V1.json').read_text())
for gate in platform_status['gates'] + status['gates']:
    print(f"{gate['id']}: {gate['state']} — {gate['reason']}")
# This exact source candidate cannot be approved by editing the JSON or passing
# an environment flag. Replace only after actual integrations and acceptance.
raise SystemExit('BLOCKED: Spyder Platform iOS 01–08 is a source candidate, not a release')
