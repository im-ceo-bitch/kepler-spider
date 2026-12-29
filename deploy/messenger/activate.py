#!/usr/bin/env python3
"""Configure an isolated Linux node. Never send a push or write a client grant."""
import argparse
from contextlib import closing
import http.client
import importlib.util
import json
import os
from pathlib import Path
import re
import socket
import sqlite3
import ssl
import subprocess
import tempfile

from cryptography import x509
from cryptography.hazmat.primitives import serialization
from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PublicKey

spec = importlib.util.spec_from_file_location('spyder_cases', Path(__file__).with_name('cases.py'))
cases = importlib.util.module_from_spec(spec)
spec.loader.exec_module(cases)
push = cases.gateway
require = cases.require
PUSH = Path('/var/lib/spyder-push')
GRANTS = Path('/var/lib/spyder-subscriptions/grants.sqlite')
MAIL = Path('/var/lib/spyder-mailbox/mailbox.sqlite')
OPENSSL = '/usr/bin/openssl'
CURL = '/usr/bin/curl'


def invoke(*args, data=None):
    result = subprocess.run(args, input=data, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                            timeout=30, check=True)
    return result.stdout


def chain_check(bundle, roots, *, host=None):
    chunks = re.findall(rb'-----BEGIN CERTIFICATE-----.*?-----END CERTIFICATE-----', bundle, re.S)
    require(1 <= len(chunks) <= 8)
    leaf = x509.load_pem_x509_certificate(chunks[0])
    # Reject an expired, wrong-purpose or untrusted chain. No network access.
    cmd = [OPENSSL, 'verify', '-no-CAfile', '-no-CApath', '-no-CAstore', '-CAfile', str(roots)]
    with tempfile.TemporaryDirectory() as folder:
        if host:
            cmd += ['-purpose', 'sslserver', '-verify_hostname', host]
        else:
            cmd += ['-purpose', 'sslclient']
        if len(chunks) > 1:
            chain = Path(folder) / 'chain.pem'
            chain.write_bytes(b'\n'.join(chunks[1:]) + b'\n')
            cmd += ['-untrusted', str(chain)]
        invoke(*cmd, data=chunks[0] + b'\n')
    invoke(OPENSSL, 'x509', '-checkend', '86400', '-noout', data=chunks[0])
    return leaf


def validate_provider(provider, roots):
    require('HTTP2' in invoke(CURL, '--disable', '--version').decode('ascii').split())
    raw = cases.read(provider, 131072)
    require(b"PRIVATE KEY" not in cases.read(roots, 131072))
    cert = chain_check(raw, roots)
    require([a.value for a in cert.subject.get_attributes_for_oid(x509.NameOID.USER_ID)] == [push.TOPIC])
    require([a.value for a in cert.subject.get_attributes_for_oid(x509.NameOID.COMMON_NAME)]
            == ['Apple Push Services: ' + push.TOPIC])
    require([a.value for a in cert.issuer.get_attributes_for_oid(x509.NameOID.ORGANIZATION_NAME)]
            == ['Apple Inc.'])
    require(len(re.findall(rb'-----BEGIN [A-Z ]*PRIVATE KEY-----', raw)) == 1)
    # Use the same combined, noninteractive PEM format that /usr/bin/curl uses.
    ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT).load_cert_chain(str(provider), password='')


def read_network(path):
    raw = Path(path).read_bytes()
    require(0 < len(raw) <= 128 * 1024)
    obj = push.object_only(raw)
    origin = obj['push_origin']
    environment = obj['push_environment']
    require(cases.valid_origin(origin) and push.valid_origin(origin)
            and environment in push.ENVIRONMENTS)
    chain = obj['anchor']['chain_id']
    require(isinstance(chain, str) and chain)
    return origin, environment, obj.get('pilot_services'), chain


def profile(network, services):
    origin, environment, embedded, chain = read_network(network)
    values = push.object_only(Path(services).read_bytes())
    require(embedded is None or cases.encoded(embedded) == cases.encoded(values))
    require(set(values) == {'SpyderSupportURL','SpyderPrivacyURL','SpyderTermsURL',
                            'SpyderCaseOrigin','SpyderDeletionDays'})
    require(cases.valid_origin(values['SpyderCaseOrigin'])
            and type(values['SpyderDeletionDays']) is int and 0 <= values['SpyderDeletionDays'] <= 30)
    require(chain == 'spider-names-devnet-1' or values['SpyderDeletionDays'] == 0)
    for key in ('SpyderSupportURL','SpyderPrivacyURL','SpyderTermsURL'):
        url = values[key]
        require(isinstance(url, str) and len(url) <= 1024 and
                re.fullmatch(r'https://[a-z0-9.-]+(?:/[A-Za-z0-9_~-][A-Za-z0-9_.~-]*)*/?', url)
                and cases.valid_origin('https://' + url.split('/')[2]))
        require(url.split('/')[2] not in {origin[8:], values['SpyderCaseOrigin'][8:]})
    return origin, environment, values['SpyderCaseOrigin'], values['SpyderDeletionDays'] == 0


def proxy(origin, case_origin, tls_chain, tls_key):
    for path in (tls_chain, tls_key):
        require(re.fullmatch(r'/[a-zA-Z0-9_./-]+', str(path)) and '..' not in Path(path).parts)
    require(cases.valid_origin(origin) and cases.valid_origin(case_origin))
    blocks = ['limit_req_zone $binary_remote_addr zone=spyder_api:10m rate=2r/s;']
    for host in sorted({origin[8:], case_origin[8:]}):
        blocks.append(f'''server {{
    listen 443 ssl;
    server_name {host};
    if ($host != "{host}") {{ return 421; }}
    if ($ssl_server_name != "{host}") {{ return 421; }}
    ssl_certificate {tls_chain};
    ssl_certificate_key {tls_key};
    ssl_protocols TLSv1.2 TLSv1.3;
    access_log off;
    error_log /dev/null crit;
    client_body_timeout 5s;
    client_body_buffer_size 8k;
    client_header_timeout 5s;
    proxy_cache off;
    proxy_connect_timeout 2s;
    proxy_read_timeout 35s;
    proxy_send_timeout 5s;
    location / {{ return 404; }}''')
        for domain, name, port, size, burst in [(origin, 'subscriptions', 7813, 1024, 12),
                                               (case_origin, 'cases', 7814, 2048, 10)]:
            if domain[8:] != host:
                continue
            auth = '$http_authorization' if name == 'subscriptions' else '""'
            blocks.append(f'''    location = /v1/{name} {{
        if ($request_uri != "/v1/{name}") {{ return 404; }}
        if ($request_method != POST) {{ return 405; }}
        if ($http_transfer_encoding != "") {{ return 400; }}
        if ($http_content_encoding != "") {{ return 400; }}
        limit_req zone=spyder_api burst={burst} nodelay;
        limit_req_status 429;
        client_max_body_size {size};
        proxy_pass_request_headers off;
        proxy_set_header Host {host};
        proxy_set_header X-Forwarded-Proto https;
        proxy_set_header Authorization {auth};
        proxy_set_header Content-Type $content_type;
        proxy_set_header Content-Length $content_length;
        proxy_pass http://127.0.0.1:{port}/v1/{name};
    }}''')
        blocks.append('}')
    return ('\n'.join(blocks) + '\n').encode('ascii')


def worker_config(environment, provider, mail, grants, state):
    require(environment in push.ENVIRONMENTS)
    return dict(environment=environment, topic=push.TOPIC, certificate=str(provider),
                mailbox_db=str(mail), state_db=str(state), subscriptions_db=str(grants), routes=[])


def check_worker(config, roots, binary):
    plan = push.read_private(config)
    env = plan['environment']
    require(plan == worker_config(env, plan['certificate'], plan['mailbox_db'],
                                  plan['subscriptions_db'], plan['state_db']))
    validate_provider(plan['certificate'], roots)
    with closing(sqlite3.connect(push.private_path(plan['subscriptions_db']).as_uri() + '?mode=ro', uri=True)) as db:
        require(push.settings(db)[0] == env and not push.unattributed(db))
    require(Path(binary).is_absolute() and not Path(binary).is_symlink())
    require(invoke(binary, '--erasure-protocol').strip() == b'dispatch-lock-v1')
    invoke(binary, config, '--dry-run')


def stage(network, services, provider, roots, reviewer, tls_chain, tls_key, tls_roots, out, *, erasure=None):
    origin, env, case_origin, immediate = profile(network, services)
    require(immediate == (erasure is not None))
    if immediate:
        config_spec = importlib.util.spec_from_file_location('spyder_erasure', Path(__file__).with_name('erase_account.py'))
        coordinator = importlib.util.module_from_spec(config_spec)
        config_spec.loader.exec_module(coordinator)
        cfg = coordinator.configuration(erasure)
        require(cfg['origin'] == case_origin)
    validate_provider(provider, roots)
    reviewer_data = cases.read(reviewer)
    require(b'PRIVATE KEY' not in reviewer_data)
    key = serialization.load_pem_public_key(reviewer_data)
    require(isinstance(key, Ed25519PublicKey))
    public = key.public_bytes(serialization.Encoding.Raw, serialization.PublicFormat.Raw)
    require(any(public))
    require(not Path(tls_key).stat().st_mode & 0o077 and b'PRIVATE KEY' not in Path(tls_chain).read_bytes())
    ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER).load_cert_chain(str(tls_chain), str(tls_key), password='')
    for host in {origin[8:], case_origin[8:]}:
        chain_check(Path(tls_chain).read_bytes(), tls_roots, host=host)
    nginx = proxy(origin, case_origin, tls_chain, tls_key)
    plan = worker_config(env, PUSH/'provider.pem', MAIL, GRANTS, PUSH/'state.sqlite')
    output = Path(out)
    output.mkdir(mode=0o700, exist_ok=False)
    if immediate:
        push.create_private(output/'erasure.json', cases.encoded(cfg))
    for name, data in [('spyder-messenger.conf', nginx), ('worker.json', cases.encoded(plan)),
                      ('reviewer.pem', key.public_bytes(serialization.Encoding.PEM, serialization.PublicFormat.SubjectPublicKeyInfo)),
                      ('policy.json', cases.encoded(dict(origin=case_origin, reviewer=public.hex()))),
                      ('push.origin', origin.encode()), ('push.environment', env.encode()),
                      ('cases.origin', case_origin.encode())]:
        push.create_private(output/name, data)


def probe(host, path, tls_roots, port=443):
    # Loopback only. Validate the actual TLS chain, canonical Host and SNI.
    # Malformed objects cannot create a subscription or sign a deletion.
    ctx = ssl.create_default_context(cafile=str(tls_roots))
    ctx.minimum_version = ssl.TLSVersion.TLSv1_2
    ctx.set_alpn_protocols(['http/1.1'])
    with socket.create_connection(('127.0.0.1', port), timeout=5) as raw:
        with ctx.wrap_socket(raw, server_hostname=host) as sock:
            request = (f'POST {path} HTTP/1.1\r\nHost: {host}\r\nContent-Type: application/json\r\n'
                       'Connection: close\r\nContent-Length: 2\r\n\r\n{}')
            sock.sendall(request.encode('ascii'))
            with http.client.HTTPResponse(sock) as response:
                response.begin()
                require(response.status == (401 if path == '/v1/subscriptions' else 400)
                        and response.getheader('Cache-Control') == 'no-store'
                        and response.read(3) == b'{}')


def check_tls(network, services, tls_roots):
    origin, _, case_origin, _ = profile(network, services)
    probe(origin[8:], '/v1/subscriptions', tls_roots)
    probe(case_origin[8:], '/v1/cases', tls_roots)


def main():
    os.umask(0o077)
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest='op', required=True)
    commands = {'stage': stage, 'check-worker': check_worker, 'check-tls': check_tls}
    import inspect
    for name, action in commands.items():
        cli = sub.add_parser(name)
        for name, arg in inspect.signature(action).parameters.items():
            cli.add_argument('--' + name if arg.kind == inspect.Parameter.KEYWORD_ONLY else name)
    values = vars(parser.parse_args())
    op = values.pop('op')
    try:
        commands[op](**values)
    except cases.ERRORS + (KeyError, subprocess.SubprocessError, http.client.HTTPException):
        parser.exit(1, 'Configuration or readiness check failed. Inspect service, files, permissions and certificates privately.\n')
    print('PASS', op, '(local only, no APNs dispatch)')


if __name__ == '__main__':
    main()
