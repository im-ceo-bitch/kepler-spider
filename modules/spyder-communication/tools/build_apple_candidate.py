#!/usr/bin/env python3
"""Compile/link the native Messenger candidate or prepare its internal pilot spec; never sign or publish.
No fake libraries, no dependency upgrades, no change to project.yml.
"""
import argparse
import hashlib
import json
import os
from pathlib import Path
import platform
import plistlib
import re
import shlex
import shutil
import subprocess
import struct
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[3]
MODULE = ROOT / 'modules/spyder-communication'
PROJECT = ROOT / 'ConsoleMessengerCandidate.xcodeproj'
MATRIX = {
    'device': ('iphoneos', ('aarch64-apple-ios',), ('arm64',), 'generic/platform=iOS', 'ios', None),
    'simulator': ('iphonesimulator', ('aarch64-apple-ios-sim', 'x86_64-apple-ios'), ('arm64', 'x86_64'), 'generic/platform=iOS Simulator', 'ios', 'simulator'),
    'catalyst': ('macosx', ('aarch64-apple-ios-macabi', 'x86_64-apple-ios-macabi'), ('arm64', 'x86_64'), 'generic/platform=macOS,variant=Mac Catalyst', 'ios', 'maccatalyst'),
}
SYMBOLS = ('spyder_light_verify_v1', 'spyder_comm_verify_peer_v1', 'spyder_comm_generate_keys_v1', 'spyder_comm_validate_keys_v1', 'spyder_comm_host_open_v1', 'spyder_comm_host_open_with_events_v1', 'spyder_comm_host_command_v1', 'spyder_comm_host_close_v1')


def sha(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def run(args, *, cwd=ROOT, env=None, capture=False):
    print('+', shlex.join(map(str, args)), flush=True)
    result = subprocess.run(list(map(str, args)), cwd=cwd, env=env, check=False,
                            stdout=subprocess.PIPE if capture else None,
                            stderr=subprocess.STDOUT if capture else None, text=True)
    if result.returncode:
        if capture and result.stdout:
            print(result.stdout, end='' if result.stdout.endswith('\n') else '\n', flush=True)
        result.check_returncode()
    return result.stdout if capture else ''


def apple_clang_target(rust_target):
    targets = {
        'aarch64-apple-ios': 'arm64-apple-ios17.0',
        'aarch64-apple-ios-sim': 'arm64-apple-ios17.0-simulator',
        'x86_64-apple-ios': 'x86_64-apple-ios17.0-simulator',
        'aarch64-apple-ios-macabi': 'arm64-apple-ios17.0-macabi',
        'x86_64-apple-ios-macabi': 'x86_64-apple-ios17.0-macabi',
    }
    return targets[rust_target]


def link_probe_source():
    # Volatile typed references force relocations for every required ABI entry.
    # Never call the functions, use secrets, or run this test on a device.
    declarations = [f'    __typeof__(&{symbol}) volatile p{i} = &{symbol};'
                    for i, symbol in enumerate(SYMBOLS)]
    checks = ' || '.join(f'p{i} == 0' for i in range(len(SYMBOLS)))
    return '\n'.join(['#include "spyder_communication.h"', 'int main(void) {',
                      *declarations, f'    return {checks};', '}', ''])


def verify_native_abi(lib, target, sdk, env, flags, output):
    # Apple nm can reject individual members of a Rust static archive. A real
    # target linker is authoritative: it must resolve all ABI entries and
    # their native dependencies, using the very same archive passed to Xcode.
    source = output / (target + '-abi-probe.c')
    executable = output / (target + '-abi-probe')
    source.write_text(link_probe_source())
    run(['xcrun', '--sdk', sdk, 'clang', '-target', apple_clang_target(target),
         '-isysroot', env['SDKROOT'], '-std=c11', '-O0', '-Werror',
         '-I', MODULE/'include', source, lib, *flags, '-Wl,-undefined,error',
         '-o', executable], env=env)
    if not executable.is_file():
        raise RuntimeError('Missing linked ABI probe: ' + target)
    print('PASS required native ABI symbols linked:', target, flush=True)


def native_flags(log):
    matches = re.findall(r'native-static-libs:\s*([^\r\n]+)', log)
    if not matches:
        raise RuntimeError('rustc did not report native static linker dependencies')
    flags = shlex.split(matches[-1]); result = []
    i = 0
    while i < len(flags):
        f = flags[i]
        if re.fullmatch(r'-l[A-Za-z0-9_+.\-]+', f):
            result.append(f); i += 1
        elif f == '-framework' and i+1 < len(flags) and re.fullmatch(r'[A-Za-z0-9_]+', flags[i+1]):
            result.extend(flags[i:i+2]); i += 2
        else:
            raise RuntimeError('Unreviewed native linker argument: ' + f)
    return tuple(result)


def validate_xcframework(path, selected):
    with (path / 'Info.plist').open('rb') as f:
        entries = plistlib.load(f)['AvailableLibraries']
    if len(entries) != len(selected):
        raise RuntimeError('Unexpected number of XCFramework platform slices')
    for name in selected:
        _, _, archs, _, os_name, variant = MATRIX[name]
        matched = [e for e in entries if e.get('SupportedPlatform') == os_name and e.get('SupportedPlatformVariant') == variant]
        if len(matched) != 1 or set(matched[0]['SupportedArchitectures']) != set(archs):
            raise RuntimeError('Wrong architecture or platform slice: ' + name)
        e = matched[0]; libdir = path / e['LibraryIdentifier']
        if not (libdir / e['LibraryPath']).is_file() or not (libdir / e['HeadersPath'] / 'module.modulemap').is_file():
            raise RuntimeError('Missing library or module map: ' + name)


def network_preflight(path, *, testflight=False):
    # Bound the input before reading it. Compile the exact app-side policy,
    # rather than duplicating it in Python or accepting any JSON object.
    if path.is_symlink() or not path.is_file() or not 0 < path.stat().st_size <= 128 * 1024:
        raise RuntimeError('Network configuration missing, symlinked or too large')
    # Validate a single immutable copy for both checks.
    raw = path.read_bytes()
    if not 0 < len(raw) <= 128 * 1024:
        raise RuntimeError('Network configuration missing or too large')
    if testflight:
        # Protect the direct archive path too, even when the staging helper was skipped.
        sys.path.insert(0, str(ROOT / "ci"))
        try:
            from spyder_testflight07 import Blocked, guard_bundle
            try:
                guard_bundle(raw)
            except Blocked as error:
                raise SystemExit("BLOCKED: " + str(error)) from None
        finally:
            sys.path.pop(0)
    with tempfile.TemporaryDirectory(prefix='spyder-network-preflight-') as tmp:
        config = Path(tmp) / 'network.json'
        config.write_bytes(raw)
        executable = Path(tmp) / 'preflight'
        run(['swiftc', '-warnings-as-errors', '-swift-version', '6',
             ROOT/'modules/spyder-light-node/apple/SpyderCheckpointPolicy.swift',
             MODULE/'apple/SpyderMessengerNetworkConfig.swift',
             MODULE/'tools/NetworkPreflight.swift', '-o', executable])
        run([executable, config])
        verify_validator_commitment(config)
        print("PASS pinned validator-set commitment; not proof of network availability or trust")
    # Bind the packaged resource to the precise bytes consumed by both checks.
    return hashlib.sha256(raw).hexdigest()


def verify_validator_commitment(path):
    # The same length-prefixed SHA-256 commitment as consensus::ValidatorSet::hash.
    # The Rust host still checks the actual keys, signatures and proofs.
    data = json.loads(path.read_bytes())
    anchor, validators = data['anchor'], data['validators']
    members = validators['members']
    keys = [m['public_key'] for m in members]
    if not 1 <= len(keys) <= 128 or keys != sorted(set(keys)):
        raise RuntimeError('Validator members must be canonical, sorted and unique')
    def text(value):
        raw = value.encode('utf-8')
        return struct.pack('>I', len(raw)) + raw
    encoded = bytearray(b'SPIDER/BFT/VALIDATORS/V1\0')
    encoded += text(validators['chain_id']) + text(validators['genesis_hash']) + struct.pack('>Q', len(members))
    for member in members:
        encoded += text(member['public_key']) + struct.pack('>Q', member['power'])
    if hashlib.sha256(encoded).hexdigest() != anchor['validator_set_hash']:
        raise RuntimeError('Pinned validator set hash mismatch')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--platform', choices=['all', *MATRIX], default='all')
    parser.add_argument('--network-config', type=Path, help='Independently reviewed public network configuration (optional for compile only)')
    parser.add_argument('--prepare-testflight', action='store_true', help='Prepare native iOS pilot spec; no signing or upload')
    parser.add_argument('--plan', action='store_true', help='Print targets without running any build tools')
    parser.add_argument('--network-preflight', action='store_true', help='Check supplied config using actual app policy; does not build or contact network')
    args = parser.parse_args()
    selected = list(MATRIX) if args.platform == 'all' else [args.platform]
    if args.network_preflight:
        if not args.network_config or args.plan: parser.error('--network-preflight requires --network-config and cannot be combined with --plan')
        network_preflight(args.network_config); return
    if args.plan:
        print(json.dumps({n: {'rust_targets': MATRIX[n][1], 'architectures': MATRIX[n][2], 'destination': MATRIX[n][3]} for n in selected}, indent=2))
        return
    if args.prepare_testflight and (selected != ['device'] or not args.network_config):
        parser.error('--prepare-testflight requires --platform device and --network-config')
    config_digest = None
    if args.network_config:
        if not args.network_config.is_file() or not 0 < args.network_config.stat().st_size <= 128 * 1024:
            raise RuntimeError('Network configuration missing or too large')
        config_digest = network_preflight(args.network_config, testflight=args.prepare_testflight)
        if args.network_config.is_symlink() or sha(args.network_config) != config_digest:
            raise RuntimeError('Network configuration changed during preflight')
    if platform.system() != 'Darwin':
        raise SystemExit('BLOCKED: Apple candidate requires macOS/Xcode; no build was performed')
    for tool in ('cargo', 'rustup', 'rustc', 'ruby', 'xcodegen', 'xcodebuild', 'xcrun', 'protoc', 'cmake', 'ninja'):
        if not shutil.which(tool):
            raise SystemExit('BLOCKED: missing ' + tool)
    if PROJECT.exists() or PROJECT.is_symlink():
        raise SystemExit('Refusing to replace existing ' + str(PROJECT))
    lock = MODULE / 'Cargo.lock'; original_lock = sha(lock); original_project = sha(ROOT / 'project.yml')
    base = ROOT / '.build'; base.mkdir(exist_ok=True)
    output = Path(tempfile.mkdtemp(prefix='messenger-apple-', dir=base))
    env = os.environ.copy(); env.update(CARGO_TARGET_DIR=str(output / 'cargo'), CARGO_TERM_COLOR='never', IPHONEOS_DEPLOYMENT_TARGET='17.0')
    # Clear any stale SDK from the calling shell; set SDKROOT per destination below.
    env.pop('SDKROOT', None); env.pop('MACOSX_DEPLOYMENT_TARGET', None)
    targets = [t for n in selected for t in MATRIX[n][1]]
    run(['rustup', 'target', 'add', *targets], cwd=MODULE, env=env)
    run(['cargo', '-V'], cwd=MODULE, env=env); run(['rustc', '-Vv'], cwd=MODULE, env=env); run(['xcodebuild', '-version'])
    framework = output / 'SpyderCommunication.xcframework'
    xcargs = ['xcodebuild', '-create-xcframework']; flags_by_platform = {}
    spec = None
    try:
        for name in selected:
            sdk, ts, archs, _, _, _ = MATRIX[name]
            target_env = env.copy(); target_env['SDKROOT'] = run(['xcrun', '--sdk', sdk, '--show-sdk-path'], capture=True).strip()
            libs = []; link_sets = []
            for target in ts:
                cmd = ['cargo','rustc','--locked','--release','--lib','--no-default-features','--features','transport,signal-lab','--target',target,'--','--print','native-static-libs']
                tree = run(['cargo','tree','--locked','--target',target,'--no-default-features','--features','transport,signal-lab','--edges','normal,build','--format','{p} [{f}]'], cwd=MODULE, env=target_env, capture=True)
                chain = [line for line in tree.splitlines() if 'spider-chain v' in line]
                if not chain or any('full-node' in line for line in chain):
                    raise RuntimeError('Mobile dependency graph contains server/financial features or lacks identity verifier')
                (output / (target + '-dependencies.txt')).write_text(tree)
                log_file = output / (target + '.log')
                print('+', shlex.join(cmd), flush=True)
                with log_file.open('w') as out:
                    with subprocess.Popen(cmd,cwd=MODULE,env=target_env,stdout=subprocess.PIPE,stderr=subprocess.STDOUT,text=True) as process:
                        for line in process.stdout:
                            out.write(line); print(line, end='', flush=True)
                        rc = process.wait()
                        if rc: raise subprocess.CalledProcessError(rc,cmd)
                link_sets.append(native_flags(log_file.read_text()))
                lib = output / 'cargo' / target / 'release' / 'libspyder_communication.a'
                if not lib.is_file(): raise RuntimeError('Missing Rust archive: ' + target)
                verify_native_abi(lib, target, sdk, target_env, link_sets[-1], output)
                libs.append(lib)
            if any(f != link_sets[0] for f in link_sets):
                raise RuntimeError('Native link flags differ between architectures: '+name)
            flags_by_platform[name] = link_sets[0]
            group = output / name; group.mkdir(); archive = group / 'libspyder_communication.a'
            if len(libs) == 1: shutil.copyfile(libs[0],archive)
            else: run(['xcrun','lipo','-create',*libs,'-output',archive])
            run(['xcrun','lipo','-verify_arch',*archs,archive])
            xcargs.extend(['-library',archive,'-headers',MODULE/'include'])
        run([*xcargs,'-output',framework]); validate_xcframework(framework,selected)
        fd, filename = tempfile.mkstemp(prefix='.messenger-candidate-',suffix='.yml',dir=ROOT); os.close(fd); spec=Path(filename)
        spec_args = ['ruby', MODULE/'tools/apple_candidate_spec.rb', ROOT, framework, spec]
        if args.network_config:
            data = args.network_config.read_bytes()
            if not data or len(data) > 128 * 1024 or hashlib.sha256(data).hexdigest() != config_digest or not isinstance(json.loads(data), dict):
                raise RuntimeError('Invalid network configuration file')
            config = output / 'SpyderMessengerNetwork.json'
            config.write_bytes(data)
            spec_args.append(config)
        run(spec_args)
        if args.prepare_testflight:
            release = ROOT / '.messenger-testflight.yml'
            if release.exists() or release.is_symlink():
                raise RuntimeError('Refusing to overwrite existing pilot spec')
            run(['ruby', MODULE/'tools/apple_testflight_spec.rb', spec, release, *flags_by_platform['device']])
            print('PASS native library and ABI linked; pilot spec prepared:', release, flush=True)
            return
        shutil.copyfile(spec,output/'candidate-project.yml')
        run(['xcodegen','generate','--spec',spec,'--project',ROOT])
        if not PROJECT.is_dir(): raise RuntimeError('Candidate project not generated')
        for name in selected:
            _, _, archs, destination, _, _ = MATRIX[name]
            # Build only, with no distribution/signing credentials. Existing Wallet
            # project and scheme are untouched. Native linker flags come from rustc.
            run(['xcodebuild','-project',PROJECT,'-scheme','Console','-configuration','Debug','-destination',destination,
                 '-derivedDataPath',output/('DerivedData-'+name),'CODE_SIGNING_ALLOWED=NO','CODE_SIGNING_REQUIRED=NO',
                 'ONLY_ACTIVE_ARCH=NO','ARCHS='+' '.join(archs),'OTHER_LDFLAGS=$(inherited) '+' '.join(flags_by_platform[name]),'build'])
        print('PASS Apple candidate compile/link only:', output)
    finally:
        if spec: spec.unlink(missing_ok=True)
        # Only the separate project created by this invocation is removed.
        if PROJECT.is_dir() and not PROJECT.is_symlink(): shutil.rmtree(PROJECT)
        if sha(lock) != original_lock or sha(ROOT/'project.yml') != original_project:
            raise RuntimeError('Cargo.lock or production project.yml changed unexpectedly')


if __name__ == '__main__':
    main()
