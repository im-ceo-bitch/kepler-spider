#!/usr/bin/env python3
"""Generate a separate iOS project spec, leaving the stable host-only TestFlight workflow untouched."""
from pathlib import Path
import argparse, re
ROOT = Path(__file__).resolve().parents[2]
p = argparse.ArgumentParser()
p.add_argument('--team', help='Apple Developer Team ID (optional; for local automatic signing)')
a = p.parse_args()
if a.team and not re.fullmatch('[A-Z0-9]{10}', a.team): p.error('invalid team ID')
s = (ROOT/'project.yml').read_text()
anchor = '    dependencies:\n      - package: NativeComposerKit'
assert s.count(anchor) == 1, 'unexpected base project'
s = s.replace(anchor, '    dependencies:\n      - target: SpyderShare\n        embed: true\n      - target: SpyderAutoFill\n        embed: true\n      - package: NativeComposerKit', 1)
s = s.replace('CODE_SIGN_ENTITLEMENTS: Config/Console.entitlements', 'CODE_SIGN_ENTITLEMENTS: Config/Console-PassExtensions.entitlements', 1)
s = s.replace('SUPPORTS_MACCATALYST: YES', 'SUPPORTS_MACCATALYST: NO', 1)
if a.team:
    s = s.replace('        CODE_SIGN_STYLE: Automatic\n', f'        DEVELOPMENT_TEAM: "{a.team}"\n        CODE_SIGN_STYLE: Automatic\n', 1)
for name, suffix in [('SpyderShare','share'), ('SpyderAutoFill','autofill')]:
    s += f'''\n  {name}:
    type: app-extension
    platform: iOS
    deploymentTarget: "17.0"
    sources:
      - path: Extensions/{name}
      - path: Shared/SpyderID
    settings:
      base:
        PRODUCT_BUNDLE_IDENTIFIER: com.spyder.wallet.id.{suffix}
        SWIFT_VERSION: 5.10
        APPLICATION_EXTENSION_API_ONLY: YES
        TARGETED_DEVICE_FAMILY: "1,2"
        SUPPORTS_MACCATALYST: NO
        GENERATE_INFOPLIST_FILE: NO
        INFOPLIST_FILE: Config/{name}-Info.plist
        CODE_SIGN_ENTITLEMENTS: Config/{name}.entitlements
        CODE_SIGN_STYLE: Automatic
        SKIP_INSTALL: YES
'''
    if a.team: s += f'        DEVELOPMENT_TEAM: "{a.team}"\n'
(ROOT/'project.pass-extensions.yml').write_text(s)
print('Generated project.pass-extensions.yml. Run xcodegen generate --spec project.pass-extensions.yml on macOS.')
