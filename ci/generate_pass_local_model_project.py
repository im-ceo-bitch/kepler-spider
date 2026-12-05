#!/usr/bin/env python3
"""Create explicit opt-in project spec; standard TestFlight spec is unchanged."""
from pathlib import Path
ROOT = Path(__file__).resolve().parents[1]
source = (ROOT / 'project.yml').read_text()
assert 'packages:\n' in source and '      - package: NativeComposerKit\n' in source
source = source.replace('packages:\n', 'packages:\n  PassLocalLLM:\n    path: Packages/PassLocalLLM\n', 1)
source = source.replace('      - package: NativeComposerKit\n', '      - package: PassLocalLLM\n        product: PassLocalLLM\n      - package: NativeComposerKit\n', 1)
(ROOT / 'project.pass-local-model.yml').write_text(source)
print('Generated project.pass-local-model.yml (no signing or publishing)')
