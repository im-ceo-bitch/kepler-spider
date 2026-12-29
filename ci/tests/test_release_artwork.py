"""Distribution-only theme staging and inspection of an extracted app fixture."""
import importlib.util
import json
from pathlib import Path
import shutil
import tempfile
import unittest
from xml.etree import ElementTree


spec = importlib.util.spec_from_file_location("release_artwork", Path(__file__).parents[1] / "release_artwork.py")
art = importlib.util.module_from_spec(spec)
spec.loader.exec_module(art)


def contained(x, y, polygon):
    # Same even-odd fill rule as the native Canvas renderer.
    inside = False
    ax, ay = polygon[-1]
    for bx, by in polygon:
        if (ay > y) != (by > y) and x < ax + (bx - ax) * (y - ay) / (by - ay):
            inside = not inside
        ax, ay = bx, by
    return inside


class DistributionArtwork(unittest.TestCase):
    def setUp(self):
        scratch = tempfile.TemporaryDirectory()
        self.addCleanup(scratch.cleanup)
        self.root = Path(scratch.name) / "src"
        for path in (art.RESOURCE, art.TEMPLATE):
            (self.root / path).parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(art.ROOT / path, self.root / path)
        self.resource = self.root / art.RESOURCE
        self.pilot = self.resource.read_bytes()
        self.app = self.root.parent / "Console.app"
        self.bundle = self.app / "SpyderNativeCollection_SpyderNativeCollection.bundle"
        self.bundle.mkdir(parents=True)
        self.bundled = self.bundle / "artworks.json"

    def test_legacy_selection_and_geometry(self):
        self.assertEqual(art.verify_source(self.root), art.PUBLIC_SHA256)
        self.assertEqual(self.resource.read_bytes(), self.pilot)
        self.assertEqual(art.stage_artwork(self.root), art.PUBLIC_SHA256)
        self.assertEqual(self.pilot, (art.ROOT / art.RESOURCE).read_bytes())
        original = json.loads(self.pilot)
        actual = json.loads(self.resource.read_bytes())
        self.assertEqual([a["id"] for a in original], [a["id"] for a in actual])
        self.assertEqual(len({a["name"] for a in actual}), 12)
        self.assertEqual(len({json.dumps(a["layers"]) for a in actual}), 12)
        for item in actual:
            self.assertEqual(set(item), {"id", "name", "description", "aspect", "layers", "particles"})
            self.assertTrue(item["description"] and 0.2 < item["aspect"] < 2)
            self.assertEqual([layer["role"] for layer in item["layers"]], ["accent", "core"])
            self.assertEqual(len(item["particles"]), 480)
            self.assertEqual(len({tuple(p[:2]) for p in item["particles"]}), 480)
            for layer in item["layers"]:
                self.assertTrue(layer["polygons"])
                for poly in layer["polygons"]:
                    self.assertGreaterEqual(len(poly), 3)
                    self.assertTrue(all(0 <= x <= 1 and 0 <= y <= 1 for x, y in poly))
            for x, y, seed in item["particles"]:
                self.assertTrue(0 <= min(x, y, seed) <= max(x, y, seed) <= 1)
                self.assertTrue(any(sum(contained(x, y, poly) for poly in layer["polygons"]) % 2
                                    for layer in item["layers"]), item["id"])

    def test_source_protection_and_drift(self):
        with self.assertRaises(ValueError):
            art.stage_artwork(art.ROOT)
        self.resource.unlink()
        self.resource.symlink_to(art.ROOT / art.RESOURCE)
        with self.assertRaises(ValueError):
            art.stage_artwork(self.root)
        self.resource.unlink()
        self.resource.write_bytes(self.pilot)
        (self.root / art.TEMPLATE).write_bytes(self.pilot)
        with self.assertRaises(ValueError):
            art.stage_artwork(self.root)
        self.assertEqual(self.pilot, self.resource.read_bytes())

    def test_signed_app_resource_contract(self):
        with self.assertRaises(ValueError):
            art.verify_app(self.app)
        self.bundled.write_bytes(self.pilot)
        with self.assertRaises(ValueError):
            art.verify_app(self.app)
        art.stage_artwork(self.root)
        shutil.copyfile(self.resource, self.bundled)
        self.assertEqual(art.verify_app(self.app), art.PUBLIC_SHA256)
        for extra in (self.pilot, self.resource.read_bytes(), b"prefix" + self.pilot,
                      json.dumps(json.loads(self.pilot), indent=1).encode(),
                      (art.ROOT / art.PACKAGE / "Previews/collection-12.png").read_bytes()):
            (self.app / "renamed.dat").write_bytes(extra)
            with self.assertRaises(ValueError):
                art.verify_app(self.app)
        (self.app / "renamed.dat").unlink()
        (self.app / "artworks.json").symlink_to(self.bundled)
        with self.assertRaises(ValueError):
            art.verify_app(self.app)

    def test_review_sheet_uses_the_published_paths(self):
        svg = art.ROOT / "docs/messenger/production-experience-2.0/activation/licenses/distribution-artwork.svg"
        grid = ElementTree.parse(svg)
        paths = grid.findall(".//{http://www.w3.org/2000/svg}path")
        names = grid.findall(".//{http://www.w3.org/2000/svg}text")
        artworks = json.loads((self.root / art.TEMPLATE).read_bytes())
        self.assertEqual([node.text for node in names], [item["name"] for item in artworks])
        layers = [layer for item in artworks for layer in item["layers"]]
        self.assertEqual(len(paths), len(layers))
        for path, layer in zip(paths, layers):
            expected = "".join("M" + " ".join(f"{100*x:g},{100*y:g}" for x, y in poly) + "Z"
                               for poly in layer["polygons"])
            self.assertEqual(path.get("d"), expected)
            self.assertEqual(path.get("fill-rule"), "evenodd")
