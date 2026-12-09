#!/usr/bin/env python3
"""Local tests of build planning, generated spec and XCFramework metadata only."""
import hashlib
import json
import sys
from pathlib import Path
import plistlib
import subprocess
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
        h, o = 'a'*64, 'b'*64
        fixture = {'version':1,'anchor':{'chain_id':'spider-names-devnet-1','genesis_hash':h,'validator_set_hash':o},
            'validators':{'chain_id':'spider-names-devnet-1','genesis_hash':h,'members':[{'public_key':h,'power':1}]},
            'proof_origins':['https://proof-a.example','https://proof-b.example'],
            'directory_origins':['https://directory-a.example','https://directory-b.example'],
            'identity_submit_origin':'https://proof-a.example','listen_addresses':['/ip4/0.0.0.0/tcp/0'],
            'max_age_ms':300000,'max_future_ms':10000,'minimum_height':0}
        with tempfile.TemporaryDirectory() as tmp:
            path=Path(tmp)/'config.json'
            cmd=[sys.executable,str(build.MODULE/'tools/build_apple_candidate.py'),'--network-preflight','--network-config',str(path)]
            path.write_text(json.dumps(fixture))
            self.assertEqual(subprocess.run(cmd,capture_output=True).returncode,0)
            fixture.pop('identity_submit_origin'); path.write_text(json.dumps(fixture))
            self.assertNotEqual(subprocess.run(cmd,capture_output=True).returncode,0)
            path.write_bytes(b' '*131073)
            self.assertNotEqual(subprocess.run(cmd,capture_output=True).returncode,0)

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
