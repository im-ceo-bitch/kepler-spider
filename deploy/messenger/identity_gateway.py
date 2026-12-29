"""Local-only HTTP adapter. TLS, requests per IP and header limits live in nginx."""
import argparse
import http.client
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import re
import subprocess
import threading

SNAPSHOT = "/v1/identity/snapshot"
OPERATIONS = "/v1/identity/operations"
DEVICES = "/v1/messenger/devices"
LOCAL = "127.0.0.1"
ERROR = b'{"ok":false}'


def unique(pairs):
    result = dict(pairs)
    if len(result) != len(pairs):
        raise ValueError("duplicate JSON field")
    return result


def reject(_):
    raise ValueError("invalid number")


def valid_body(path, data):
    try:
        value = json.loads(data.decode("utf-8"), object_pairs_hook=unique, parse_constant=reject)
    except (ValueError, RecursionError):
        return False
    if not isinstance(value, dict) or not isinstance(value.get("signature"), str):
        return False
    if path == OPERATIONS:
        return (isinstance(value.get("payload"), dict)
                and set(value) <= {"payload", "signature", "key_proof"})
    return set(value) == {"binding", "signature"} and isinstance(value["binding"], dict)


class Gateway(ThreadingHTTPServer):
    request_queue_size = 24

    def __init__(self, args):
        self.args = args
        self.slots = threading.BoundedSemaphore(12)
        self.directory = threading.Lock()
        self.snapshots = threading.BoundedSemaphore(2)
        super().__init__((LOCAL, args.port), Request)

    def process_request(self, request, address):
        if not self.slots.acquire(blocking=False):
            self.shutdown_request(request)
            return
        try:
            super().process_request(request, address)
        except BaseException:
            self.slots.release()
            raise

    def process_request_thread(self, request, address):
        try:
            super().process_request_thread(request, address)
        finally:
            self.slots.release()

    def handle_error(self, request, client_address):
        # No exception, identity, body or URL in the journal.
        pass


class Request(BaseHTTPRequestHandler):
    timeout = 5

    def log_message(self, *args):
        pass

    def send_error(self, code, *args, **kwargs):
        self.reply(code)

    def reply(self, code, body=ERROR):
        self.close_connection = True
        self.send_response_only(code)
        self.send_header("Connection", "close")
        self.send_header("Content-Type", "application/json")
        self.send_header("Cache-Control", "no-store")
        self.send_header("X-Content-Type-Options", "nosniff")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(body)

    def proxy(self, body=None):
        args = self.server.args
        port = args.read_port if body is None else args.submit_port
        limit = (36 if self.path == SNAPSHOT else 4) * 1024 * 1024 if body is None else 4096
        conn = http.client.HTTPConnection(LOCAL, port, timeout=5)
        try:
            headers = {"Connection": "close", "Host": LOCAL}
            if body is not None:
                headers["Content-Type"] = "application/json"
            conn.request(self.command, self.path, body, headers)
            res = conn.getresponse()
            if res.status != (202 if body else 200):
                return res.status if res.status in (400, 404, 409, 422, 429) else 503, ERROR
            if res.chunked or res.length is None or not 0 < res.length <= limit:
                return 502, ERROR
            data = res.read()
            return res.status, data
        finally:
            conn.close()

    def directory(self, operation, *args, body=b""):
        if not self.server.directory.acquire(timeout=1.5):
            return 503, ERROR
        try:
            opt = self.server.args
            result = subprocess.run(
                [opt.binary, opt.database, opt.public, str(opt.read_port), operation, *args],
                input=body, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, timeout=8)
            if result.returncode:
                return {2: 422, 4: 404}.get(result.returncode, 503), ERROR
            if not 0 < len(result.stdout) <= 16384:
                return 502, ERROR
            return (202 if operation == "publish" else 200), result.stdout
        finally:
            self.server.directory.release()

    def route(self):
        hosts = self.headers.get_all("Host", [])
        if (hosts not in ([LOCAL], [f"{LOCAL}:{self.server.server_port}"])
                or self.requestline.split()[1] != self.path
                or any(field in self.headers for field in ("Transfer-Encoding", "Expect", "Content-Encoding"))):
            return 400, ERROR
        lengths = self.headers.get_all("Content-Length", [])
        if self.command == "POST":
            if self.path not in (OPERATIONS, DEVICES):
                return 404, ERROR
            if self.headers.get_all("Content-Type") != ["application/json"]:
                return 415, ERROR
            if len(lengths) != 1 or not re.fullmatch(r"[1-9][0-9]{0,3}", lengths[0]) or int(lengths[0]) > 4096:
                return 413, ERROR
            size = int(lengths[0])
            data = self.rfile.read(size)
            if len(data) != size or not valid_body(self.path, data):
                return 400, ERROR
            if self.path == OPERATIONS:
                return self.proxy(data)
            return self.directory("publish", body=data)
        if lengths not in ([], ["0"]):
            return 400, ERROR
        if self.path == "/health/ready":
            return self.directory("refresh")
        if self.path == SNAPSHOT:
            if not self.server.snapshots.acquire(blocking=False):
                return 503, ERROR
            try:
                return self.proxy()
            finally:
                self.server.snapshots.release()
        if re.fullmatch(r"/v1/identity/evidence/[1-9][0-9]{0,19}", self.path):
            return self.proxy()
        match = re.fullmatch(DEVICES + r"/([0-9a-f]{64})", self.path)
        if match:
            return self.directory("lookup", match[1])
        return 404, ERROR

    def do_GET(self):
        try:
            code, data = self.route()
        except (http.client.HTTPException, OSError, subprocess.TimeoutExpired):
            code, data = 503, ERROR
        self.reply(code, data)

    do_POST = do_GET


if __name__ == "__main__":
    os.umask(0o077)
    parser = argparse.ArgumentParser()
    parser.add_argument("--port", type=int, default=7822)
    parser.add_argument("--read-port", type=int, default=7820)
    parser.add_argument("--submit-port", type=int, default=7821)
    parser.add_argument("--binary", type=Path, default="/usr/local/bin/spyder-directory")
    parser.add_argument("--public", type=Path, default="/var/lib/spyder-gateway/public.json")
    parser.add_argument("--database", type=Path, default="/var/lib/spyder-gateway/directory.sqlite")
    options = parser.parse_args()
    ports = {options.port, options.read_port, options.submit_port}
    if len(ports) != 3 or not all(1024 <= p <= 65535 for p in ports):
        parser.error("expected distinct non-privileged ports")
    with Gateway(options) as server:
        server.serve_forever()
