#!/bin/bash
# Run only on a Mac with Xcode, XcodeGen and the desired simulator runtime installed.
set -euo pipefail
cd "$(dirname "$0")/../.."
for tool in xcodebuild xcrun xcodegen python3 ruby; do
  command -v "$tool" >/dev/null || { echo "Missing $tool" >&2; exit 2; }
done
export PYTHONDONTWRITEBYTECODE=1
python3 ci/verify_repo.py
python3 ci/verify_production_snapshot.py
mkdir -p .build
output="$(mktemp -d "$PWD/.build/visual-qa.XXXXXX")"
echo "Results in $output"
spec="$(mktemp "$PWD/.spyder-qa.XXXXXX")"
project="$PWD/SpyderVisualQA.xcodeproj"
if [[ -e "$project" || -L "$project" ]]; then rm -f "$spec"; echo "Existing QA project, refusing to overwrite"; exit 2; fi
device=""
cleanup() {
  if [[ -n "$device" ]]; then
    xcrun simctl shutdown "$device" >/dev/null 2>&1 || true
    xcrun simctl delete "$device" || true
  fi
  rm -f "$spec"
  if [[ -d "$project" && ! -L "$project" ]]; then mv "$project" "$output/" ; fi
}
trap cleanup EXIT
ruby -ryaml -rjson -e '
  s = YAML.safe_load(File.read("project.yml"))
  s["name"] = "SpyderVisualQA"
  s["targets"]["SpyderEntryUITests"] = {
    "type"=>"bundle.ui-testing","platform"=>"iOS","deploymentTarget"=>"17.0",
    "sources"=>[{"path"=>"qa/NativeExperience/SpyderEntryUITests.swift"}],
    "dependencies"=>[{"target"=>"Console"}],
    "settings"=>{"base"=>{"GENERATE_INFOPLIST_FILE"=>"YES","PRODUCT_BUNDLE_IDENTIFIER"=>"com.spyder.wallet.entry-tests","TEST_TARGET_NAME"=>"Console","SWIFT_VERSION"=>"5.0"}}
  }
  s["targets"]["Console"]["scheme"]["testTargets"] << "SpyderEntryUITests"
  puts YAML.dump(s)
' > "$spec"
mv "$spec" "$spec.yml"
spec="$spec.yml"
xcodegen generate --spec "$spec" --project "$PWD"
xcrun simctl list runtimes --json > "$output/runtimes.json"
runtime="${RUNTIME_ID:-$(python3 - "$output/runtimes.json" <<'PY'
import json,sys
r=[v for v in json.load(open(sys.argv[1]))["runtimes"] if v["identifier"].startswith("com.apple.CoreSimulator.SimRuntime.iOS-") and v["isAvailable"] and int(v["version"].split(".")[0])>=17]
if not r: sys.exit("No installed iOS 17+ runtime")
print(max(r,key=lambda v: tuple(map(int,v["version"].split("."))))["identifier"])
PY
)}"
type="${DEVICE_TYPE:-com.apple.CoreSimulator.SimDeviceType.iPhone-16}"
device="$(xcrun simctl create "Spyder QA $$" "$type" "$runtime")"
xcrun simctl boot "$device"
xcrun simctl bootstatus "$device" -b
xcodebuild -version > "$output/environment.txt"
printf '%s %s\n' "$type" "$runtime" >> "$output/environment.txt"
args=(-project "$project" -scheme Console -configuration Debug -destination "platform=iOS Simulator,id=$device" -derivedDataPath "$output/DD" -parallel-testing-enabled NO)
xcodebuild "${args[@]}" build-for-testing 2>&1 | tee "$output/build.log"
failed=0
for run in ru-light en-dark uz-ax; do
  case "$run" in
    ru-light) style=light; size=large; lang=ru; region=ru_RU ;;
    en-dark) style=dark; size=large; lang=en; region=en_US ;;
    uz-ax) style=light; size=accessibility-extra-extra-large; lang=uz; region=uz_UZ ;;
  esac
  xcrun simctl ui "$device" appearance "$style"
  xcrun simctl ui "$device" content_size "$size"
  extra=()
  if [[ "$run" != ru-light ]]; then extra+=(-only-testing:SpyderEntryUITests/SpyderEntryUITests/testEntryAndRecovery); fi
  xcodebuild "${args[@]}" -testLanguage "$lang" -testRegion "${region#*_}" ${extra[@]+"${extra[@]}"} -resultBundlePath "$output/$run.xcresult" test-without-building 2>&1 | tee "$output/$run.log" || failed=1
  if [[ -d "$output/$run.xcresult" ]]; then
    xcrun xcresulttool export attachments --path "$output/$run.xcresult" --output-path "$output/$run" || echo 'Open xcresult in Xcode for attachments.'
  fi
done
exit "$failed"
