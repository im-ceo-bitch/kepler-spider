import hashlib
import importlib.util
from pathlib import Path
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location('snapshot', ROOT/'ci/verify_production_snapshot.py')
snapshot = importlib.util.module_from_spec(spec)
spec.loader.exec_module(snapshot)


class SnapshotTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        (self.root/'Console').mkdir()
        self.file = self.root/'Console/test.swift'
        self.file.write_bytes(b'original')
        self.manifest = dict(schema=1, production_ready=False, sha256={'Console/test.swift': hashlib.sha256(b'original').hexdigest()})

    def verify(self):
        return snapshot.verify(self.root, self.manifest, ('Console',))

    def test_exact_snapshot(self): self.assertEqual(self.verify(), [])
    def test_changed(self):
        self.file.write_bytes(b'changed')
        self.assertIn('Console/test.swift: SHA-256 mismatch', self.verify())
    def test_missing(self):
        self.file.unlink()
        self.assertIn('Console/test.swift: missing', self.verify())
    def test_new_source(self):
        (self.root/'Console/extra.swift').touch()
        self.assertIn('Console/extra.swift: unexpected source/resource', self.verify())
    def test_symlink(self):
        self.file.unlink()
        (self.root/'outside').write_bytes(b'original')
        self.file.symlink_to(self.root/'outside')
        self.assertIn('Console/test.swift: symlink forbidden', self.verify())
    def test_traversal(self):
        self.manifest['sha256']['../escape'] = 'a'*64
        self.assertIn('invalid manifest entry', self.verify())
    def test_no_release(self):
        self.manifest['production_ready'] = True
        self.assertEqual(self.verify(), ['invalid candidate manifest'])
    def test_invalid_manifest_type(self):
        self.assertEqual(snapshot.verify(self.root, [], ('Console',)), ['invalid candidate manifest'])
    def test_symlink_root(self):
        (self.root/'Console').rename(self.root/'other')
        (self.root/'Console').symlink_to(self.root/'other', target_is_directory=True)
        self.assertIn('Console: symlink forbidden', self.verify())
    def test_build_cache_ignored(self):
        (self.root/'Console/__pycache__').mkdir()
        (self.root/'Console/__pycache__/temporary.pyc').touch()
        self.assertEqual(self.verify(), [])


if __name__ == '__main__': unittest.main()
