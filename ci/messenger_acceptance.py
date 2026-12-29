#!/usr/bin/env python3
"""Collect reproducible candidate checks; never authorize a release or upload an app."""
import argparse
import hashlib
import json
import os
import signal
from pathlib import Path
import platform
import shutil
import subprocess
import sys
import time

ROOT = Path(__file__).resolve().parents[1]
STATUS = 'docs/messenger/block10/release-status.json'
PLATFORM_STATUS = 'docs/universal-identity/RELEASE_GATE_V1.json'
MANIFEST = 'docs/messenger/production-experience/block08/current-source-sha256.json'


def run_check(name, args, output, timeout):
    start = time.monotonic()
    log = output / (name + '.log')
    with log.open('x') as f:
        try:
            with subprocess.Popen(args, cwd=ROOT, stdout=f, stderr=subprocess.STDOUT, start_new_session=True) as process:
                try:
                    rc = process.wait(timeout=timeout)
                    state = 'passed' if rc == 0 else 'failed'
                except subprocess.TimeoutExpired:
                    # Kill descendants too: a timed-out shell must not leave a
                    # compiler running and modifying the candidate.
                    try: os.killpg(process.pid, signal.SIGKILL)
                    except ProcessLookupError: pass
                    process.wait()
                    state, rc = 'timeout', None
        except OSError:
            state, rc = 'unavailable', None
    return dict(state=state, exit_code=rc, seconds=round(time.monotonic()-start, 2), log=log.name)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--output', type=Path, required=True, help='new report directory outside the repository')
    parser.add_argument('--rust', action='store_true', help='also run locked production Rust tests and unsigned Apple compile on macOS')
    parser.add_argument('--network-config', type=Path, help='reviewed public configuration, not credentials')
    parser.add_argument('--network-approval', type=Path, help='Detached approval for the public network. Omit for internal TestFlight.')
    parser.add_argument('--web-openapi', type=Path, help='current Web gateway OpenAPI; offline contract comparison only')
    parser.add_argument('--timeout', type=int, default=3600, help='seconds per check')
    a = parser.parse_args()
    if a.network_approval and not a.network_config:
        parser.error('--network-approval requires --network-config')
    if not 1 <= a.timeout <= 14400:
        parser.error('timeout must be 1–14400 seconds')
    out = a.output.resolve()
    if out == ROOT or ROOT in out.parents:
        parser.error('output must be outside repository')
    out.mkdir(mode=0o700, parents=False, exist_ok=False)
    manifest_digest = hashlib.sha256((ROOT/MANIFEST).read_bytes()).hexdigest()
    status = json.loads((ROOT/STATUS).read_text())
    release = json.loads((ROOT/PLATFORM_STATUS).read_text())
    report = dict(schema=2, candidate=release['candidate'], source_manifest_sha256=manifest_digest,
                  system=platform.system(), tools={t: bool(shutil.which(t)) for t in ('swiftc','cargo','xcodebuild','xcodegen','node','ruby','clang')},
                  production_ready=False, release_gates=release['gates'], legacy_messenger_gates=status['gates'], checks={},
                  manual_acceptance='not_run: signed IPA, real network, two physical iPhones, independent audit')
    checks = report['checks']
    def check(name, args):
        checks[name] = run_check(name, args, out, a.timeout)
        print(name, checks[name]['state'], flush=True)
    check('source_integrity', [sys.executable,'ci/verify_production_snapshot.py'])
    if checks['source_integrity']['state'] == 'passed':
        module = 'modules/spyder-communication/tools/'
        portable = [
            ('repo_static', [sys.executable, 'ci/verify_repo.py']),
            ('platform_python', [sys.executable, '-m', 'unittest', 'discover', '-s', 'ci/tests', '-p', 'test_*.py']),
            ('messagechain', ['node', '--test', 'MessageChain/tests/messagechain.test.mjs', 'MessageChain/tests/relay.test.mjs']),
            ('mailbox_plan', [sys.executable, module+'test_mailbox_plan.py']),
            ('mailbox_sql', [sys.executable, module+'verify_mailbox_sql.py']),
            ('inventory', [sys.executable, 'deploy/messenger/test_inventory.py']),
            ('provision', [sys.executable, 'deploy/messenger/test_provision_batch.py']),
            ('push_sql', [sys.executable, module+'test_push_sql.py']),
            ('production_security', [sys.executable, module+'test_production_security.py']),
            ('media_vector', [sys.executable, module+'verify_media_vector.py']),
        ]
        # Run independent checks even when Swift/Clang/Ruby cannot run the
        # historical monolithic candidate gate.
        for name, args in portable:
            check(name, args)
        if all(report['tools'][t] for t in ('swiftc', 'ruby', 'clang')):
            check('local_candidate', ['bash','ci/verify_messenger_testflight.sh','local'])
        else:
            checks['local_candidate'] = {'state':'unavailable', 'reason':'Swift/Clang/Ruby toolchain incomplete'}
        if a.web_openapi:
            check('web_contract', [sys.executable, 'ci/verify_spyder_web_contract.py', '--web-openapi', str(a.web_openapi.resolve())])
        if a.network_approval:
            verifier = [sys.executable, 'ci/public_network.py', '--network-config', str(a.network_config.absolute()),
                        '--network-approval', str(a.network_approval.absolute())]
            check('network_preflight', verifier)
        elif a.network_config:
            check('network_preflight', [sys.executable,'modules/spyder-communication/tools/build_apple_candidate.py','--network-preflight','--network-config',str(a.network_config.absolute())])
        if a.rust and report['tools']['cargo']:
            check('rust_feature_matrix', ['bash','ci/verify_messenger_testflight.sh','rust'])
            # No signing or TestFlight upload. Actual SDK build is separate.
            if platform.system() == 'Darwin' and report['tools']['xcodebuild']:
                if a.network_approval:
                    check('apple_compile_link', [*verifier, '--apple'])
                else:
                    check('apple_compile_link', [sys.executable,'modules/spyder-communication/tools/build_apple_candidate.py','--platform','device'])
    for name in ('local_candidate','network_preflight','rust_feature_matrix','apple_compile_link','web_contract'):
        checks.setdefault(name, {'state':'not_run'})
    report['source_manifest_unchanged'] = hashlib.sha256((ROOT/MANIFEST).read_bytes()).hexdigest() == manifest_digest
    check('source_integrity_after', [sys.executable,'ci/verify_production_snapshot.py'])
    (out/'report.json').write_text(json.dumps(report, indent=2, ensure_ascii=False)+'\n')
    print('Production remains blocked; reports are test evidence, not release approval.')
    required = ['source_integrity','source_integrity_after','local_candidate','repo_static','platform_python','messagechain','mailbox_plan','mailbox_sql','inventory','provision','push_sql','production_security','media_vector']
    if a.web_openapi: required.append('web_contract')
    if a.network_config: required.append('network_preflight')
    if a.rust: required += ['rust_feature_matrix','apple_compile_link']
    return 0 if report['source_manifest_unchanged'] and all(checks[n]['state']=='passed' for n in required) else 2

if __name__ == '__main__':
    raise SystemExit(main())
