"""Disposable, loopback-only pilot exercise. No existing state, DNS or APNs."""
import argparse
import base64
import contextlib
import http.client
import json
import os
from pathlib import Path
import socket
import subprocess
import sys
import tempfile
import time

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
sys.path.insert(0, str(HERE))
import pilot
from identity_gateway import LOCAL, SNAPSHOT, DEVICES, OPERATIONS


def expect(value, message):
    if not value:
        raise RuntimeError(message)


def ports():
    with contextlib.ExitStack() as stack:
        numbers = []
        for _ in range(5):
            tcp = stack.enter_context(socket.socket())
            tcp.bind((LOCAL, 0))
            numbers.append(tcp.getsockname()[1])
        udp = stack.enter_context(socket.socket(type=socket.SOCK_DGRAM))
        udp.bind((LOCAL, numbers[3]))
        return numbers


def stop(proc):
    if proc.poll() is None:
        proc.terminate()
        try:
            proc.wait(timeout=3)
        except subprocess.TimeoutExpired:
            proc.kill()
            proc.wait()


def wait(test, description, seconds=15):
    end = time.monotonic() + seconds
    while time.monotonic() < end:
        try:
            if value := test():
                return value
        except (OSError, ValueError, http.client.HTTPException):
            pass
        time.sleep(0.12)
    raise RuntimeError("timed out waiting for " + description)


def swift_check(network):
    module = ROOT / "modules/spyder-communication"
    subprocess.run([sys.executable, "-B", module / "tools/build_apple_candidate.py",
                    "--network-preflight", "--network-config", network], check=True)
    binary = network.parent / "check-policy"
    subprocess.run(["swiftc", "-swift-version", "6", "-warnings-as-errors",
                    ROOT / "modules/spyder-light-node/apple/SpyderCheckpointPolicy.swift",
                    module / "apple/SpyderMessengerNetworkConfig.swift",
                    module / "tools/NetworkPreflight.swift", "-o", binary], check=True)
    with network.with_name("test.json").open("w+") as out:
        original = json.loads(network.read_bytes())
        for changed in (dict(pilot_topology=None), dict(pilot_topology="unknown"),
                        dict(max_age_ms=300001), dict(max_future_ms=30001),
                        dict(directory_origins=["https://other.invalid"]),
                        dict(identity_submit_origin=None), dict(minimum_height=1),
                        dict(validators=dict(original["validators"],
                                             members=original["validators"]["members"] * 2))):
            out.seek(0)
            out.truncate()
            json.dump(dict(original, **changed), out)
            out.flush()
            rejection = subprocess.run([binary, out.name], capture_output=True)
            expect(rejection.returncode == 1 and b"BLOCKED" in rejection.stderr, "Swift policy bypass")
    print("PASS Swift positive and eight negative profile checks")


def exercise(root, bins, check_swift):
    rpc, tx, port, relay_port, mail_port = assigned = ports()
    authority = base64.b64encode(os.urandom(32)).decode()
    for bogus in ("", "private", base64.b64encode(bytes(32)).decode()):
        try:
            pilot.provision(root, bins, "pilot.invalid", LOCAL, local_ports=assigned, authority=bogus)
        except ValueError:
            expect(not root.exists(), "invalid authority created pilot state")
        else:
            raise RuntimeError("invalid authority accepted")
    pilot.provision(root, bins, "pilot.invalid", LOCAL, local_ports=assigned, authority=authority)
    chain, gateway, relay, mail, monitor = (root / ("spyder-" + name) for name in pilot.SERVICES)
    network = root / "etc/SpyderMessengerNetwork.json"
    network_data = json.loads(network.read_bytes())
    expect(network_data.get("mailbox_authority") == authority, "lost mailbox authority")
    for path in root.rglob("*"):
        expect(not path.is_symlink() and path.stat().st_mode & 0o077 == 0, "private permissions")
    for private in (relay / "key.protobuf", mail / "admission.hex", chain / "validator.key"):
        expect(private.read_bytes() not in network.read_bytes(), "private bytes in app configuration")
    try:
        pilot.provision(root, bins, "pilot.invalid", LOCAL, local_ports=assigned)
    except FileExistsError:
        pass
    else:
        raise RuntimeError("existing state reused")
    if check_swift:
        swift_check(network)

    def call(path, obj=None, code=200, headers=None):
        con = http.client.HTTPConnection(LOCAL, port, timeout=10)
        try:
            body = obj if isinstance(obj, bytes) else json.dumps(obj).encode() if obj is not None else None
            con.request("POST" if body is not None else "GET", path, body,
                        headers if headers is not None else {"Content-Type": "application/json"})
            response = con.getresponse()
            data = response.read()
            expect(response.status == code and response.getheader("Cache-Control") == "no-store",
                   f"expected {code}, got {response.status} for {path.split('/')[2]}")
            return json.loads(data)
        finally:
            con.close()

    with contextlib.ExitStack() as stack:
        def start(*args):
            child = subprocess.Popen(args, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                                     stderr=subprocess.DEVNULL, env=dict(os.environ, TOKIO_WORKER_THREADS="2"))
            stack.callback(stop, child)
            return child

        def validator():
            return start(bins / "spider-validator", chain / "validator.json")

        def adapter():
            return start(sys.executable, "-I", "-B", HERE / "identity_gateway.py",
                         "--binary", bins / "spyder-directory", "--port", str(port),
                         "--read-port", str(rpc), "--submit-port", str(tx),
                         "--database", gateway / "directory.sqlite", "--public", gateway / "public.json")

        node, http_server = validator(), adapter()
        relay_proc = start(bins / "spyder-relay", relay / "key.protobuf",
                           f"/ip4/{LOCAL}/tcp/{relay_port}", network_data["relay_addresses"][0],
                           f"/ip4/{LOCAL}/udp/{relay_port}/quic-v1")
        mail_proc = start(bins / "spyder-mailbox", mail / "mailbox.sqlite", mail / "key.protobuf",
                          mail / "admission.hex", f"/ip4/{LOCAL}/tcp/{mail_port}")
        height = wait(lambda: pilot.verified_height(port), "verified height")
        expect(call(SNAPSHOT)["height"] >= height, "unconfirmed snapshot")
        expect(bool(call("/v1/identity/evidence/1")), "missing first proof")
        for bad in ("/v1/status", "/v1/identity/evidence/0", SNAPSHOT + "?key=ignored",
                    DEVICES + "/" + "A" * 64, "/v1/identity/records/" + "a" * 64):
            call(bad, code=404)
        call("/v1/transactions", {}, 404)
        call(DEVICES, b'{"binding":{},"signature":"1","signature":"2"}', 400)
        call(DEVICES, b"x" * 4097, 413)
        call(DEVICES, {}, 415, {})
        call(SNAPSHOT, code=400, headers={"Host": "other.invalid"})
        call(OPERATIONS, {"payload": {}, "signature": ""}, 400)
        print("PASS gateway routing, limits, duplicate fields and invalid operations")
        fixture = json.loads(pilot.run(bins / "examples/pilot-fixture", chain / "public.json", str(height)))
        signed = fixture["signed"]
        lookup = DEVICES + "/" + fixture["identity"]
        call(lookup, code=404)
        call(DEVICES, signed, 422)

        def commit(name):
            receipt = call(OPERATIONS, fixture[name], 202)
            expect(receipt["status"] == "queued_locally_not_finalized", "invalid receipt")
            initial = pilot.verified_height(port)
            wait(lambda: pilot.verified_height(port) > initial, "certified " + name)

        commit("register")
        call(OPERATIONS, fixture["register"], 422)
        commit("pair")
        commit("claim")
        confirmed = json.loads(call(SNAPSHOT)["snapshot"])
        expect(confirmed["names"][fixture["name"]]["identity_id"] == fixture["identity"], "name ownership")
        call(DEVICES, dict(signed, signature="00" * 64), 422)
        for _ in range(2):
            expect(call(DEVICES, signed, 202) == {"ok": True}, "publication")
        published = call(lookup)
        expect(published == dict(signed=signed, addresses=[], version=1), "device changed")
        report = pilot.monitor(monitor, bins, live=False)
        print(json.dumps(report, sort_keys=True))
        expect(report["ok"], "local service probes")
        prior = report["height"]
        node.kill()
        node.wait()
        call(lookup, code=503)
        call(SNAPSHOT, code=503)
        stop(http_server)
        node, http_server = validator(), adapter()
        wait(lambda: pilot.verified_height(port) >= prior, "recovered height")
        expect(call(lookup) == published, "directory persistence")
        commit("revoke")
        call(lookup, code=404)
        call(DEVICES, signed, 422)
        print("PASS registration, pairing, name ownership, duplicate publication, outage, recovery and revocation")
        expect(all(proc.poll() is None for proc in (node, http_server, mail_proc, relay_proc)), "node failure")
        stop(mail_proc)
        degraded = pilot.monitor(monitor, bins, live=False)
        expect(not degraded["ok"] and not degraded["checks"]["mailbox"]
               and degraded["checks"]["identity"] and degraded["checks"]["relay_tcp"]
               and degraded["checks"]["relay_quic"], "mailbox outage not isolated")
        print("PASS pinned relay TCP + QUIC, mailbox round trip and isolated loss of mailbox")


if __name__ == "__main__":
    os.umask(0o077)
    parser = argparse.ArgumentParser()
    parser.add_argument("--bin-dir", type=Path, required=True)
    parser.add_argument("--swift", action="store_true")
    options = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="spyder-pilot-") as directory:
        exercise(Path(directory).resolve() / "fresh", options.bin_dir.resolve(), options.swift)
