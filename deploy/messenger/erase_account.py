#!/usr/bin/env python3
"""Private deletion coordinator. Never accepts a bare owner ID, a web hook or a shell command."""
import argparse
import concurrent.futures
from http.client import HTTPConnection
from http.server import BaseHTTPRequestHandler
import importlib.util
import os
from pathlib import Path
import re
import secrets
import socket
import socketserver
import stat
import time
from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PublicKey


def sibling(name):
    spec = importlib.util.spec_from_file_location(name, Path(__file__).with_name(name + ".py"))
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


cases = sibling("cases")
require = cases.require
parse = cases.gateway.object_only
encode = cases.encoded
digest = cases.digest
BASE = Path("/var/lib/spyder-push")
WORKER, POLICY = BASE / "worker.json", BASE / "policy.json"
SOCKET = Path("/run/spyder-erasure/execute.sock")
EXTERNAL = {"account", "sessions", "directory", "content", "processors", "backups"}
DOMAIN = b"spyder.erasure.receipt.v1\0"


def configuration(path):
    data = parse(cases.read(path, 16384))
    require(set(data) == {"version", "origin", "systems"} and type(data["version"]) is int and
            data["version"] == 1 and cases.valid_origin(data["origin"]))
    systems = data["systems"]
    require(isinstance(systems, list) and 1 <= len(systems) <= 16)
    covered, paths = set(), set()
    for item in systems:
        require(isinstance(item, dict) and set(item) == {"socket", "key", "scopes"})
        dest = item["socket"]
        require(isinstance(dest, str) and len(dest) < 100 and dest != str(SOCKET) and
                re.fullmatch(r"/run/[a-z][a-z0-9_-]{0,47}/[a-z0-9_-]+\.sock", dest) and dest not in paths)
        paths.add(dest)
        require(cases.valid_hex(item["key"]))
        Ed25519PublicKey.from_public_bytes(bytes.fromhex(item["key"]))
        scopes = item["scopes"]
        require(isinstance(scopes, list) and scopes and len(scopes) == len(set(scopes)) and set(scopes) <= EXTERNAL)
        covered.update(scopes)
    require(EXTERNAL == covered)
    return data


class LocalHTTP(HTTPConnection):
    def __init__(self, dest):
        super().__init__("localhost", timeout=4)
        self.dest = Path(dest)

    def connect(self):
        p = self.dest
        require(p.resolve(strict=True) == p and stat.S_ISSOCK(p.lstat().st_mode)
                and not p.parent.lstat().st_mode & 0o022 and not p.lstat().st_mode & 0o007)
        self.sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        self.sock.settimeout(self.timeout)
        self.sock.connect(str(p))


def rpc(dest, body):
    client = LocalHTTP(dest)
    try:
        client.request("POST", "/v1/account-erasure", body, {"Content-Type": "application/json"})
        response = client.getresponse()
        require(response.status == 200 and response.getheader("Content-Type") == "application/json"
                and not response.getheader("Transfer-Encoding") and 0 < int(response.getheader("Content-Length")) <= 8192)
        return parse(response.read())
    finally:
        client.close()


def remote(system, origin, packet=None):
    # Readiness and erasure have different challenges. A previous assertion
    # cannot be presented as the result of a fresh request.
    body = dict(version=1, operation="erase" if packet else "ready", origin=origin,
                nonce=secrets.token_hex(32), scopes=sorted(system["scopes"]))
    if packet:
        body["case"] = packet
    raw = encode(body)
    answer = rpc(system["socket"], raw)
    require(set(answer) == {"body", "signature"} and cases.valid_hex(answer["signature"], 128))
    data = answer["body"]
    require(isinstance(data, dict) and set(data) == {"request_sha256", "result", "scopes", "evidence_sha256"}
            and data["request_sha256"] == digest(raw) and data["scopes"] == body["scopes"]
            and data["result"] == ("deleted" if packet else "ready") and cases.valid_hex(data["evidence_sha256"]))
    Ed25519PublicKey.from_public_bytes(bytes.fromhex(system["key"])).verify(
        bytes.fromhex(answer["signature"]), DOMAIN + encode(data))
    return {scope: digest(encode(answer)) for scope in body["scopes"]}


def parallel(calls):
    # Never skip a failed replica and never infer success from a timeout.
    with concurrent.futures.ThreadPoolExecutor(max_workers=len(calls)) as pool:
        futures = [pool.submit(fn, *args) for fn, *args in calls]
        return [f.result() for f in futures]


def validate_environment(config):
    require(parse(cases.read(POLICY))["origin"] == config["origin"])
    return sibling("remove_push"), sibling("erase_mailbox")


def ready(config):
    push, mail = validate_environment(config)
    checks = [(push.check_ready, WORKER, POLICY), (mail.check_ready, WORKER, POLICY)]
    checks.extend((remote, s, config["origin"]) for s in config["systems"])
    results = parallel(checks)
    require(results[0] is True and results[1] is True and all(results[2:]))


def execute(config, payload):
    require(set(payload) == {"version", "ref", "request"} and type(payload["version"]) is int
            and payload["version"] == 1 and cases.valid_hex(payload["ref"], 32))
    ref, request = payload["ref"], payload["request"]
    cases.verify_request(request)
    require(request["action"] == "delete" and request["origin"] == config["origin"]
            and abs(int(time.time()) - int(request["time"])) <= 300)
    push, mail = validate_environment(config)
    packet = dict(ref=ref, request=request)
    # The account provider must revoke access and prevent recreation before
    # the content replicas are erased. Retries use the original reference.
    def group(first):
        return parallel([(remote, item, config["origin"], packet) for item in config["systems"]
                         if ("account" in item["scopes"]) == first]) if any(
                             ("account" in item["scopes"]) == first for item in config["systems"]) else []
    first = group(True)
    # Serialize the local removals so that delivery state cannot race the
    # mailbox delete. Stop if any required receipt is absent or unexpected.
    receipts = []
    for scope, service in [("push", push), ("mailboxes", mail)]:
        row = service.erase_immediate(packet, WORKER, POLICY)
        require(set(row) == {"ref", "decision", "scope", "evidence"} and row["scope"] == scope and
                row["ref"] == ref and row["decision"] == "deleted" and isinstance(row["evidence"], str)
                and 0 < len(row["evidence"]) <= 256)
        receipts.append(row)
    proofs = first + group(False)
    for scope in sorted(EXTERNAL):
        evidence = sorted(proof[scope] for proof in proofs if scope in proof)
        require(evidence)
        receipts.append(dict(ref=ref, scope=scope, decision="deleted", evidence=digest(encode(evidence))))
    return dict(version=1, ref=ref, receipts=receipts)


class Endpoint(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def setup(self):
        self.request.settimeout(5)
        super().setup()

    def process(self, deleting):
        try:
            require(self.path == ("/v1/erase" if deleting else "/v1/ready"))
            require(self.headers.get_all("Host") == ["localhost"] and "Transfer-Encoding" not in self.headers)
            if deleting:
                require(self.headers.get_all("Content-Type") == ["application/json"] and
                        len(self.headers.get_all("Content-Length", [])) == 1)
                size = int(self.headers["Content-Length"])
                require(0 < size <= 16384)
                body = self.rfile.read(size)
                require(len(body) == size)
                result = execute(self.server.config, parse(body))
            else:
                ready(self.server.config)
                result = dict(version=1, ready=True)
            code, raw = 200, encode(result)
        except Exception:
            code, raw = 503, b"{}"
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Length", str(len(raw)))
        self.end_headers()
        self.wfile.write(raw)

    def do_GET(self):
        self.process(False)

    def do_POST(self):
        self.process(True)


class Server(socketserver.UnixStreamServer):
    def handle_error(self, *args):
        pass


def serve(config):
    validate_environment(config)
    directory = SOCKET.parent
    require(directory.resolve(strict=True) == directory and directory.stat().st_uid == os.geteuid()
            and not directory.stat().st_mode & 0o027)
    if os.path.lexists(SOCKET):
        info = SOCKET.lstat()
        require(stat.S_ISSOCK(info.st_mode) and info.st_uid == os.geteuid())
        with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as probe:
            probe.settimeout(1)
            try:
                probe.connect(str(SOCKET))
            except ConnectionRefusedError:
                SOCKET.unlink()
            else:
                raise ValueError("already running")
    os.umask(0o077)
    with Server(str(SOCKET), Endpoint) as server:
        os.chmod(SOCKET, 0o660)
        server.config = config
        try:
            server.serve_forever()
        finally:
            SOCKET.unlink(missing_ok=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", choices=["check", "ready", "serve"])
    parser.add_argument("config", type=Path)
    args = parser.parse_args()
    try:
        config = configuration(args.config)
        if args.action == "serve":
            serve(config)
        elif args.action == "ready":
            ready(config)
        print("OK", args.action)
    except Exception:
        parser.exit(2, "Erasure configuration or required service unavailable.\n")


if __name__ == "__main__":
    main()
