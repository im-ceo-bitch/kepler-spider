"""Build one isolated Messenger network profile from independent release inputs.

The pilot remains the only network in the source tree. No environment flags,
remote lookup, sender-supplied network names or mutable device configuration.
"""
import argparse
from dataclasses import dataclass
import hashlib
import ipaddress
import json
from pathlib import Path
import re
import struct
import tempfile
import time

from verify_production_snapshot import ROOT, MANIFEST, verify

AUTHORITY = 'Config/PublicNetworkAuthority.json'
BUILDER = 'modules/spyder-communication/tools/build_apple_candidate.py'
CONFIG = 'modules/spyder-communication/apple/SpyderMessengerNetworkConfig.swift'
CORE = 'Packages/SpyderCore/Sources/SpyderCore/'
CHAIN = 'modules/spyder-light-node/chain/src/'
DOMAIN = b'spyder.messenger.network-release.v1\0'
PILOT = 'spider-names-devnet-1'


class Refused(ValueError):
    pass


def require(ok, reason):
    if not ok:
        raise Refused(reason)


def sha(raw):
    return hashlib.sha256(raw).hexdigest()


def object_only(data):
    def unique(pairs):
        obj = dict(pairs)
        require(len(obj) == len(pairs), 'Duplicate field')
        return obj
    result = json.loads(data.decode('utf-8'), object_pairs_hook=unique)
    require(type(result) is dict, 'Expected object')
    return result


def valid_key(value):
    return isinstance(value, str) and re.fullmatch('[0-9a-f]{64}', value) and value != '0' * 64


def load_authority(root, manifest):
    file = root / AUTHORITY
    require(file.is_file() and not file.is_symlink() and file.stat().st_size <= 16384,
            'Missing independently reviewed Config/PublicNetworkAuthority.json')
    raw = file.read_bytes()
    require(sha(raw) == manifest['sha256'].get(AUTHORITY), 'Unpinned network authority')
    obj = object_only(raw)
    require(set(obj) == {'version','chain_id','genesis_hash','validator_set_hash','approval_key',
                         'pilot_genesis_hash','pilot_validator_keys'} and
            type(obj['version']) is int and obj['version'] == 1,
            'Network authority schema mismatch')
    chain = obj['chain_id']
    require(isinstance(chain, str) and re.fullmatch('[a-z][a-z0-9-]{1,62}[a-z0-9]', chain)
            and not re.search('devnet|testnet|sandbox|local|staging|demo|pilot', chain),
            'Invalid public network identifier')
    pilot = obj['pilot_validator_keys']
    require(isinstance(pilot, list) and 1 <= len(pilot) <= 128 and all(map(valid_key, pilot))
            and len(set(pilot)) == len(pilot), 'Provide the independently verified pilot validator list')
    keys = [obj[key] for key in ('genesis_hash','validator_set_hash','approval_key','pilot_genesis_hash')]
    require(all(map(valid_key, keys)) and len(set(keys + pilot)) == len(keys) + len(pilot),
            'Pilot and public network anchors or authorities overlap')
    return obj


def check_config(raw, authority):
    require(0 < len(raw) <= 128 * 1024, 'Invalid network resource size')
    cfg = object_only(raw)
    anchor = cfg['anchor']
    validators = cfg['validators']
    expected = {k: authority[k] for k in ('chain_id','genesis_hash','validator_set_hash')}
    require(anchor == expected and validators['chain_id'] == anchor['chain_id']
            and validators['genesis_hash'] == anchor['genesis_hash'],
            'Chain, genesis or consensus commitment differs from independent pin')
    require('pilot_services' not in cfg and 'pilot_topology' not in cfg, 'Pilot operator settings cannot be distributed')
    members = validators['members']
    require(type(members) is list and 1 <= len(members) <= 128, 'Invalid validator count')
    keys = [row['public_key'] for row in members]
    require(all(map(valid_key, keys)) and keys == sorted(set(keys))
            and set(keys).isdisjoint(authority['pilot_validator_keys'] + [authority['approval_key']]),
            'Noncanonical validators or reused pilot/release keys')
    # Identical length prefixes to the Rust ValidatorSet::hash() implementation.
    # The production path also runs the independent Apple builder verification.
    def field(value):
        return struct.pack('>I', len(value)) + value.encode('ascii')
    wire = bytearray(b'SPIDER/BFT/VALIDATORS/V1\0')
    wire += field(anchor['chain_id']) + field(anchor['genesis_hash']) + struct.pack('>Q', len(members))
    for row in members:
        power = row['power']
        require(type(power) is int and 0 < power < 1 << 64, 'Invalid voting power')
        wire += field(row['public_key']) + struct.pack('>Q', power)
    require(sha(wire) == anchor['validator_set_hash'], 'Validator commitment mismatch')
    require(type(cfg['relay_addresses']) is list and 1 <= len(cfg['relay_addresses']) <= 4,
            'A public relay is required')
    for relay in cfg['relay_addresses']:
        parts = relay.split('/')
        require(len(parts) in (7,8) and parts[0] == '', 'Invalid public relay')
        if parts[1] in ('ip4','ip6'):
            address = ipaddress.ip_address(parts[2])
            require(address.version == int(parts[1][-1]) and address.is_global and
                    not address.is_multicast and not address.is_reserved, 'Nonpublic relay')
        else:
            from app_store_distribution import public_url
            public_url('https://' + parts[2], origin=True)
    return cfg


def message(authority, network_bytes, source_hash, issued, expires):
    require(valid_key(source_hash) and type(issued) is int and type(expires) is int
            and 0 < issued < expires < 1 << 63, 'Invalid approval scope or dates')
    body = [authority['chain_id'], authority['genesis_hash'], authority['validator_set_hash'],
            sha(network_bytes), source_hash, str(issued), str(expires)]
    return DOMAIN + '\n'.join(body).encode('ascii')


@dataclass(frozen=True)
class Approved:
    manifest: dict
    authority: dict
    network_hash: str
    expires: int


def authorize(manifest, authority, raw, approval_raw, source_hash):
    try:
        from cryptography.exceptions import InvalidSignature
        from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PublicKey
    except ImportError as exc:
        raise Refused('Install cryptography for public network approval') from exc
    check_config(raw, authority)
    data = object_only(approval_raw)
    require(set(data) == {'issued','expires','signature'}, 'Unexpected approval fields')
    encoded = message(authority, raw, source_hash, data['issued'], data['expires'])
    require(data['issued'] <= int(time.time()) < data['expires'], 'Network approval outside validity period')
    require(isinstance(data['signature'], str) and re.fullmatch('[a-f0-9]{128}', data['signature']),
            'Invalid approval signature encoding')
    verifier = Ed25519PublicKey.from_public_bytes(bytes.fromhex(authority['approval_key']))
    try:
        verifier.verify(bytes.fromhex(data['signature']), encoded)
    except InvalidSignature as exc:
        raise Refused('Approval signature or signed inputs do not match') from exc
    return Approved(manifest, authority, sha(raw), data['expires'])


def verified_copy(root, manifest):
    require(not root.exists() and root.resolve() != ROOT and ROOT not in root.resolve().parents,
            'Use an isolated directory outside the source tree')
    for name, expected in manifest['sha256'].items():
        raw = (ROOT / name).read_bytes()
        require(sha(raw) == expected, 'Source changed during network staging')
        target = root / name
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_bytes(raw)


def activate(root, approved, raw):
    """Change literal constants only in the freshly staged source set.

    Match once or refuse. All generated literals are lexically restricted ASCII.
    A review is required again if a signing or consensus guard has changed.
    """
    require(ROOT != root.resolve() and ROOT not in root.resolve().parents
            and approved.network_hash == sha(raw) and int(time.time()) < approved.expires,
            'Approval no longer applies to this build')
    pin = load_authority(root, approved.manifest)
    require(pin == approved.authority, 'Different staged network authority')
    check_config(raw, pin)
    chain, genesis, validators = (pin[k] for k in ('chain_id','genesis_hash','validator_set_hash'))
    edits = {
        CONFIG: [
            ('private static let publicProfile: PublicProfile? = nil',
             'private static let publicProfile: PublicProfile? = PublicProfile(chain: "' + chain +
             '", genesis: "' + genesis + '", validators: "' + validators + '", resource: "' + sha(raw) + '")')],
        CORE + 'IdentityNetworkOperation.swift': [
            ('chain_id == "' + PILOT + '", genesis_hash == expectedGenesis',
             'chain_id == "' + chain + '", genesis_hash == "' + genesis + '", genesis_hash == expectedGenesis')],
        CORE + 'UniversalIdentityContract.swift': [
            ('static let supportedChain = "' + PILOT + '"', 'static let supportedChain = "' + chain + '"'),
            ('chainID == Self.supportedChain, Self.isKey(genesisHash)',
             'chainID == Self.supportedChain, genesisHash == "' + genesis + '", Self.isKey(genesisHash)')],
        CHAIN + 'identity/commitment.rs': [
            ('pub const NAME_CHAIN_ID: &str = "' + PILOT + '";',
             'pub const NAME_CHAIN_ID: &str = "' + chain + '";')],
        CHAIN + 'light_node.rs': [
            ('set.ensure_valid().map_err(|e| e.to_string())?;',
             'if anchor.chain_id != "' + chain + '" || anchor.genesis_hash != "' + genesis +
             '" || anchor.validator_set_hash != "' + validators + '" { return Err("wrong public profile".into()); }\n'
             '        set.ensure_valid().map_err(|e| e.to_string())?;')],
        'modules/spyder-light-node/ffi/src/lib.rs': [
            ('if registry.chain_id() != "' + PILOT + '"',
             'if registry.chain_id() != spider_chain::identity::commitment::NAME_CHAIN_ID')]
    }
    prepared = {}
    for name, changes in edits.items():
        path = root / name
        data = path.read_bytes()
        require(sha(data) == approved.manifest['sha256'][name] and not path.is_symlink() and
                path.stat().st_nlink == 1 and root.resolve() in path.resolve().parents, 'Unverified staged file')
        text = data.decode('utf-8')
        for old, new in changes:
            require(text.count(old) == 1, 'Network policy changed. Review ' + name)
            text = text.replace(old, new)
        prepared[path] = text.encode('utf-8')
    for path, data in prepared.items():
        path.write_bytes(data)
    return {str(p.relative_to(root)): sha(data) for p, data in prepared.items()}


def check_staged(root, changes, approved):
    require(int(time.time()) < approved.expires and
            all(sha((root / name).read_bytes()) == expected for name, expected in changes.items()),
            'Generated network sources changed or operator approval expired')


def main():
    from app_store_distribution import read, network, validate_settings, Blocked
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--network-config', required=True, type=Path)
    action = parser.add_mutually_exclusive_group(required=True)
    action.add_argument('--network-approval', type=Path)
    action.add_argument('--approval-message', type=Path, help='Create only the binary request for an offline signer')
    parser.add_argument('--issued', type=int, help='UTC timestamp in seconds, when preparing the unsigned request')
    parser.add_argument('--expires', type=int, help='UTC timestamp in seconds, when preparing the unsigned request')
    parser.add_argument('--apple', action='store_true', help='Additionally compile and link on macOS, unsigned')
    args = parser.parse_args()
    try:
        manifest_bytes = read(ROOT / MANIFEST)
        manifest = object_only(manifest_bytes)
        require(not verify(ROOT, manifest), 'Source checks failed')
        authority = load_authority(ROOT, manifest)
        raw = read(args.network_config, 128 * 1024)
        if args.approval_message:
            require(not args.apple, 'Apple preflight requires a signed approval')
            check_config(raw, authority)
            validate_settings(raw, public=True)
            body = message(authority, raw, sha(manifest_bytes), args.issued, args.expires)
            require(args.expires > int(time.time()), 'New approval request already expired')
            path = args.approval_message
            require(ROOT != path.resolve() and ROOT not in path.resolve().parents, 'Keep the request outside the repository')
            with path.open('xb') as output:
                output.write(body)
            print(json.dumps(dict(status='UNSIGNED_REQUEST', issued=args.issued, expires=args.expires,
                                  network_sha256=sha(raw), source_manifest_sha256=sha(manifest_bytes))))
            return
        require(args.issued is None and args.expires is None, 'Dates must come from the signed approval')
        proof = read(args.network_approval, 4096)
        approved = authorize(manifest, authority, raw, proof, sha(manifest_bytes))
        changed = network(raw, approved, apple=args.apple)
        print(json.dumps(dict(network_sha256=sha(raw), network_approval_sha256=sha(proof),
                              network_sources=changed), sort_keys=True))
    except (Blocked, Refused) as error:
        parser.error(str(error))
    except (ValueError, TypeError, AttributeError, KeyError, IndexError, RecursionError, OSError):
        parser.error('Public network validation failed. Check inputs.')


if __name__ == '__main__':
    main()
