"""Card 05 contract and integration checks. Swift driver runs where Swift is installed."""
import json, plistlib, shutil, subprocess, tempfile, unittest
from pathlib import Path
ROOT=Path(__file__).resolve().parents[2]
D=ROOT/'docs/universal-identity'
C=ROOT/'Console/Features/SpyderCards'
S=ROOT/'Console/Features/SpyderSpaces'
def read(name):return (C/name).read_text()
class CardsBlock05(unittest.TestCase):
    def test_release_gate_and_additive_contract(self):
        plist=plistlib.loads((ROOT/'Config/Console-Info.plist').read_bytes())
        for flag in ('SpyderReviewedNativeDeviceAuth','SpyderReviewedNativeSpaces','SpyderReviewedNativeCards'):self.assertIs(plist[flag],False)
        self.assertNotIn('com.apple.developer.nfc.readersession.formats',plistlib.loads((ROOT/'Config/Console.entitlements').read_bytes()))
        a=json.loads((D/'openapi-block04.json').read_text());b=json.loads((D/'openapi-block05.json').read_text())
        for key,val in a['paths'].items():self.assertEqual(val,b['paths'][key])
        for key,val in a['components']['schemas'].items():self.assertEqual(val,b['components']['schemas'][key])
        extra={k:v for k,v in b['paths'].items() if k not in a['paths']}
        self.assertEqual(len(extra),5)
        for path,spec in extra.items():
            for method,op in spec.items():
                if method not in ('get','post','delete'):continue
                if path.startswith('/api/'):
                    self.assertEqual(op['security'],[{'nativeBearer':[]}])
                    self.assertEqual(op['x-required-scope'],'spaces.read' if method=='get' else 'spaces.write')
                    for status,response in op['responses'].items():
                        if status.startswith('2'):self.assertIn('X-Spyder-Session-ID',response['headers'])
                else:
                    self.assertEqual(op['security'],[])
                    self.assertEqual(op['responses']['200']['headers']['Cache-Control']['schema']['const'],'no-store')
    def test_card_wire_schema(self):
        try:import jsonschema
        except ImportError:self.skipTest('jsonschema unavailable')
        contract=json.loads((D/'openapi-block05.json').read_text())
        schema={'$ref':'#/components/schemas/CardsCardLink','components':contract['components']}
        validator=jsonschema.Draft202012Validator(schema)
        card={'id':'a'*32,'label':'Office','createdAt':1760000000,'revoked':False}
        self.assertTrue(validator.is_valid(card))
        for changes in ({'id':'A'*32},{'id':'../x'},{'label':''},{'label':'x'*61},{'createdAt':-1},{'revoked':'false'},{'url':'https://evil.test'}):
            self.assertFalse(validator.is_valid(card|changes))
    def test_reader_is_public_only(self):
        s=read('SpyderCardPublicationReader.swift')
        for token in ('URLSessionConfiguration.ephemeral','httpCookieStorage=nil','httpShouldSetCookies=false','completionHandler(nil)','no-store','/v1/public/','/v1/public/cards/','S.acceptsWireContent','snapshot==expected','response.url==url'):
            self.assertIn(token,s)
        for token in ('Authorization','Bearer ','/draft','UserDefaults','Keychain'):
            self.assertNotIn(token,s)
    def test_designer_revalidates_and_revokes(self):
        s=read('SpyderCardDesigner.swift')
        for token in ('row.draft.content.publicProjection','snapshot.content','reader.publication','reader.resolve','try await verify(old,art:art,token:token)','try await service.revokeCard','try await service.issueCard','access.isCurrentIdentity','generation=UUID()','withTaskCancellationHandler','expirationDate','retainedExport?.remove()','NDEF'):
            self.assertIn(token,s)
        self.assertEqual(s.count('try await verify(old,art:art,token:token)'),2)
        self.assertNotIn('row.content.publicProjection',s)
        service=(S/'SpyderSpacesService.swift').read_text()
        for token in ('SpyderReviewedNativeCards','row.owner','SpyderCardPolicy.mayIssue(previous)','links.contains(link)','accepted:201','accepted:204'):
            self.assertIn(token,service)
        self.assertIn('SpyderCardsHome()', (ROOT/'Console/Features/SpyderID/SpyderIdentityPlatformHome.swift').read_text())
    def test_real_export_implementations(self):
        p=read('SpyderCardPolicy.swift')
        for token in ('/MediaBox','/TrimBox','/BleedBox','startxref','0xd1,0x01','BEGIN:VCARD','Target','publicProjection'):
            self.assertIn(token,p)
        r=read('SpyderCardRenderer.swift')
        for token in ('CIFilter.qrCodeGenerator()','matrix.width+8','interpolationQuality = .none','paper.pixelWidth','paper.pixelHeight','C.printPDF'):
            self.assertIn(token,r)
        m=read('SpyderCardMovie.swift')
        for token in ('AVAssetWriter','AVVideoCodecType.h264','frames=96,fps:Int32=24','writer.status == .completed','Task.checkCancellation()'):
            self.assertIn(token,m)
        e=read('SpyderCardExport.swift')
        for token in ('completeFileProtection','UIActivityViewController','isExcludedFromBackup','removeItem'):
            self.assertIn(token,e)
    def test_portable_swift(self):
        swift=shutil.which('swiftc')
        if not swift:self.skipTest('Swift compiler unavailable')
        with tempfile.TemporaryDirectory() as temp:
            target=Path(temp)/'cards'
            subprocess.run([swift,str(S/'SpyderSpacePolicy.swift'),str(C/'SpyderCardPolicy.swift'),str(ROOT/'ci/tests/cards_block05_driver.swift'),'-o',str(target)],check=True,timeout=90)
            subprocess.run([str(target),str(D/'spaces-block04-fixture.json')],check=True,timeout=30)
if __name__=='__main__':unittest.main()
