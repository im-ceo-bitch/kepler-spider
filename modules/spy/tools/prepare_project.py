"""Generate opt-in XcodeGen spec/plist; preserve production spec and plist."""
from pathlib import Path
import plistlib
root=Path(__file__).resolve().parents[3]
s=(root/'project.yml').read_text()
anchor='    dependencies:\n      - package: NativeComposerKit\n'
assert s.count(anchor)==1, 'Unexpected project layout; refusing to patch'
s=s.replace(anchor,'    dependencies:\n      - framework: modules/spy/build/SpyCoreFFI.xcframework\n        embed: false\n      - package: NativeComposerKit\n')
anchor='      - path: Shared/SpyderID\n'; assert s.count(anchor)==1
s=s.replace(anchor,anchor+'      - path: modules/spy/bindings/swift\n')
anchor='        SWIFT_VERSION: 5.10\n'; assert s.count(anchor)>=1
s=s.replace(anchor,anchor+'        SWIFT_ACTIVE_COMPILATION_CONDITIONS: "$(inherited) SPY_EXPERIMENTAL"\n        SWIFT_INCLUDE_PATHS: "$(inherited) $(SRCROOT)/modules/spy/bindings/c-api"\n',1)
anchor='INFOPLIST_FILE: Config/Console-Info.plist'; assert s.count(anchor)==1
s=s.replace(anchor,'INFOPLIST_FILE: Config/Console-SPY-Experimental.plist')
(root/'project.spy.generated.yml').write_text(s)
p=plistlib.loads((root/'Config/Console-Info.plist').read_bytes())
uti='com.spyder.file.spy'
p.setdefault('UTExportedTypeDeclarations',[]).append({'UTTypeIdentifier':uti,'UTTypeDescription':'SPY Protected File','UTTypeConformsTo':['public.data','public.content'],'UTTypeTagSpecification':{'public.filename-extension':['spy'],'public.mime-type':['application/vnd.spyder.spy']}})
p.setdefault('CFBundleDocumentTypes',[]).append({'CFBundleTypeName':'SPY Protected File','CFBundleTypeRole':'Viewer','LSHandlerRank':'Owner','LSItemContentTypes':[uti]})
(root/'Config/Console-SPY-Experimental.plist').write_bytes(plistlib.dumps(p,sort_keys=False))
print('Run from repository root: xcodegen generate --spec project.spy.generated.yml')
