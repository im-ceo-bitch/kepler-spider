#!/usr/bin/env python3
"""Inventory the pinned release graphs, not every dependency in Cargo.lock.

Default verifies the committed review without Cargo. --compare rebuilds from
local pinned package sources with Cargo offline. Neither approves distribution.
"""
import argparse
import hashlib
import json
from pathlib import Path
import re
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
DOCS = ROOT / "docs/messenger/production-experience-2.0/activation/licenses"
MODULE = ROOT / "modules/spyder-communication"
TARGETS = {"iOS": ("aarch64-apple-ios", ["--no-default-features", "--features", "transport,signal-lab"]),
           "Linux": ("x86_64-unknown-linux-gnu", [])}
LOCAL = ("NativeComposerKit", "NativeSplashKit", "NavigationOverlayKit", "SpyderCore", "SpyderNativeCollection")
INPUTS = ["modules/spyder-communication/Cargo." + suffix for suffix in ("toml", "lock")] + [
    "modules/spyder-light-node/chain/Cargo.toml", "project.yml",
    "deploy/messenger/build-nodes.sh", "Packages/SpyderNativeCollection/NOTICE.md",
    *["Packages/" + name + "/Package.swift" for name in LOCAL]]
LEGAL = re.compile(r"^(?:licen[sc]e|unlicense|copying|copyright|notices?)(?:$|[.\-_])", re.I)
REPORTS = ("NOTICES.txt", "components.json", "assets.json")


def sha(raw):
    return hashlib.sha256(raw).hexdigest()


def packed(obj):
    return (json.dumps(obj, ensure_ascii=False, sort_keys=True, indent=2) + "\n").encode()


def require(ok, message):
    if not ok:
        raise ValueError(message)


def inputs():
    spec = (ROOT / "project.yml").read_text()
    swift = (ROOT / "Packages/SpyderCore/Package.swift").read_text()
    require("exactVersion: 2.0.1" in spec and "bip39-mnemonic-kit" in spec
            and 'exact: "2.0.1"' in swift and set(re.findall(r"- package: (\w+)", spec)) == set(LOCAL) | {"BIP39MnemonicKit"},
            "Review Swift packages and refresh the inventory")
    build = (MODULE / "tools/build_apple_candidate.py").read_text()
    require("'--features','transport,signal-lab'" in build and "'aarch64-apple-ios'" in build,
            "Review the iOS build recipe")
    # Signing and network setup can change independently. Pin the actual
    # release recipe and compare it on every check.
    recipe = next((s.strip() for s in build.splitlines() if "cmd = ['cargo','rustc'" in s), "")
    require(recipe and "'--no-default-features'" in recipe, "Missing Rust release recipe")
    return {**{name: sha((ROOT/name).read_bytes()) for name in INPUTS},
            "build_apple_candidate.py:rustc": sha(recipe.encode())}


def resources():
    entries = []
    for base in ["Console/Resources", *["Packages/" + name + "/Sources" for name in LOCAL]]:
        for path in sorted((ROOT/base).rglob("*")):
            if not path.is_file() or path.name == ".DS_Store" or path.suffix in {".swift", ".strings", ".xcprivacy"}:
                continue
            if path.name == "Contents.json":
                continue
            rel = path.relative_to(ROOT).as_posix()
            risk = ("collection" if "artworks.json" in rel else "provider" if "PassChatGPTMark" in rel
                    else "sound" if path.suffix in {".caf", ".mp3", ".wav"} else "brand")
            entry = dict(path=rel, sha256=sha(path.read_bytes()), review=risk)
            if rel == "Packages/SpyderNativeCollection/Sources/SpyderNativeCollection/Resources/artworks.json":
                entry["distribution_sha256"] = sha((ROOT/"ci/distribution_artworks.json").read_bytes())
            entries.append(entry)
    return entries


def tree_rows(raw):
    result = set()
    for line in raw.splitlines():
        match = re.match(r"^([a-zA-Z0-9_-]+) v(\d+\.\d+\.\d+(?:[-+][\w.+-]+)?)(?: |$)", line)
        require(match, "Unknown Cargo tree format")
        result.add(match.groups())
    require(result, "Empty Cargo graph")
    return result


def selected(target, arguments):
    def run(cmd):
        return subprocess.check_output(cmd, cwd=MODULE, text=True, timeout=180)
    common = ["--locked", "--offline", "--color", "never", *arguments]
    # Build scripts and procedural macros run on the audit host even when
    # target-specific metadata excludes the host packages they depend on.
    host = re.search(r"^host: (\S+)$", run(["rustc", "-vV"]), re.M).group(1)
    packages = {}
    for family in sorted({host, target}):
        obj = json.loads(run(["cargo", "metadata", *common, "--format-version", "1",
                              "--filter-platform", family]))
        packages.update({x["id"]: x for x in obj["packages"]})
    args = ["cargo", "tree", *common, "--target", target, "--prefix", "none", "--format", "{p}"]
    normal = tree_rows(run(args + ["--edges", "normal,no-proc-macro"]))
    complete = tree_rows(run(args + ["--edges", "normal,build"]))
    require(normal <= complete, "Unexpected edge classification")
    catalog = {}
    for item in packages.values():
        key = (item["name"], item["version"])
        if key in complete:
            require(key not in catalog, f"Ambiguous source for {key}")
            catalog[key] = item
    require(set(catalog) == complete, "Graph and metadata differ")
    for key, item in sorted(catalog.items()):
        yield item, "normal" if key in normal else "build-only"


def source_texts(item, external):
    base = Path(item["manifest_path"]).parent
    for path in sorted(base.iterdir()):
        if path.is_file() and LEGAL.match(path.name):
            yield path.name, path.read_bytes().decode()
    if item["source"].startswith("git+"):
        repo = next(p for p in (base, *base.parents) if (p/".git").exists())
        if repo != base and (repo/"LICENSE").is_file():
            yield "repository/LICENSE", (repo/"LICENSE").read_bytes().decode()
    vcs = base/".cargo_vcs_info.json"
    if vcs.is_file():
        rev = json.loads(vcs.read_text())["git"]["sha1"]
        if rev in external["upstream"]:
            ref = external["upstream"][rev]
            yield ref["url"], external["texts"][ref["text"]]
    # Some crates ship the copyright and MIT grant only at the top of
    # source files. Include every distinct such header, never program text.
    if item["name"].startswith("libp2p") or item["name"] in {
            "multistream-select", "rw-stream-sink", "yamux", "uint", "quick-protobuf-codec"}:
        headers = set()
        for source in sorted((base/"src").rglob("*.rs")):
            start = source.read_text().splitlines()[:35]
            comments = []
            for line in start:
                if not line.startswith("//") or line.startswith(("//!", "///")):
                    break
                comments.append(line)
            block = "\n".join(comments)
            if ("Copyright" in block and ("Permission is hereby granted" in block or "Licensed under" in block)
                    and block not in headers):
                yield str(source.relative_to(base)) + " (notice)", block + "\n"
                headers.add(block)
    if item["name"] in {"if-watch", "yamux"}:
        require("Apache-2.0" in item["license"], "Review the available dual-license options")
        yield external["apache"]["url"], external["texts"][external["apache"]["text"]]
    if item["license"] == "MPL-2.0":
        yield external["mpl"]["url"], external["texts"][external["mpl"]["text"]]


def generate():
    import tomllib  # Python 3.11+ only when regenerating
    lock = tomllib.loads((MODULE/"Cargo.lock").read_text())
    pins = {(x["name"], x["version"], x.get("source")): x.get("checksum") for x in lock["package"]}
    external = json.loads((DOCS/"external.json").read_bytes())
    table, texts = {}, {}

    for key, value in external["texts"].items():
        require(sha(value.encode()) == key, "Modified upstream text")
    amalgamation = None

    def add(row, name, body):
        digest = sha(body.encode())
        texts[digest] = body
        row.setdefault("texts", {})[name] = digest

    for audience, (target, args) in TARGETS.items():
        for item, role in selected(target, args):
            n, v, origin = item["name"], item["version"], item["source"]
            key = (n, v, origin)
            require(key in pins, f"Package not in locked sources: {n} {v}")
            if key not in table:
                row = dict(name=n, version=v, source=origin or "workspace", license=item["license"],
                           checksum=pins[key], scopes={}, texts={})
                if n == "libsqlite3-sys":
                    header = Path(item["manifest_path"]).parent/"sqlite3/sqlite3.h"
                    amalgamation = re.search(r'^#define SQLITE_VERSION\s+"([0-9.]+)"', header.read_text(), re.M)[1]
                if origin:
                    for label, body in source_texts(item, external):
                        add(row, label, body)
                table[key] = row
            table[key]["scopes"][audience] = role

    # The SQLite amalgamation is compiled by the bundled FFI dependency.
    sqlite = next(row for row in table.values() if row["name"] == "libsqlite3-sys")
    require(amalgamation, "Recheck the bundled SQLite version")
    extra = [dict(name="SQLite amalgamation", version=amalgamation, license="public domain", scopes=sqlite["scopes"],
                  source="https://www.sqlite.org/copyright.html", texts={})]
    revision = external["swift_revision"]
    library = dict(name="BIP39MnemonicKit", version="2.0.1", license="MIT", scopes={"iOS": "normal"},
                   source="https://github.com/devdasx/bip39-mnemonic-kit/tree/" + revision,
                   manifest_sha256=external["swift_package_sha256"])
    ref = external["upstream"][revision]
    add(library, ref["url"], external["texts"][ref["text"]])
    extra.append(library)
    for name, package in sorted(external["server_reference"].items()):
        row = dict(name=name, version=package["version"], license=package["license"],
                   source="https://pypi.org/project/" + name + "/" + package["version"] + "/",
                   scopes={"Python " + external["python"]: "reference-only"})
        for key, digest in sorted(package["files"].items()):
            add(row, key, external["texts"][digest])
        extra.append(row)

    rust = [row for key, row in sorted(table.items())]
    numbered = {digest: str(i) for i, digest in enumerate(sorted(texts), 1)}
    overview = ["Spyder Messenger | Third-party notices", "",
                "Source and build inventory. Check the exact release artifacts before distribution.",
                "The Linux profile is for relay, mailbox and push. Python versions describe the audit host.",
                "Build-only tools are recorded separately. Numbers identify the license texts below.",
                "Hashes refer to source bytes. Line endings and trailing spaces are normalized for display.",
                "Missing notices are identified explicitly. This file is not a source-code offer.", ""]
    for row in rust + extra:
        if row["source"] == "workspace":
            continue
        scope = ", ".join(f"{s} {r}" for s, r in sorted(row["scopes"].items()))
        numbers = sorted(set(numbered[h] for h in row["texts"].values()), key=int)
        files = ", ".join(numbers) if numbers else "see source" if row["license"] == "public domain" else "MISSING"
        n, v = row["name"], row["version"]
        loc = row["source"] if not row["source"].startswith("registry+") else f"https://crates.io/crates/{n}/{v}"
        overview += [f"{n} {v} | {row['license']} | {scope} | texts {files}", loc]
    for digest in sorted(texts):
        overview += ["", "===== Text " + numbered[digest] + " | SHA-256 " + digest + " =====", texts[digest]]
    manifest = dict(schema=1, host=re.search(r"^host: (\S+)$", subprocess.check_output(["rustc", "-vV"], text=True), re.M).group(1), targets=TARGETS, swift_local=LOCAL, rust=rust, other=extra, texts=numbered)
    notices = "\n".join(x.rstrip(" \t") for x in "\n".join(overview).splitlines()).rstrip("\n") + "\n"
    return {"components.json": packed(manifest), "assets.json": packed(resources()),
            "NOTICES.txt": notices.encode()}


def findings(data):
    rust = [row for row in data["rust"] if row["source"] != "workspace"]
    ids = [(x["name"], x["version"]) for x in rust]
    require(len(ids) == len(set(ids)), "Duplicate package records")
    result = {}
    for name in TARGETS:
        active = [x for x in rust if name in x["scopes"]]
        normal = [x for x in active if x["scopes"][name] == "normal"]
        require(normal and all(x["license"] for x in active), "Unlicensed package or empty graph")
        result[name] = dict(normal=len(normal), build_only=len(active)-len(normal),
                            copyleft=[x["name"] for x in active if re.search(r"GPL|MPL|EPL|CDDL", x["license"])],
                            missing=[x["name"] for x in active if not x["texts"]])
    return result


def hashes(documents):
    return dict(inputs=inputs(), files={name: sha(raw) for name, raw in documents.items()},
                external_sha256=sha((DOCS/"external.json").read_bytes()))


def verify():
    docs = {name: (DOCS/name).read_bytes() for name in REPORTS}
    require(hashes(docs) == json.loads((DOCS/"review.json").read_bytes()), "Inventory or input drift")
    require(docs["assets.json"] == packed(resources()), "Bundle resources changed")
    return findings(json.loads(docs["components.json"]))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    actions = parser.add_mutually_exclusive_group()
    actions.add_argument("--refresh", action="store_true", help="Recompute with pinned Cargo cache after manual review")
    actions.add_argument("--compare", action="store_true", help="Recompute and compare without writing")
    a = parser.parse_args()
    try:
        if a.refresh or a.compare:
            output = generate()
            if a.refresh:
                for name, raw in output.items():
                    (DOCS/name).write_bytes(raw)
                (DOCS/"review.json").write_bytes(packed(hashes(output)))
            else:
                require(all(raw == (DOCS/name).read_bytes() for name, raw in output.items()), "Graph or notices changed")
        print(json.dumps({"inventory": "verified", "distribution_approved": False, "rust": verify()}, indent=2))
    except (ValueError, OSError, LookupError, subprocess.SubprocessError) as error:
        print("License inventory failed:", error, file=sys.stderr)
        return 2
    return 0


if __name__ == "__main__":
    sys.exit(main())
