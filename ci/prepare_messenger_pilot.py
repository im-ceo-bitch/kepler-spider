"""Attach reviewed public service locations to a copy of the internal pilot config."""
import argparse
import json
import os
from pathlib import Path
import sys
import tempfile
from app_store_distribution import BUILDER, ROOT, Blocked, decode, digest, read, require, run, services


def prepare(network, operator, output, *, network_sha256=None, services_sha256=None):
    network_bytes = read(network, 128 * 1024)
    operator_bytes = read(operator, 16 * 1024)
    require(network_sha256 is None or network_sha256 == digest(network_bytes), "Network input changed")
    require(services_sha256 is None or services_sha256 == digest(operator_bytes), "Service input changed")
    config = decode(network_bytes)
    require(config.get("anchor", {}).get("chain_id") == "spider-names-devnet-1",
            "Expected an internal pilot network")
    require("pilot_services" not in config, "Use the original operator-reviewed configuration")
    config["pilot_services"] = services(operator_bytes)
    raw = json.dumps(config, sort_keys=True, separators=(",", ":"), allow_nan=False).encode("utf-8")
    require(len(raw) <= 128 * 1024, "Configuration exceeds client limit")
    if "pilot_topology" in config:
        from spyder_testflight07 import guard_bundle
        guard_bundle(raw)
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
    parser.add_argument("--network-sha256", help="Independently reviewed input network digest")
    parser.add_argument("--services-sha256", help="Independently reviewed service file digest")
    args = parser.parse_args()
    try:
        print("Pilot configuration SHA-256", prepare(args.network_config, args.services, args.output,
              network_sha256=args.network_sha256, services_sha256=args.services_sha256))
    except (Blocked, OSError, ValueError, TypeError, AttributeError, RecursionError):
        parser.error("Pilot input, network preflight or output location invalid. No upload performed.")
