#!/usr/bin/env python3
"""Swap the SwiftPM resource only inside a disposable distribution source tree."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import tempfile

ROOT = Path(__file__).resolve().parents[1]
PACKAGE = Path("Packages/SpyderNativeCollection")
RESOURCE = PACKAGE / "Sources/SpyderNativeCollection/Resources/artworks.json"
TEMPLATE = Path("ci/distribution_artworks.json")
PILOT_SHA256 = "f0e5ad2a311a3840e22e451aa524f8b3df98f7d2210d79d5573b908122b00324"
PUBLIC_SHA256 = "3618a73cb88e677e97a6f6ab535c67b548692b7fe8951f6f369ff17c7e877a17"
CHECKSUMS_SHA256 = "1497b2fe6ee697207819a3196844b8ef17c589de090a81afc84f444898652dc3"


def require(ok, reason):
    if not ok:
        raise ValueError(reason)


def pinned(root, relative, digest):
    path = Path(root)
    require(not path.is_symlink(), "Symlinked artwork root")
    for part in relative.parts:
        path = path / part
        require(not path.is_symlink(), "Symlink in artwork path")
    require(path.is_file() and 0 < path.stat().st_size <= 1024 * 1024, f"Invalid {relative}")
    raw = path.read_bytes()
    require(hashlib.sha256(raw).hexdigest() == digest, f"Unreviewed {relative}")
    return raw


def template(root):
    source = json.loads(pinned(root, RESOURCE, PILOT_SHA256))
    raw = pinned(root, TEMPLATE, PUBLIC_SHA256)
    public = json.loads(raw)
    require(len(public) == 12 and [p["id"] for p in public] == [p["id"] for p in source],
            "Incompatible artwork identifiers")
    require(all(item["particles"] != old["particles"] and item["layers"] != old["layers"]
                for item, old in zip(public, source)), "Pilot geometry in public theme")
    return raw


def verify_source(root=ROOT):
    """Return the reviewed distribution resource hash without changing the pilot."""
    return hashlib.sha256(template(root)).hexdigest()


def stage_artwork(root):
    """Replace one staged resource atomically. Never overwrite this checkout."""
    root = Path(root)
    require(not root.samefile(ROOT) and not (root / ".git").exists(), "Use a disposable source copy")
    raw = template(root)
    destination = root / RESOURCE
    require(destination.stat().st_nlink == 1 and not destination.samefile(ROOT / RESOURCE),
            "Artwork must be an independent staged file")
    with tempfile.NamedTemporaryFile(dir=destination.parent, delete=False) as stream:
        tmp = Path(stream.name)
        try:
            stream.write(raw)
            stream.close()
            tmp.chmod(0o644)
            tmp.replace(destination)
        finally:
            tmp.unlink(missing_ok=True)
    pinned(root, RESOURCE, PUBLIC_SHA256)
    return PUBLIC_SHA256


def preview_hashes():
    # Source-only package previews are forbidden even if renamed in the archive.
    checksum_list = pinned(ROOT, PACKAGE / "SHA256SUMS.txt", CHECKSUMS_SHA256)
    previews = {line.split()[0] for line in checksum_list.decode().splitlines()
                if "  Previews/" in line and line.endswith(".png")}
    require(len(previews) == 13, "Unexpected pilot preview set")
    return previews


def verify_app(app):
    """Inspect an unmodified iOS .app, both in the xcarchive and after IPA export."""
    app = Path(app)
    require(app.suffix == ".app" and app.is_dir() and not app.is_symlink(), "Unpacked .app required")
    forbidden = preview_hashes() | {PILOT_SHA256}
    found = []
    # A literal legacy title catches the original JSON inside another file and
    # common pretty-printed copies. Stable identifiers alone remain legitimate.
    marker = b'"Dual Fang"'

    def fail(error):
        raise error

    for parent, dirs, files in os.walk(app, onerror=fail):
        directory = Path(parent)
        require(not any((directory / name).is_symlink() for name in dirs), "Symlinked app directory")
        for name in files:
            path = directory / name
            require(path.is_file() and not path.is_symlink(), "Non-regular file in app")
            digest = hashlib.sha256()
            tail = b""
            with path.open("rb") as stream:
                for chunk in iter(lambda: stream.read(1024 * 1024), b""):
                    digest.update(chunk)
                    require(marker not in tail + chunk, "Embedded pilot artwork")
                    tail = chunk[-len(marker):]
            checksum = digest.hexdigest()
            require(checksum not in forbidden, "Pilot artwork or preview in app")
            if name.casefold() == "artworks.json" or checksum == PUBLIC_SHA256:
                require(name == "artworks.json" and checksum == PUBLIC_SHA256
                        and directory.name.endswith("SpyderNativeCollection.bundle"),
                        "Unexpected collection resource or bundle")
                found.append(path)
    require(len(found) == 1, "Expected exactly one public artwork collection")
    return PUBLIC_SHA256


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--app", type=Path, help="Verify an unpacked .app instead of the source")
    args = parser.parse_args()
    try:
        result = verify_app(args.app) if args.app else verify_source()
    except (OSError, ValueError) as error:
        parser.error(str(error))
    print(json.dumps({"scope": "app" if args.app else "source", "artwork_sha256": result}))
