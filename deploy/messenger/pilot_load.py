"""Opt-in loopback service load with a cold restart between two equal phases.

No live URL, credential, state path or push transport is accepted. Each relay
operation opens a new circuit. A mailbox operation stores, verifies and removes
one canary. Neither operation measures real encrypted chat delivery on a phone.
"""
import argparse
import concurrent.futures
import contextlib
import http.client
import json
import os
from pathlib import Path
import sqlite3
import subprocess
import sys
import tempfile
import threading
import time

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import pilot
from identity_gateway import LOCAL, DEVICES, OPERATIONS, SNAPSHOT
from pilot_smoke import expect, ports, stop, wait

# 2 reservations per round plus a single warm-up round, below the relay's
# default 60 reservations/circuits per source IP even on a fast local machine.
MAX_ROUNDS = 24
LANES = ("relay_tcp", "relay_quic", "mailbox", "mailbox", "directory", "directory", "snapshot")
METRICS = sorted(set(LANES))
CLOCK = time.monotonic_ns


def stats(samples):
    """Nearest ranks over successful calls. Never convert failures to zero."""
    values = sorted(ns for ns in samples if ns is not None)
    failed = len(samples) - len(values)

    def percentile(percent):
        rank = (percent * len(values) + 99) // 100
        return round(values[rank - 1] / 1e6, 3) if values else None

    return dict(attempts=len(samples), passed=len(values), failed=failed,
                p50_ms=percentile(50), p95_ms=percentile(95), max_ms=percentile(100))


def summarize(samples):
    return {name: stats([ns for key, ns in samples if key == name]) for name in METRICS}


def request(port, path, *, body=None, status=200):
    con = http.client.HTTPConnection(LOCAL, port, timeout=10)
    try:
        encoded = json.dumps(body).encode() if body is not None else None
        con.request("POST" if encoded else "GET", path, encoded, {"Content-Type": "application/json"})
        response = con.getresponse()
        expect(response.status == status and 0 < (response.length or 0) <= 1024 * 1024,
               "unexpected HTTP response")
        return json.loads(response.read())
    finally:
        con.close()


def enroll(bins, public, port):
    height = pilot.verified_height(port)
    f = json.loads(pilot.run(bins / "examples/pilot-fixture", public, str(height)))
    for op in ("register", "pair", "claim"):
        receipt = request(port, OPERATIONS, body=f[op], status=202)
        expect(receipt["status"] == "queued_locally_not_finalized", "unexpected receipt")
        baseline = pilot.verified_height(port)
        wait(lambda: pilot.verified_height(port) > baseline, "identity confirmation")
    expected = dict(signed=f["signed"], addresses=[], version=1)
    response = request(port, DEVICES, body=f["signed"], status=202)
    expect(response == {"ok": True}, "device publication")
    return f["name"], f["identity"], expected


def bind_boxes(bins, mail, monitor, peer):
    # The first registration belongs to this disposable installation. Add a
    # second private registration while the real mailbox service is offline.
    files = (monitor / "probe.json", monitor / "second.json")
    registration = mail / "second-registration.json"
    pilot.run(bins / "spyder-probe", "init", files[1], registration, peer)
    pilot.run(bins / "spyder-mailbox", "register-local", mail / "mailbox.sqlite",
              mail / "admission.hex", registration)
    return files


def mailbox_state(db):
    # Read the aggregate and durable packet identifiers, never the payload.
    with contextlib.closing(sqlite3.connect(db.as_uri() + "?mode=ro", uri=True, timeout=2)) as conn:
        conn.execute("BEGIN")
        leases = set(conn.execute("SELECT id, writer, lease FROM mailboxes"))
        deleted = set(conn.execute("SELECT mailbox,id FROM packets WHERE body IS NULL"))
        live, = conn.execute("SELECT COUNT(*) FROM packets WHERE body IS NOT NULL").fetchone()
        expect(live == 0, "unexpected mailbox residue")
        return leases, deleted


def audit_boxes(original, db, per_box, previous):
    leases, deleted = mailbox_state(db)
    expect(len(leases) == 2 and leases == original, "mailbox registration changed")
    expect(previous <= deleted and len(deleted) == 2 * per_box, "lost or extra tombstone")
    for mailbox, _, _ in leases:
        expect(sum(box == mailbox for box, _ in deleted) == per_box, "cross-mailbox count mismatch")
    return deleted


def peak_kib(child):
    # Linux kernel high watermark for this persistent process only. Do not sum
    # these values or count them as an estimate of total VPS memory.
    try:
        for line in Path(f"/proc/{child.pid}/status").read_text().splitlines():
            if line.startswith("VmHWM:"):
                return int(line.split()[1])
    except (ValueError, OSError):
        pass
    return None


def state_bytes(root):
    # Temporary journal files may be renamed during a heartbeat.
    total = 0
    for path in root.rglob("*"):
        with contextlib.suppress(FileNotFoundError):
            if path.is_file():
                total += path.stat().st_size
    return total


def sample(pool, actions):
    # The barrier keeps both clients and both independent mailboxes active
    # in the same wave. A second wave cannot race the same lease or probe file.
    gate = threading.Barrier(len(actions), timeout=8)

    def timed(action):
        gate.wait()
        started = CLOCK()
        try:
            action()
        except (OSError, ValueError, KeyError, TypeError, RuntimeError, subprocess.SubprocessError,
                http.client.HTTPException):
            return None
        return CLOCK() - started

    futures = [pool.submit(timed, action) for action in actions]
    return list(zip(LANES, (f.result(timeout=25) for f in futures), strict=True))


def execute(bins, root, rounds, report):
    expect(1 <= rounds <= MAX_ROUNDS, "invalid rounds")
    rpc, tx, port, relay_port, mail_port = reserved = ports()
    pilot.provision(root, bins, "pilot.invalid", LOCAL, local_ports=reserved)
    chain, gateway, relay, mail, monitor = (root / ("spyder-" + name) for name in pilot.SERVICES)
    pins = json.loads((monitor / "check.json").read_bytes())
    rid, mid = pins["relay"], pins["mailbox"]
    tcp = f"/ip4/{LOCAL}/tcp/{relay_port}"
    quic = f"/ip4/{LOCAL}/udp/{relay_port}/quic-v1"
    mailbox = f"/ip4/{LOCAL}/tcp/{mail_port}"
    db = mail / "mailbox.sqlite"
    boxes = bind_boxes(bins, mail, monitor, mid)
    original, deleted = mailbox_state(db)
    expect(len(original) == 2 and not deleted, "expected empty isolated mailboxes")
    public = chain / "public.json"
    pinned = public.read_bytes()
    config = {
        "validator": [bins / "spider-validator", chain / "validator.json"],
        "gateway": [sys.executable, "-I", "-B", HERE / "identity_gateway.py",
                    "--binary", bins / "spyder-directory", "--port", str(port),
                    "--read-port", str(rpc), "--submit-port", str(tx),
                    "--database", gateway / "directory.sqlite", "--public", gateway / "public.json"],
        "relay": [bins / "spyder-relay", relay / "key.protobuf", tcp, tcp + "/p2p/" + rid, quic],
        "mailbox": [bins / "spyder-mailbox", db, mail / "key.protobuf", mail / "admission.hex", mailbox],
    }

    def probe(service, address, *args):
        result = json.loads(pilot.run(bins / "spyder-probe", service, address, *args))
        expect(result["ok"] is True and result["service"] == service, "probe failed")

    def directory():
        expect(request(port, DEVICES + "/" + identity) == published, "signed record mismatch")

    def snapshot():
        value = request(port, SNAPSHOT)
        registry = json.loads(value["snapshot"])
        expect(value["proof_required"] is True and value["height"] >= floor
               and registry["height"] == value["height"]
               and registry["names"][name]["identity_id"] == identity, "inconsistent snapshot")

    actions = (
        lambda: probe("relay", tcp + "/p2p/" + rid),
        lambda: probe("relay", quic + "/p2p/" + rid),
        lambda: probe("mailbox", mailbox + "/p2p/" + mid, boxes[0]),
        lambda: probe("mailbox", mailbox + "/p2p/" + mid, boxes[1]),
        directory, directory, snapshot,
    )

    samples = []
    floor = 0
    report["phases"] = {}
    deadline = time.monotonic() + 180
    with concurrent.futures.ThreadPoolExecutor(max_workers=len(actions)) as pool:
        for index, phase in enumerate(("initial", "restarted")):
            report["step"] = "start_" + phase
            with contextlib.ExitStack() as stack:
                children = {}
                started = CLOCK()
                for service, command in config.items():
                    child = subprocess.Popen(command, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                                             stderr=subprocess.DEVNULL,
                                             env=dict(os.environ, TOKIO_WORKER_THREADS="2"))
                    stack.callback(stop, child)
                    children[service] = child
                wait(lambda: pilot.verified_height(port) > floor, "verified chain progression", seconds=25)
                expect(public.read_bytes() == pinned, "validator pin changed")
                if index == 0:
                    report["step"] = "enroll"
                    name, identity, published = enroll(bins, public, port)
                else:
                    # No re-registration or publication after the crash.
                    audit_boxes(original, db, rounds + 1, deleted)

                floor = pilot.verified_height(port)
                report["step"] = "warmup_" + phase
                expect(all(ns is not None for _, ns in sample(pool, actions)), "warm-up failed")
                if index:
                    report["restart_to_verified_wave_ms"] = round((CLOCK() - started) / 1e6, 3)
                report["step"] = "measure_" + phase
                phase_samples = []
                started = CLOCK()
                for _ in range(rounds):
                    expect(time.monotonic() < deadline, "time budget exhausted")
                    phase_samples.extend(sample(pool, actions))
                elapsed = (CLOCK() - started) / 1e9
                samples.extend(phase_samples)
                report["phases"][phase] = dict(
                    seconds=round(elapsed, 3), services=summarize(phase_samples),
                    daemon_peak_rss_kib={key: peak_kib(child) for key, child in children.items()},
                    state_file_bytes=state_bytes(root))
                report["services"] = summarize(samples)
                expect(all(ns is not None for _, ns in phase_samples), "transaction failure")
                report["step"] = "audit_" + phase
                expect(all(child.poll() is None for child in children.values()), "unexpected process exit")
                deleted = audit_boxes(original, db, (index + 1) * (rounds + 1), deleted)
                floor = pilot.verified_height(port)
                if index == 0:
                    report["step"] = "outage"
                    for key in ("validator", "mailbox", "relay"):
                        children[key].kill()
                        children[key].wait(timeout=5)
                    request(port, DEVICES + "/" + identity, status=503)
                    request(port, SNAPSHOT, status=503)
                    children["gateway"].kill()
                    children["gateway"].wait(timeout=5)
                    report["gateway_refused_stale_data"] = True

    report.update(ok=True, step="complete", durable_mailbox_tombstones_including_warmup=len(deleted),
                  continuity_verified=True)


def main():
    os.umask(0o077)
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bin-dir", type=Path, required=True)
    parser.add_argument("--rounds", type=int, default=20, choices=range(1, MAX_ROUNDS + 1),
                        help="measured waves per phase")
    args = parser.parse_args()
    report = dict(schema="spyder-pilot-load-v1", scope="loopback", production_ready=False,
                  ok=False, step="setup", rounds_per_phase=args.rounds, concurrent_operations=len(LANES),
                  warmup_waves_per_phase=1, percentile="nearest-rank-successes",
                  timing="monotonic elapsed per transaction incl. probe startup, circuit and checks where applicable")
    try:
        with tempfile.TemporaryDirectory(prefix="spyder-pilot-load-") as tmp:
            execute(args.bin_dir.resolve(), Path(tmp).resolve() / "private", args.rounds, report)
    except (OSError, ValueError, RuntimeError, KeyError, TypeError, subprocess.SubprocessError,
            sqlite3.Error, http.client.HTTPException):
        # Recorded stage is sufficient for reruns. Keep private fixture content
        # and paths, commands, HTTP bodies and host details out of the report.
        report.update(ok=False)
    print(json.dumps(report, sort_keys=True, allow_nan=False))
    return 0 if report["ok"] else 1


if __name__ == "__main__":
    sys.exit(main())
