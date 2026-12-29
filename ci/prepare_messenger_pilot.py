"""Attach reviewed public service locations to a copy of the internal pilot config."""
import argparse
import json
import os
from pathlib import Path
import sys
import tempfile
from app_store_distribution import BUILDER, ROOT, Blocked, decode, digest, read, require, run, services


def prepare(network, operator, output):
    config = decode(read(network, 128 * 1024))
    require(config.get("anchor", {}).get("chain_id") == "spider-names-devnet-1",
            "Expected an internal pilot network")
    require("pilot_services" not in config, "Use the original operator-reviewed configuration")
    config["pilot_services"] = services(read(operator, 16 * 1024))
    raw = json.dumps(config, sort_keys=True, separators=(",", ":"), allow_nan=False).encode("utf-8")
    require(len(raw) <= 128 * 1024, "Configuration exceeds client limit")
    require(not output.is_symlink() and ROOT not in output.resolve().parents,
            "Write pilot inputs outside the repository")
    with tempfile.TemporaryDirectory() as folder:
        staged = Path(folder) / "pilot.json"
        staged.write_bytes(raw)
        run([sys.executable, BUILDER, "--network-preflight", "--network-config", staged])
    with os.fdopen(os.open(output, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600), "wb") as handle:
        handle.write(raw)
    return digest(raw)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--network-config", type=Path, required=True)
    parser.add_argument("--services", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()
    try:
        print("Pilot configuration SHA-256", prepare(args.network_config, args.services, args.output))
    except (Blocked, OSError, ValueError, TypeError, AttributeError, RecursionError):
        parser.error("Pilot input, network preflight or output location invalid. No upload performed.")
