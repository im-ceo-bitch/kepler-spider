#!/usr/bin/env python3
"""Local tests of build planning, generated spec and XCFramework metadata only."""
import hashlib
import json
import sys
from pathlib import Path
import plistlib
import contextlib
import io
import subprocess
import struct
import tempfile
import unittest
import build_apple_candidate as build

class CandidateTests(unittest.TestCase):
    def test_linker_flags(self):
        self.assertEqual(build.native_flags('note: native-static-libs: -lc -framework Security -lc++\n'), ('-lc','-framework','Security','-lc++'))
        for log in ('missing','note: native-static-libs: -Wl,anything','native-static-libs: -framework','native-static-libs: /tmp/lib.a'):
            with self.assertRaises(RuntimeError): build.native_flags(log)

    def test_matrix(self):
        self.assertEqual(len({t for p in build.MATRIX.values() for t in p[1]}), 5)
        self.assertEqual(build.MATRIX['catalyst'][5], 'maccatalyst')

    def test_clang_targets(self):
        self.assertEqual([build.apple_clang_target(t) for name in build.MATRIX
                          for t in build.MATRIX[name][1]], [
            'arm64-apple-ios17.0', 'arm64-apple-ios17.0-simulator',
            'x86_64-apple-ios17.0-simulator', 'arm64-apple-ios17.0-macabi',
            'x86_64-apple-ios17.0-macabi'])
        with self.assertRaises(KeyError): build.apple_clang_target('unknown')

    def test_capture_failure_prints_diagnostics(self):
        output=io.StringIO()
        with contextlib.redirect_stdout(output), self.assertRaises(subprocess.CalledProcessError):
            build.run([sys.executable, '-c', 'import sys; print("diagnostic marker", file=sys.stderr); sys.exit(9)'], capture=True)
        self.assertIn('diagnostic marker', output.getvalue().splitlines()[-1])

    def test_abi_probe_requires_every_symbol(self):
        # Host-only link test with synthetic implementations; no production
        # archive or Apple SDK is claimed. Every omission must fail linkage.
        with tempfile.TemporaryDirectory() as tmp:
            path=Path(tmp); source=path/'probe.c'; source.write_text(build.link_probe_source())
            include=build.MODULE/'include'
            fixture=path/'fixture.c'
            fixture.write_text('''#include "spyder_communication.h"
ptrdiff_t spyder_light_verify_v1(const uint8_t *a,size_t b,const uint8_t *c,size_t d,uint8_t *e,size_t f){return 0;}
ptrdiff_t spyder_comm_verify_peer_v1(const uint8_t *a,size_t b,const uint8_t *c,size_t d,uint8_t *e,size_t f){return 0;}
int32_t spyder_comm_validate_keys_v1(const uint8_t *a,size_t b){return 0;}
ptrdiff_t spyder_comm_generate_keys_v1(uint8_t *a,size_t b){return 0;}
SpyderNativeHost *spyder_comm_host_open_v1(const uint8_t *a,size_t b,const uint8_t *c,const uint8_t *d,size_t e,SpyderCheckpointPersist f,void *g){return 0;}
SpyderNativeHost *spyder_comm_host_open_with_events_v1(const uint8_t *a,size_t b,const uint8_t *c,const uint8_t *d,size_t e,SpyderCheckpointPersist f,void *g,SpyderRevisionChanged h,void *i){return 0;}
ptrdiff_t spyder_comm_host_command_v1(SpyderNativeHost *a,const uint8_t *b,size_t c,uint8_t *d,size_t e){return 0;}
void spyder_comm_host_close_v1(SpyderNativeHost *a){}
''')
            probe=path/'probe.o'; obj=path/'fixture.o'; exe=path/'linked'
            subprocess.run(['clang','-std=c11','-O0','-Werror','-I',str(include),'-c',str(source),'-o',str(probe)],check=True)
            for missing in (None,*build.SYMBOLS):
                rename=[] if missing is None else ['-D'+missing+'=omitted_'+missing]
                subprocess.run(['clang','-std=c11','-I',str(include),*rename,'-c',str(fixture),'-o',str(obj)],check=True)
                archive=path/'fixture.a'; archive.unlink(missing_ok=True)
                subprocess.run(['ar','rcs',str(archive),str(obj)],check=True)
                exe.unlink(missing_ok=True)
                result=subprocess.run(['clang',str(probe),str(archive),'-o',str(exe)],capture_output=True,text=True)
                if missing is None:
                    self.assertEqual(result.returncode,0,result.stderr)
                    self.assertTrue(exe.is_file())
                else:
                    self.assertNotEqual(result.returncode,0,missing)
                    self.assertIn(missing,result.stderr)
                    self.assertFalse(exe.is_file())

    def test_slice_metadata(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp); entries=[]
            for name, (_,_,archs,_,os_name,variant) in build.MATRIX.items():
                directory=path/name; directory.mkdir(); (directory/'lib.a').touch(); (directory/'Headers').mkdir(); (directory/'Headers/module.modulemap').touch()
                entry={'LibraryIdentifier':name,'LibraryPath':'lib.a','HeadersPath':'Headers','SupportedArchitectures':list(archs),'SupportedPlatform':os_name}
                if variant: entry['SupportedPlatformVariant']=variant
                entries.append(entry)
            def write(): (path/'Info.plist').write_bytes(plistlib.dumps({'AvailableLibraries':entries}))
            write(); build.validate_xcframework(path,list(build.MATRIX))
            entries[-1]['SupportedArchitectures']=['arm64']; write()
            with self.assertRaises(RuntimeError): build.validate_xcframework(path,list(build.MATRIX))
            entries[-1]['SupportedArchitectures']=['arm64','x86_64']; entries[-1]['SupportedPlatformVariant']='simulator'; write()
            with self.assertRaises(RuntimeError): build.validate_xcframework(path,list(build.MATRIX))

    def test_network_preflight(self):
        # Test-only values; no connectivity or validator ownership implied.
        vector = json.loads((build.ROOT/'modules/spyder-light-node/chain/test-vectors/messenger-light-v1.json').read_text())
        # The identity proof vector uses a different chain ID. Recompute its
        # commitment for the app's supported names devnet (synthetic only).
        anchor, validators = vector['anchor'], vector['validators']
        anchor['chain_id'] = validators['chain_id'] = 'spider-names-devnet-1'
        def lp(s):
            b = s.encode(); return struct.pack('>I',len(b)) + b
        members = validators['members']
        anchor['validator_set_hash'] = hashlib.sha256(b'SPIDER/BFT/VALIDATORS/V1\0' + lp(validators['chain_id']) + lp(validators['genesis_hash']) + struct.pack('>Q',len(members)) + b''.join(lp(m['public_key']) + struct.pack('>Q',m['power']) for m in members)).hexdigest()
        fixture = {'version':1,'anchor':anchor, 'validators':validators,
            'proof_origins':['https://proof-a.example','https://proof-b.example'],
            'directory_origins':['https://directory-a.example','https://directory-b.example'],
            'identity_submit_origin':'https://proof-a.example','listen_addresses':['/ip4/0.0.0.0/tcp/0'],
            'relay_addresses':['/ip4/127.0.0.1/tcp/4001/p2p/12D3KooWDpJ7As7BWAwRMfu1VU2WCqNjvq387JEYKDBj4kx6nXTN'],
            'max_age_ms':300000,'max_future_ms':10000,'minimum_height':0}
        with tempfile.TemporaryDirectory() as tmp:
            path=Path(tmp)/'config.json'
            cmd=[sys.executable,str(build.MODULE/'tools/build_apple_candidate.py'),'--network-preflight','--network-config',str(path)]
            path.write_text(json.dumps(fixture))
            self.assertEqual(subprocess.run(cmd,capture_output=True).returncode,0)
            fixture['validators']['members'][0]['power'] += 1
            path.write_text(json.dumps(fixture))
            self.assertNotEqual(subprocess.run(cmd,capture_output=True).returncode,0)
            fixture['validators']['members'][0]['power'] -= 1
            alias = Path(tmp)/'alias.json'; alias.symlink_to(path)
            self.assertNotEqual(subprocess.run([*cmd[:-1],str(alias)],capture_output=True).returncode,0)
            fixture.pop('identity_submit_origin'); path.write_text(json.dumps(fixture))
            self.assertNotEqual(subprocess.run(cmd,capture_output=True).returncode,0)
            path.write_bytes(b' '*131073)
            self.assertNotEqual(subprocess.run(cmd,capture_output=True).returncode,0)

    def test_validator_commitment(self):
        fixture=json.loads((build.ROOT/'modules/spyder-light-node/chain/test-vectors/messenger-light-v1.json').read_text())
        with tempfile.TemporaryDirectory() as tmp:
            path=Path(tmp)/'config.json'
            data={'anchor':fixture['anchor'],'validators':fixture['validators']}
            path.write_text(json.dumps(data)); build.verify_validator_commitment(path)
            data['validators']['members'][0]['power'] += 1
            path.write_text(json.dumps(data))
            with self.assertRaises(RuntimeError): build.verify_validator_commitment(path)

    def test_pilot_spec(self):
        root=build.ROOT; (root/'.build').mkdir(exist_ok=True)
        with tempfile.TemporaryDirectory(dir=root/'.build') as tmp:
            framework=Path(tmp)/'Fake.xcframework'; framework.mkdir()
            config=Path(tmp)/'SpyderMessengerNetwork.json'; config.write_text('{}')
            with tempfile.NamedTemporaryFile(suffix='.yml',dir=root) as source, tempfile.NamedTemporaryFile(suffix='.yml',dir=root) as out:
                subprocess.run(['ruby',str(build.MODULE/'tools/apple_candidate_spec.rb'),str(root),str(framework),source.name,str(config)],check=True)
                subprocess.run(['ruby',str(build.MODULE/'tools/apple_testflight_spec.rb'),source.name,out.name,'-lc','-framework','Security'],check=True)
                subprocess.run(['ruby','-ryaml','-e', "s=YAML.safe_load(File.read(ARGV[0])); b=s['targets']['Console']['settings']['base']; abort unless s['name']=='Console' && b['SWIFT_ACTIVE_COMPILATION_CONDITIONS']=='$(inherited) SPYDER_MESSENGER_V2' && !b.key?('SKIP_INSTALL') && !b.key?('CODE_SIGNING_ALLOWED') && b['OTHER_LDFLAGS'].include?('Security') && b['PRODUCT_BUNDLE_IDENTIFIER']=='com.spyder.wallet'",out.name],check=True)

    def test_spec(self):
        # Fake filesystem only, never a linkable library or an app build.
        root=build.ROOT; base=root/'project.yml'; before=hashlib.sha256(base.read_bytes()).digest()
        (root/'.build').mkdir(exist_ok=True)
        with tempfile.TemporaryDirectory(prefix='spec-test-',dir=root/'.build') as tmp:
            framework=Path(tmp)/'Fake.xcframework'; framework.mkdir()
            with tempfile.NamedTemporaryFile(suffix='.yml',dir=root) as output:
                subprocess.run(['ruby',str(build.MODULE/'tools/apple_candidate_spec.rb'),str(root),str(framework),output.name],check=True)
                subprocess.run(['ruby','-ryaml','-e', '''
a=YAML.safe_load(File.read(ARGV[0])); b=YAML.safe_load(File.read(ARGV[1])); x=a['targets']['Console']; y=b['targets']['Console'];
abort unless b['name']=='ConsoleMessengerCandidate' && a['packages']==b['packages'] && x['settings']['base']['PRODUCT_BUNDLE_IDENTIFIER']==y['settings']['base']['PRODUCT_BUNDLE_IDENTIFIER'];
abort unless y['settings']['base']['CODE_SIGNING_ALLOWED']=='NO' && y['settings']['base']['SKIP_INSTALL']=='YES' && y['settings']['base']['SWIFT_ACTIVE_COMPILATION_CONDITIONS'].include?('SPYDER_MESSENGER_V2');
abort unless y['sources'].length==x['sources'].length+15 && y['sources'].none?{|s| s['path'].include?('Stub') || s['path'].include?('/tests/')};
abort unless y['dependencies'].last['embed']==false && y['dependencies'].last['framework'].end_with?('Fake.xcframework');
''',str(base),output.name],check=True)
            config=Path(tmp)/'SpyderMessengerNetwork.json'; config.write_text('{}')
            with tempfile.NamedTemporaryFile(suffix='.yml',dir=root) as output:
                subprocess.run(['ruby',str(build.MODULE/'tools/apple_candidate_spec.rb'),str(root),str(framework),output.name,str(config)],check=True)
                subprocess.run(['ruby','-ryaml','-e', "s=YAML.safe_load(File.read(ARGV[0]))['targets']['Console']['sources'].last; abort unless s['buildPhase']=='resources' && s['path'].end_with?('/SpyderMessengerNetwork.json')",output.name],check=True)
        self.assertEqual(before,hashlib.sha256(base.read_bytes()).digest())

if __name__=='__main__': unittest.main(verbosity=2)
