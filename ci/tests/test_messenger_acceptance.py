import importlib.util
from pathlib import Path
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location('acceptance', ROOT/'ci/messenger_acceptance.py')
a = importlib.util.module_from_spec(spec)
spec.loader.exec_module(a)

class AcceptanceTests(unittest.TestCase):
    def test_real_exit_codes(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp)
            self.assertEqual(a.run_check('success',[sys.executable,'-c','print("fixture")'],path,5)['state'],'passed')
            failed = a.run_check('failure',[sys.executable,'-c','raise SystemExit(9)'],path,5)
            self.assertEqual((failed['state'],failed['exit_code']),('failed',9))
            self.assertEqual(a.run_check('missing',[str(path/'missing')],path,5)['state'],'unavailable')
            self.assertEqual(a.run_check('slow',[sys.executable,'-c','import time; time.sleep(5)'],path,1)['state'],'timeout')
            self.assertIn('fixture',(path/'success.log').read_text())

if __name__ == '__main__': unittest.main()
