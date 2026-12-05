from pathlib import Path
import unittest, subprocess, tempfile, shutil
ROOT=Path(__file__).resolve().parents[2]
B=ROOT/'Console/Features/SpyderID'

class PassCloudDisabled(unittest.TestCase):
    def test_default_build_has_no_cloud_flag(self):
        for name in ('project.yml','project.pass-extensions.yml'):
            self.assertNotIn('SPYDER_PASS_ICLOUD',(ROOT/name).read_text())
    def test_ui_and_automatic_sync_guarded(self):
        store=(B/'SpyderIDStore.swift').read_text()
        self.assertIn('private func schedulePassSync() {\n        guard PassCloudAvailability.enabled else { return }',store)
        self.assertIn('func setPassAutoSync(_ enabled: Bool) throws {\n        guard PassCloudAvailability.enabled else { throw SpyderIDFailure.configuration }',store)
        views=(B/'SpyderPassStorageViews.swift').read_text()
        self.assertIn('#else\nstruct PassCloudView: View {',views)
        self.assertIn('Cloud sync is disabled in this version.',views)
        self.assertIn('Temporarily disabled',(B/'SpyderPassDataView.swift').read_text())
    def test_disabled_cloud_engine_executes_fail_closed(self):
        swift=shutil.which('swiftc')
        if not swift: self.skipTest('Swift unavailable')
        with tempfile.TemporaryDirectory() as tmp:
            driver=Path(tmp)/'Driver.swift'; exe=Path(tmp)/'cloud-off'
            driver.write_text('''
import Foundation
struct SpyderIDStore {}
enum SpyderIDFailure: Error { case configuration }
@main struct Driver {
    @MainActor static func main() async {
        precondition(!PassCloudAvailability.enabled)
        for auth in [true, false] {
            do {
                _ = try await PassCloud.sync(store: SpyderIDStore(), recovery: "test", authenticate: auth)
                fatalError("Disabled sync unexpectedly succeeded")
            } catch SpyderIDFailure.configuration {
                precondition(!PassCloud.inFlight)
            } catch { fatalError("Unexpected error") }
        }
        print("PASS: manual and automatic sync fail closed")
    }
}
''')
            subprocess.run([swift,str(B/'SpyderPassCloud.swift'),str(B/'SpyderPassSyncPolicy.swift'),str(driver),'-o',str(exe)],check=True,timeout=40)
            self.assertIn('PASS: manual and automatic sync fail closed',subprocess.check_output([str(exe)],text=True,timeout=10))
