"""Web v07 parity, cryptographic fixture and fail-closed iOS integration."""
import copy, hashlib, json, plistlib, shutil, subprocess, tempfile, unittest
from pathlib import Path
ROOT=Path(__file__).resolve().parents[2]
DOC=ROOT/'docs/universal-identity'
DIR=ROOT/'Console/Features/SpyderSignature'
def src(name):return (DIR/name).read_text()
class SignatureBlock06(unittest.TestCase):
    def test_approved_native_and_svg_reference(self):
        self.assertEqual(hashlib.sha256((DIR/'SpyderSignatureView.swift').read_bytes()).hexdigest(),'50ffa6455b2743705735f5332467fefb0743ab88ca1d9c06793c773aa4403501')
        self.assertEqual(hashlib.sha256((DOC/'signature/SpyderSignature-v1.svg').read_bytes()).hexdigest(),'5a43951db773d5f882d39336877b45fb380f1c91dcf74004c51b60ee4f1bafae')
    def test_additive_contract_and_scope_separation(self):
        old=json.loads((DOC/'openapi-block05.json').read_text());new=json.loads((DOC/'openapi-block06.json').read_text())
        for k,v in old['paths'].items():self.assertEqual(v,new['paths'][k])
        for k,v in old['components']['schemas'].items():self.assertEqual(v,new['components']['schemas'][k])
        extra={k:v for k,v in new['paths'].items() if k not in old['paths']}
        self.assertEqual(len(extra),9)
        for path,ops in extra.items():
            for method,op in ops.items():
                if method not in ('get','post','delete'):continue
                if '/device/' in path or path.startswith('/v1/public/'):self.assertEqual(op['security'],[])
                else:
                    self.assertEqual(op['security'],[{'nativeBearer':[]}])
                    self.assertEqual(op['x-required-scope'],'signatures.read' if method=='get' else 'signatures.write')
                    for status,r in op['responses'].items():
                        if status.startswith('2'):self.assertIn('X-Spyder-Identity-ID',r['headers'])
        self.assertEqual(set(new['components']['schemas']['SignatureSessionDescriptor']['properties']['scopes']['items']['enum']),{'signatures.read','signatures.write'})
        self.assertEqual(set(new['components']['schemas']['SessionDescriptor']['properties']['scopes']['items']['enum']),{'profile.read','profile.write','spaces.read','spaces.write'})
    def test_web_crypto_vector_independent_verification(self):
        try:
            from cryptography.hazmat.primitives.asymmetric import ec,utils
            from cryptography.hazmat.primitives import hashes
            from cryptography.exceptions import InvalidSignature
        except ImportError:self.skipTest('cryptography unavailable')
        v=json.loads((DOC/'signature/web-v07-vector.json').read_text());r=v['receipt'];p=r['proof']
        fields=['protocol','receiptId','handle','scope','business','space','digest','bytes','createdAt','publicKey']
        body=json.dumps([p[k] for k in fields],ensure_ascii=False,separators=(',',':')).encode()
        self.assertEqual(body.hex(),v['canonicalHex'])
        doc=bytes.fromhex(v['documentHex'])
        self.assertEqual(hashlib.sha256(doc).hexdigest(),p['digest'])
        self.assertEqual(len(doc),p['bytes'])
        sig=bytes.fromhex(r['signature']);self.assertEqual(len(sig),64)
        key=ec.EllipticCurvePublicKey.from_encoded_point(ec.SECP256R1(),bytes.fromhex(p['publicKey']))
        der=utils.encode_dss_signature(int.from_bytes(sig[:32],'big'),int.from_bytes(sig[32:],'big'))
        key.verify(der,body,ec.ECDSA(hashes.SHA256()))
        self.assertEqual(hashlib.sha256(b'spyder-signature-anchor-v1\0'+body+sig).hexdigest(),r['commitment'])
        for field,value in [('receiptId','f'*32),('handle','someone'),('scope','personal'),('business','Other'),('space','other'),('digest','a'*64),('bytes',p['bytes']+1),('createdAt',p['createdAt']+1),('protocol','spyder-local-signature-v1')]:
            bad=p|{field:value}
            changed=json.dumps([bad[k] for k in fields],ensure_ascii=False,separators=(',',':')).encode()
            with self.assertRaises(InvalidSignature):key.verify(der,changed,ec.ECDSA(hashes.SHA256()))
    def test_wire_schema(self):
        try:import jsonschema
        except ImportError:self.skipTest('jsonschema unavailable')
        c=json.loads((DOC/'openapi-block06.json').read_text());v=json.loads((DOC/'signature/web-v07-vector.json').read_text())['receipt']
        validator=jsonschema.Draft202012Validator({'$ref':'#/components/schemas/SignatureReceipt','components':c['components']})
        self.assertTrue(validator.is_valid(v),list(validator.iter_errors(v)))
        for field,val in [('identity','on-chain'),('anchor','confirmed'),('signature','f'),('commitment','xyz'),('extra',True)]:
            self.assertFalse(validator.is_valid(v|{field:val}))
        bad=copy.deepcopy(v);bad['proof']['bytes']=52_428_801;self.assertFalse(validator.is_valid(bad))
    def test_isolated_keys_and_bounded_files(self):
        c=src('SpyderSignatureCrypto.swift')
        for token in ('kSecAttrTokenIDSecureEnclave','kSecAttrAccessibleWhenUnlockedThisDeviceOnly','.privateKeyUsage,.userPresence','realm.rawValue','SecKeyCopyExternalRepresentation(publicKey','SecKeyCreateSignature','ecdsaSignatureMessageX962SHA256','rawRepresentation','SHA256()','NSFileCoordinator','read(upToCount:256*1024)','startAccessingSecurityScopedResource','Task.checkCancellation()'):
            self.assertIn(token,c)
        self.assertNotIn('privateKey.rawRepresentation',c)
        self.assertNotIn('URLSession',c)
        store=src('SpyderSignatureLocalStore.swift')
        for token in ('completeFileProtection','isExcludedFromBackup','decoded.identity==identity','records.count<=128','SpyderSignatureCrypto.verifies(.local(receipt))'):
            self.assertIn(token,store)
    def test_no_false_verified_state_and_gateway_gate(self):
        plist=plistlib.loads((ROOT/'Config/Console-Info.plist').read_bytes())
        self.assertIs(plist['SpyderReviewedNativeSignature'],False);self.assertIs(plist['SpyderReviewedNativeDeviceAuth'],False)
        s=src('SpyderSignatureService.swift')
        for token in ('signatureChallenge','signatureExchange','allowedScopes:UniversalServiceSessionDescriptor.signatureScopes','httpShouldSetCookies=false','completionHandler(nil)','X-Spyder-Identity-ID','proof.matches','SpyderSignatureCrypto.verifies','/v1/public/signatures/','no-store'):
            self.assertIn(token,s)
        verify=src('SpyderSignatureVerifyPage.swift')
        for token in ('fingerprint==evidence.fingerprint','onlineAt=nil','receipt.signature==expected.signature','expected.revokedAt==nil || receipt.revokedAt != nil','P.parseVerification','VNDetectBarcodesRequest','DataScannerViewController'):
            self.assertIn(token,verify)
        network=src('SpyderSignatureNetworkPage.swift')
        for token in ('service.prepare','service.complete','service.revoke','service.createRequest','service.closeRequest','fresh.maySign','reader.receipt','latest.revokedAt==nil','generation=UUID()'):
            self.assertIn(token,network)
        self.assertIn('SpyderSignatureHome(ticket:loadedTicket)',(ROOT/'Console/Features/SpyderID/SpyderIdentityPlatformHome.swift').read_text())
    def test_portable_swift(self):
        swift=shutil.which('swiftc')
        if not swift:self.skipTest('Swift compiler unavailable')
        with tempfile.TemporaryDirectory() as folder:
            target=Path(folder)/'signature'
            subprocess.run([swift,str(ROOT/'Console/Features/SpyderSpaces/SpyderSpacePolicy.swift'),str(DIR/'SpyderSignaturePolicy.swift'),str(ROOT/'ci/tests/signature_block06_driver.swift'),'-o',str(target)],check=True,timeout=90)
            subprocess.run([str(target),str(DOC/'signature/web-v07-vector.json')],check=True,timeout=30)
if __name__=='__main__':unittest.main()
