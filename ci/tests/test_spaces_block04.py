"""Contract/static integration assurance, plus an actual Swift policy driver when available."""
import copy
import json
import plistlib
import re
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

ROOT=Path(__file__).resolve().parents[2]
DIR=ROOT/"Console/Features/SpyderSpaces"
DOC=ROOT/"docs/universal-identity"
def source(name): return (DIR/name).read_text()

class SpacesBlock04(unittest.TestCase):
    def test_signed_gate_bearer_and_session(self):
        plist=plistlib.loads((ROOT/"Config/Console-Info.plist").read_bytes())
        self.assertIs(plist["SpyderReviewedNativeDeviceAuth"],False)
        self.assertIs(plist["SpyderReviewedNativeSpaces"],False)
        service=source("SpyderSpacesService.swift")
        for token in ("SpyderUniversalAuthConfiguration.nativeDeviceEnabled","coordinator.approve(challenge","coordinator.acceptSession","permitsServiceScope","wallet.isCurrentIdentity","foreground == .active","URLSessionConfiguration.ephemeral","completionHandler(nil)","X-Spyder-Session-ID","X-Spyder-Identity-ID","no-store","session?.invalidateAndCancel()","grant = nil"):
            self.assertIn(token,service)
        for bad in ("UserDefaults","@AppStorage","WalletVault.","/v1/auth/","print("):
            self.assertNotIn(bad,service)
        self.assertIn('config.httpShouldSetCookies = false',service)

    def test_contract_is_additive_and_web_wire_shapes(self):
        before=json.loads((DOC/"openapi-block02.json").read_text())
        after=json.loads((DOC/"openapi-block04.json").read_text())
        for path,spec in before["paths"].items():self.assertEqual(spec,after["paths"][path])
        for key,value in before["components"]["schemas"].items():self.assertEqual(value,after["components"]["schemas"][key])
        extra={k:v for k,v in after["paths"].items() if k not in before["paths"]}
        self.assertEqual(len(extra),10)
        self.assertEqual(sum(m in ("get","post","put","delete") for v in extra.values() for m in v),13)
        for path,methods in extra.items():
            self.assertTrue(path.startswith("/api/v1/identity/spaces"))
            for method,operation in methods.items():
                if method not in ("get","put","post","delete"):continue
                self.assertEqual(operation["security"],[{"nativeBearer":[]}])
                self.assertEqual(operation["x-required-scope"],"spaces.read" if method=="get" else "spaces.write")
                for code,response in operation["responses"].items():
                    if code.startswith("2"):
                        self.assertIn("X-Spyder-Identity-ID",response["headers"])
                        self.assertIn("X-Spyder-Session-ID",response["headers"])
                self.assertFalse(any(p.get("name","").lower() in ("origin","x-csrf-token","x-csrf") for p in operation.get("parameters",[])))
        self.assertEqual(set(after["components"]["schemas"]["SpacesContent"]["properties"]),{"title","template","bio","design","kind","role","phone","email","studio"})
        self.assertEqual(set(after["components"]["schemas"]["SpacesStudioAssetIssue"]["required"]),{"id","contentType","stagedFor"})

    def test_web_schema_fixture(self):
        try: import jsonschema
        except ImportError:self.skipTest("jsonschema unavailable")
        contract=json.loads((DOC/"openapi-block04.json").read_text())
        schema={"$schema":"https://json-schema.org/draft/2020-12/schema","$ref":"#/components/schemas/SpacesContent","components":contract["components"]}
        validator=jsonschema.Draft202012Validator(schema)
        fixture=json.loads((DOC/"spaces-block04-fixture.json").read_text())
        self.assertTrue(validator.is_valid(fixture),list(validator.iter_errors(fixture)))
        cases=[]
        for path,value in [(("template",),"fake"),(("studio","blur"),25),(("title",),"x"*121),(("kind",),"friends"),(("phone",),"998901234567"),(("studio","avatar"),"../x"),(("studio","sections"),[{"kind":"text","title":"t"}]*17)]:
            broken=copy.deepcopy(fixture); obj=broken
            for key in path[:-1]:obj=obj[key]
            obj[path[-1]]=value;cases.append(broken)
        broken=copy.deepcopy(fixture);broken["unknown"]=True;cases.append(broken)
        for broken in cases:self.assertFalse(validator.is_valid(broken))

    def test_local_store_and_editor_do_not_publish(self):
        store=source("SpyderSpaceLocalStore.swift")
        policy=source("SpyderSpacePolicy.swift")
        home=source("SpyderSpacesHome.swift")
        for token in ("SpyderSpacesV1","identity == identity","completeFileProtection","isExcludedFromBackup","SpyderSpaceImage.token(data) == token","index.spaces[slot] == expected","try commit(index)","collectUnindexed","maxSpaces"):
            self.assertIn(token,store)
        self.assertNotIn("URLSession",store)
        self.assertIn("acceptsWireContent",store)
        self.assertIn("publicProjection",policy)
        self.assertIn("Local draft",home)
        self.assertIn("SpyderSpacesService.enabled",home)
        self.assertNotIn("service.connect(",home)
        self.assertIn("SpyderSpacesHome()", (ROOT/"Console/Features/SpyderID/SpyderIdentityPlatformHome.swift").read_text())
        editor=source("SpyderSpaceEditor.swift")
        for token in ("PhotosPicker","staged","loadAssets","saveDraft(value,assets)","access.isCurrentIdentity(ticket","generation == attempt","confirmationDialog","preview"):
            self.assertIn(token,editor)
        self.assertNotIn("URLSession",editor)

    def test_version_publication_access_and_asset_upload(self):
        service=source("SpyderSpacesService.swift")
        policy=source("SpyderSpacePolicy.swift")
        cloud=source("SpyderSpacesCloudWorkspace.swift")
        self.assertLess(service.index('let baseline = try await send("GET"'),service.index('let issue = try json(AssetIssue.self,reply)'))
        self.assertIn('match:row.version',service)
        self.assertIn('original.version == row.version',service)
        self.assertIn('content.studio?.remap(mapping)',service)
        self.assertIn('visibility:.private),staged:assets',service)
        self.assertIn('publication.visibility != .private',policy)
        self.assertIn('row.canPublish',service)
        self.assertIn('row.owner,row.archived != true',service)
        self.assertIn('member.permissions.contains("edit") == edit',service)
        self.assertIn('service.mutate(row,operation:operation)',cloud)
        self.assertIn('I reviewed content and visibility',cloud)
        self.assertIn('needsRefresh=true',cloud)
        self.assertIn('let result=try await service.list()',cloud)

    def test_portable_swift_policy(self):
        swift=shutil.which("swiftc")
        if not swift:self.skipTest("Swift compiler unavailable")
        with tempfile.TemporaryDirectory() as tmp:
            exe=Path(tmp)/"spaces"
            subprocess.run([swift,"-swift-version","5","-warnings-as-errors",str(DIR/"SpyderSpacePolicy.swift"),str(ROOT/"ci/tests/spaces_block04_driver.swift"),"-o",str(exe)],check=True,timeout=60)
            result=subprocess.check_output([str(exe),str(DOC/"spaces-block04-fixture.json")],text=True,timeout=10)
            self.assertIn("PASS: Spaces wire compatibility",result)

if __name__=="__main__":unittest.main()
