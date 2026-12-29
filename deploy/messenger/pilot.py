"""Provision fresh isolated pilot state, or run pinned local service probes."""
import argparse
import base64
import fcntl
import hashlib
import http.client
import ipaddress
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import time

LOCAL = "127.0.0.1"
SERVICES = ("chain", "gateway", "relay", "mailbox", "monitor")
BINS = Path("/usr/local/bin")
MONITOR = Path("/var/lib/spyder-monitor")
PORTS = (7820, 7821, 7822, 7830, 7831)


def require(condition):
    if not condition:
        raise ValueError("invalid pilot setup")


def hostname(host):
    labels = host.split(".")
    require(2 <= len(labels) and len(host) <= 253 and labels[-1].isalpha())
    require(all(re.fullmatch(r"[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?", part) for part in labels))
    require(labels[-1] not in ("test", "invalid", "local", "example", "localhost")
            and all(host != h and not host.endswith("." + h)
                    for h in ("workers.dev", "example.com", "example.org", "example.net")))
    return host


def write(path, data):
    if not isinstance(data, str):
        data = json.dumps(data, sort_keys=True, indent=2) + "\n"
    with path.open("x", encoding="utf-8") as f:
        os.fchmod(f.fileno(), 0o600)
        f.write(data)
        f.flush()
        os.fsync(f.fileno())


def run(*args, timeout=20):
    output = subprocess.run(args, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                            stderr=subprocess.DEVNULL, timeout=timeout, check=True)
    return output.stdout.decode("utf-8").strip()


def peer(service, output):
    parts = output.split()
    require(len(parts) == 3 and parts[:2] == [service, "peer"]
            and re.fullmatch("[1-9A-HJ-NP-Za-km-z]{32,128}", parts[2]))
    return parts[2]


def provision(root, bins, host, address, push=None, environment=None, *, authority=None, local_ports=None):
    require(root.is_absolute() and root == root.resolve() and not root.is_symlink())
    require(bins.is_absolute() and (push is None) == (environment is None))
    if authority is not None:
        key = base64.b64decode(authority, validate=True)
        require(len(key) == 32 and any(key) and base64.b64encode(key).decode() == authority)
    if local_ports is None:
        hostname(host)
        ip = ipaddress.IPv4Address(address)
        require(ip.is_global and not ip.is_multicast and not ip.is_reserved)
        if push:
            require(hostname(push) != host and environment in ("sandbox", "production"))
        listen = "0.0.0.0"
    else:
        # Only the in-process integration test may choose this profile.
        require(host == "pilot.invalid" and address == LOCAL and not push)
        listen = LOCAL
    rpc, tx, gateway, relay_port, mail_port = local_ports or PORTS
    require(len({rpc, tx, gateway, relay_port, mail_port}) == 5)
    root.mkdir(mode=0o700)
    chain, gw, relay, mail, monitor = (root / ("spyder-" + name) for name in SERVICES)
    etc = root / "etc"
    for directory in (gw, relay, mail, monitor, etc):
        directory.mkdir(mode=0o700)
    public = json.loads(run(bins / "spider-validator", "init-pilot", chain, str(rpc), str(tx),
                            "1000" if local_ports else "60000"))
    require(set(public) == {"anchor", "validators"}
            and public == json.loads((chain / "public.json").read_bytes())
            and public["anchor"]["chain_id"] == "spider-names-devnet-1"
            and len(public["validators"]["members"]) == 1)
    write(gw / "public.json", public)
    rid = peer("relay", run(bins / "spyder-relay", "init", relay / "key.protobuf"))
    mid = peer("mailbox", run(bins / "spyder-mailbox", "init", mail / "key.protobuf", mail / "admission.hex"))
    require(rid != mid)
    registration = mail / "monitor-registration.json"
    run(bins / "spyder-probe", "init", monitor / "probe.json", registration, mid)
    run(bins / "spyder-mailbox", "register-local", mail / "mailbox.sqlite", mail / "admission.hex", registration)
    tcp = f"/ip4/{listen}/tcp/{relay_port}"
    quic = f"/ip4/{listen}/udp/{relay_port}/quic-v1"
    external = f"/ip4/{address}/tcp/{relay_port}/p2p/{rid}"
    mail_addr = f"/ip4/{listen}/tcp/{mail_port}"
    write(etc / "relay.env", f"LISTEN_TCP={tcp}\nPUBLIC_TCP={external}\nLISTEN_QUIC={quic}\n")
    write(etc / "mailbox.env", f"LISTEN_ADDRESS={mail_addr}\n")
    write(monitor / "check.json", dict(relay=rid, mailbox=mid, relay_port=relay_port,
                                      mail_port=mail_port, gateway=gateway, push=bool(push)))
    origin = "https://" + host
    config = dict(**public, version=1, pilot_topology="single-vps-v1",
                  proof_origins=[origin], directory_origins=[origin], identity_submit_origin=origin,
                  listen_addresses=["/ip4/0.0.0.0/tcp/0", "/ip4/0.0.0.0/udp/0/quic-v1"],
                  relay_addresses=[external], minimum_height=0, max_age_ms=300000, max_future_ms=30000)
    if push:
        config.update(push_origin="https://" + push, push_environment=environment)
    if authority is not None:
        require(key.hex() != public["validators"]["members"][0]["public_key"])
        config["mailbox_authority"] = authority
    network = etc / "SpyderMessengerNetwork.json"
    write(network, config)
    write(etc / "mailbox-pool.json", [dict(relay=mid, address=f"/ip4/{address}/tcp/{mail_port}/p2p/{mid}",
                                         failure_domain="pilot-01")])
    if not local_ports:
        template = Path(__file__).with_name("pilot.nginx.conf.in").read_text()
        require("@HOST@" in template)
        write(etc / "gateway.conf", template.replace("@HOST@", host))
    return {"network_sha256": hashlib.sha256(network.read_bytes()).hexdigest(),
            "production_ready": False, "online_verified": False}


def verified_height(port):
    conn = http.client.HTTPConnection(LOCAL, port, timeout=12)
    try:
        conn.request("GET", "/health/ready")
        response = conn.getresponse()
        require(response.status == 200 and response.length and response.length <= 1024)
        value = json.loads(response.read())
        require(value["ok"] is True and type(value["height"]) is int and value["height"] > 0)
        return value["height"]
    finally:
        conn.close()


PROBE_ERRORS = frozenset("""
    timeout randomness transport invalid_address missing_peer relay_pin relay_closed
    relay_connection relay_listener relay_frame relay_reply direct_bypass relay_ack
    relay_delivery mailbox_frame mailbox_unavailable mailbox_rejected mailbox_store
    mailbox_fetch mailbox_delete invalid_capability invalid_probe invalid_journal
    journal_cleanup unexpected_packet private_directory private_file probe_in_use
    create_private_file write_private_file
""".split())


def probe_failure(output, service):
    # Do not persist command lines, pins, mailbox paths or arbitrary stdout.
    if not isinstance(output, bytes) or not 0 < len(output) <= 1024:
        return "probe_failed"
    try:
        result = json.loads(output)
        if (type(result) is dict and result.get("service") == service and result.get("ok") is False
                and result.get("error") in PROBE_ERRORS):
            return result["error"]
    except (ValueError, TypeError, RecursionError):
        pass
    return "probe_failed"


def monitor(state, bins, *, live=True):
    with (state / "check.lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        config = json.loads((state / "check.json").read_bytes())
        port = config["relay_port"]
        rid, mid = config["relay"], config["mailbox"]
        tcp = f"/ip4/{LOCAL}/tcp/{port}/p2p/{rid}"
        quic = f"/ip4/{LOCAL}/udp/{port}/quic-v1/p2p/{rid}"
        mailbox = f"/ip4/{LOCAL}/tcp/{config['mail_port']}/p2p/{mid}"
        status = {"production_ready": False, "scope": "loopback", "push": "unconfigured",
                  "time": int(time.time()), "checks": {}}
        checks = status["checks"]
        checks["free_disk"] = shutil.disk_usage(state).free >= (256 << 20)
        watermark = state / "height"
        try:
            height = verified_height(config["gateway"])
            previous = int(watermark.read_text()) if watermark.exists() else 0
            status["height"] = height
            checks["identity"] = height > previous
            if height > previous:
                atomic(state, "height", str(height))
        except (OSError, ValueError, KeyError, TypeError, http.client.HTTPException):
            checks["identity"] = False
        for name, args in (("relay_tcp", ["relay", tcp]), ("relay_quic", ["relay", quic]),
                           ("mailbox", ["mailbox", mailbox, state / "probe.json"])):
            checks[name] = False
            try:
                data = json.loads(run(bins / "spyder-probe", *args))
                require(type(data) is dict and set(data) == {"ok", "service", "elapsed_ms"}
                        and data["ok"] is True and data["service"] == args[0]
                        and type(data["elapsed_ms"]) is int and 0 <= data["elapsed_ms"] <= 20_000)
                status[name + "_ms"] = data["elapsed_ms"]
                checks[name] = True
            except subprocess.CalledProcessError as error:
                status[name + "_error"] = probe_failure(error.output, args[0])
            except subprocess.TimeoutExpired:
                status[name + "_error"] = "timeout"
            except (OSError, ValueError, subprocess.SubprocessError, TypeError, RecursionError):
                status[name + "_error"] = "probe_invalid"
        if live and config["push"]:
            # Only process liveness, not evidence of delivery to a phone.
            units = ("spyder-subscriptions", "spyder-push", "spyder-cases")
            checks["push_processes"] = all(subprocess.run(
                ["/usr/bin/systemctl", "is-active", "--quiet", name + ".service"],
                timeout=3, capture_output=True).returncode == 0 for name in units)
            status["push"] = "processes_only" if checks["push_processes"] else "inactive"
        status["ok"] = all(checks.values())
        atomic(state, "status.json", status)
        return status


def atomic(directory, name, data):
    temp = directory / (name + "." + os.urandom(8).hex())
    write(temp, data)
    os.replace(temp, directory / name)


def main():
    os.umask(0o077)
    parser = argparse.ArgumentParser()
    commands = parser.add_subparsers(dest="command", required=True)
    init = commands.add_parser("init")
    init.add_argument("directory", type=Path)
    init.add_argument("--bin-dir", default=BINS, type=Path)
    init.add_argument("--host", required=True)
    init.add_argument("--address", required=True)
    init.add_argument("--mailbox-authority", help="independently verified public Ed25519 key in Base64")
    init.add_argument("--push-host")
    init.add_argument("--push-environment", choices=("sandbox", "production"))
    commands.add_parser("check")
    opts = parser.parse_args()
    if opts.command == "init":
        result = provision(opts.directory, opts.bin_dir, opts.host, opts.address,
                           opts.push_host, opts.push_environment, authority=opts.mailbox_authority)
    else:
        result = monitor(MONITOR, BINS)
    print(json.dumps(result, sort_keys=True))
    return 0 if result.get("ok", True) else 1


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (OSError, ValueError, KeyError, TypeError, subprocess.SubprocessError):
        sys.exit("Pilot command failed. Check paths, settings and private state. Never reinitialize an existing node.")
