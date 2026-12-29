#!/usr/bin/env bash
# Fresh dedicated host only. Keep ingress closed. Run from a reviewed root-owned
# release with a fresh, offline pilot.py init tree. Never clone a live signer.
set -euo pipefail
umask 077
export PATH=/usr/sbin:/usr/bin:/sbin:/bin
unset PYTHONPATH PYTHONHOME SYSTEMD_HOST SYSTEMD_MACHINE SYSTEMD_UNIT_PATH
if [[ $EUID != 0 || $# != 5 || ${1-} != --install-new ]]; then
    echo >&2 'Usage as root: bash install-pilot.sh --install-new STAGED_ROOT BINS TLS_CHAIN TLS_KEY'
    exit 64
fi
stage=$2 bins=$3 chain=$4 key=$5
here=$(cd -- "$(dirname -- "$0")" && pwd -P)
code=/usr/local/lib/spyder-pilot
etc=/etc/spyder/pilot
conf=/etc/nginx/conf.d/spyder-pilot.conf
accounts=(spyder-chain spyder-gateway spyder-relay spyder-mailbox spyder-monitor)
core=(spyder-chain.service spyder-gateway.service spyder-relay.service spyder-mailbox.service)
units=("${core[@]}" spyder-monitor.service spyder-monitor.timer)
programs=(spider-validator spyder-directory spyder-relay spyder-mailbox spyder-probe)
trust=/etc/ssl/certs/ca-certificates.crt

for tool in python3 openssl nginx systemctl install useradd runuser getent flock; do
    command -v "$tool" >/dev/null
done
test -x /usr/sbin/nologin
test -x /usr/bin/python3
test -r "$trust"
test -d /run/systemd/system
exec 9>/run/spyder-pilot-install.lock
flock -n 9
systemctl is-active --quiet nginx.service
nginx -t
for user in "${accounts[@]}"; do
    if getent passwd "$user" >/dev/null || getent group "$user" >/dev/null; then
        echo >&2 "Account or group already exists: $user"
        exit 1
    fi
done
for unit in "${units[@]}" spyder-push.service spyder-cases.service spyder-subscriptions.service; do
    [[ $(systemctl show -p LoadState --value "$unit") == not-found ]] || {
        echo >&2 "Existing systemd unit: $unit"
        exit 1
    }
done
for dest in /etc/spyder "$code" "$conf" "${accounts[@]/#//var/lib/}" \
        "${programs[@]/#//usr/local/bin/}" "${units[@]/#//etc/systemd/system/}"; do
    [[ ! -e "$dest" && ! -L "$dest" ]] || { echo >&2 "Existing destination: $dest"; exit 1; }
done

# Reject untrusted path components, devices, symlinks and linked secret files
# before creating users, changing ownership or handing any config to nginx.
profile=$(python3 -I -B - "$stage" "$bins" "$chain" "$key" "$here" "${programs[@]}" <<'PY'
import importlib.util, ipaddress, json, os, re, socket, ssl, stat, sys
from pathlib import Path

root, bins, cert, key, src = map(Path, sys.argv[1:6])

def require(ok):
    if not ok:
        sys.exit("Unsafe inputs or inconsistent pilot profile. Use a fresh private root-owned release.")

def trusted(path, directory=False, private=False):
    require(path.is_absolute() and path.resolve(strict=True) == path)
    for item in [*path.parents, path]:
        meta = item.lstat()
        require(meta.st_uid == 0 and not meta.st_mode & 0o022)
        if item != path or directory:
            require(stat.S_ISDIR(meta.st_mode))
        else:
            require(stat.S_ISREG(meta.st_mode))
    if private:
        require(stat.S_IMODE(meta.st_mode) == (0o700 if directory else 0o600))
        require(directory or meta.st_nlink == 1)

for path in ("/etc/nginx/conf.d", "/etc/systemd/system", "/usr/local/bin", "/usr/local/lib", "/var/lib"):
    trusted(Path(path), True)
for path in (src / "pilot.py", src / "identity_gateway.py", src / "pilot.nginx.conf.in", cert, key):
    trusted(path)
require(stat.S_IMODE(key.stat().st_mode) in (0o400, 0o600) and key.stat().st_nlink == 1)
for name in sys.argv[6:]:
    trusted(bins / name)
    require(os.access(bins / name, os.X_OK))
spec = importlib.util.spec_from_file_location("pilot", src / "pilot.py")
pilot = importlib.util.module_from_spec(spec)
spec.loader.exec_module(pilot)
trusted(root, True, True)
for path in root.rglob("*"):
    trusted(path, path.is_dir(), True)
for service in pilot.SERVICES:
    trusted(src / "systemd" / ("spyder-" + service + ".service"))
    trusted(root / ("spyder-" + service), True, True)
trusted(src / "systemd/spyder-monitor.timer")
for name in ("spyder-mailbox/mailbox.sqlite", "spyder-mailbox/admission.hex",
             "spyder-mailbox/key.protobuf", "spyder-relay/key.protobuf",
             "spyder-chain/validator.json", "spyder-chain/validator.key", "spyder-monitor/probe.json"):
    trusted(root / name, private=True)
etc = root / "etc"
def read(name):
    return json.loads((root / name).read_bytes())
network = read("etc/SpyderMessengerNetwork.json")
origin = network["identity_submit_origin"]
host = pilot.hostname(origin.removeprefix("https://"))
require(origin == "https://" + host and network["pilot_topology"] == "single-vps-v1")
require(network["proof_origins"] == network["directory_origins"] == [origin])
require(read("spyder-chain/public.json") == read("spyder-gateway/public.json")
        == {name: network[name] for name in ("anchor", "validators")})
require((etc / "gateway.conf").read_bytes() ==
        (src / "pilot.nginx.conf.in").read_bytes().replace(b"@HOST@", host.encode("ascii")))
check = read("spyder-monitor/check.json")
require(not (root / "spyder-monitor/status.json").exists())
require(not (root / "spyder-monitor/height").exists())
require((check["gateway"], check["relay_port"], check["mail_port"]) == pilot.PORTS[2:])
require(check["push"] is ("push_origin" in network))
external, = network["relay_addresses"]
rid, mid = check["relay"], check["mailbox"]
for peer in (rid, mid):
    require(re.fullmatch("[1-9A-HJ-NP-Za-km-z]{32,128}", peer))
ip = ipaddress.IPv4Address(external.split("/")[2])
require(ip.is_global and not ip.is_multicast and not ip.is_reserved)
require(external == f"/ip4/{ip}/tcp/7830/p2p/{rid}" and rid != mid)
require(read("etc/mailbox-pool.json") == [dict(relay=mid, address=f"/ip4/{ip}/tcp/7831/p2p/{mid}",
                                              failure_domain="pilot-01")])
require((etc / "relay.env").read_bytes() ==
        f"LISTEN_TCP=/ip4/0.0.0.0/tcp/7830\nPUBLIC_TCP={external}\nLISTEN_QUIC=/ip4/0.0.0.0/udp/7830/quic-v1\n".encode())
require((etc / "mailbox.env").read_bytes() == b"LISTEN_ADDRESS=/ip4/0.0.0.0/tcp/7831\n")
ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER).load_cert_chain(cert, key, password="")
for port in pilot.PORTS:
    with socket.socket() as sock:
        sock.bind(("0.0.0.0", port))
with socket.socket(type=socket.SOCK_DGRAM) as sock:
    sock.bind(("0.0.0.0", 7830))
print(host, int(check["push"]))
PY
)
read -r host push <<< "$profile"
openssl verify -CAfile "$trust" -purpose sslserver -verify_hostname "$host" \
    -untrusted "$chain" "$chain" >/dev/null

linked=0 started=0 enabling=0
rollback() {
    local rc=$?
    if ((rc == 0)); then return; fi
    set +e
    if ((enabling)); then
        systemctl disable spyder-monitor.timer "${core[@]}"
        systemctl stop spyder-monitor.timer
    fi
    if ((started)); then systemctl stop spyder-monitor.service "${core[@]}"; fi
    if ((linked)) && [[ $(readlink "$conf") == "$etc/gateway.conf" ]]; then
        unlink "$conf"
        nginx -t && systemctl reload nginx
    fi
    echo >&2 'Installation incomplete. Keep ingress closed. Inspect preserved state and units before recovery.'
    exit "$rc"
}
trap rollback EXIT
trap 'exit 130' INT TERM HUP
for user in "${accounts[@]}"; do
    useradd --system --user-group --no-create-home --home-dir "/var/lib/$user" --shell /usr/sbin/nologin "$user"
done
install -d -m 0755 "$code"
install -m 0644 "$here/"{identity_gateway,pilot}.py "$code/"
for program in "${programs[@]}"; do
    install -m 0755 "$bins/$program" "/usr/local/bin/$program"
done
install -d -m 0700 /etc/spyder "$etc"
install -m 0600 "$stage/etc/"{relay,mailbox}.env /etc/spyder/
install -m 0600 "$stage/etc/"{gateway.conf,SpyderMessengerNetwork.json,mailbox-pool.json} "$etc/"
install -m 0600 "$chain" "$etc/tls.crt"
install -m 0600 "$key" "$etc/tls.key"
for user in "${accounts[@]}"; do
    # Copy into a root-owned tree. Give access only after the private copy is complete.
    dest=/var/lib/$user
    mkdir -m 0700 "$dest"
    cp -R -P -- "$stage/$user/." "$dest/"
    if [[ $user == spyder-mailbox ]]; then
        # Registration was committed offline. Its read capability belongs only to the monitor.
        rm -f -- "$dest/monitor-registration.json"
    fi
    chown -R -h -P -- "$user:$user" "$dest"
done
for unit in "${units[@]}"; do
    install -m 0644 "$here/systemd/$unit" "/etc/systemd/system/$unit"
done
systemctl daemon-reload
ln -sT "$etc/gateway.conf" "$conf"
linked=1
nginx -t
started=1
systemctl start "${core[@]}"
systemctl reload nginx

# Check the local TLS listener with the real SNI, public trust and fixed loopback IP.
runuser -u spyder-monitor -- python3 -I -B - "$host" "$trust" <<'PY'
import http.client, socket, ssl, sys, time
host = sys.argv[1]
ctx = ssl.create_default_context(cafile=sys.argv[2])
def status(path):
    with socket.create_connection(("127.0.0.1", 443), timeout=5) as tcp:
        with ctx.wrap_socket(tcp, server_hostname=host) as tls:
            tls.sendall(f"GET {path} HTTP/1.0\r\nHost: {host}\r\n\r\n".encode("ascii"))
            with http.client.HTTPResponse(tls) as response:
                response.begin()
                return response.status
for attempt in range(10):
    try:
        if status("/v1/identity/snapshot") == 200 and status("/health/ready") == 404:
            break
    except (OSError, http.client.HTTPException):
        pass
    time.sleep(1)
else:
    sys.exit("Local gateway HTTPS check failed.")
PY
monitor_rc=0
systemctl start spyder-monitor.service || monitor_rc=$?
# The separate push installation needs the running mailbox. Accept its absence
# only on this first check, with fresh positive results for every core service.
runuser -u spyder-monitor -- python3 -I -B - "$push" "$monitor_rc" <<'PY'
import json, sys
from pathlib import Path
status = json.loads(Path("/var/lib/spyder-monitor/status.json").read_bytes())
push = sys.argv[1] == "1"
expected = dict(identity=True, free_disk=True, relay_tcp=True, relay_quic=True, mailbox=True)
if push:
    expected["push_processes"] = False
if (status.get("scope") != "loopback" or status.get("checks") != expected
        or status.get("ok") is not (not push) or (int(sys.argv[2]) != 0) != push
        or status.get("push") != ("inactive" if push else "unconfigured")):
    sys.exit("Pilot functional checks failed.")
PY
for unit in "${core[@]}"; do systemctl is-active --quiet "$unit"; done
enabling=1
systemctl enable "${core[@]}" spyder-monitor.timer
systemctl start spyder-monitor.timer
systemctl is-active --quiet spyder-monitor.timer
echo 'Pilot installed. Local TLS and transport checks passed. External reachability and iPhones remain unverified.'
if [[ $push == 1 ]]; then
    echo 'APNs is pending separate activation. The monitor stays degraded until push services are active.'
fi
