#!/usr/bin/env python3
"""Conservative offline comparison of the native contract with a supplied Web OpenAPI.
Matching documentation is necessary evidence, not proof of a live backend or authorization.
"""
import argparse
import hashlib
import json
from pathlib import Path
import sys

ROOT = Path(__file__).resolve().parents[1]
EXPECTED = ROOT / 'docs/universal-identity/openapi-block06.json'
METHODS = frozenset('get post put patch delete head options trace'.split())
FIELDS = ('parameters', 'requestBody', 'responses', 'security', 'x-required-scope', 'servers')
MAX_BYTES = 4 * 1024 * 1024


def unique(pairs):
    obj = {}
    for key, value in pairs:
        if key in obj:
            raise ValueError('duplicate JSON member')
        obj[key] = value
    return obj


def load(path):
    with path.open('rb') as f:
        raw = f.read(MAX_BYTES + 1)
    if len(raw) > MAX_BYTES:
        raise ValueError('OpenAPI file too large')
    obj = json.loads(raw, object_pairs_hook=unique, parse_constant=lambda _: (_ for _ in ()).throw(ValueError('invalid JSON constant')))
    if not isinstance(obj, dict) or not str(obj.get('openapi', '')).startswith('3.') or not isinstance(obj.get('paths'), dict):
        raise ValueError('expected OpenAPI 3 document')
    for path, item in obj['paths'].items():
        if not path.startswith('/') or not isinstance(item, dict) or '$ref' in item:
            raise ValueError('unsupported path item')
        for k in METHODS & item.keys():
            if not isinstance(item[k], dict) or not isinstance(item[k].get('responses'), dict):
                raise ValueError('invalid operation')
    return obj, hashlib.sha256(raw).hexdigest()


def resolve(doc, ref):
    if not isinstance(ref, str) or not ref.startswith('#/components/'):
        raise ValueError('unsupported external or non-component reference')
    current = doc
    for key in ref[2:].split('/'):
        current = current[key.replace('~1', '/').replace('~0', '~')]
    return current


def projection(doc, path, method):
    item = doc['paths'][path]
    op = item[method]
    value = {k: op[k] for k in FIELDS if k in op}
    value['security'] = op.get('security', doc.get('security', []))
    value['path_parameters'] = item.get('parameters', [])
    value['servers'] = op.get('servers', item.get('servers', doc.get('servers', [])))
    # Reference names and recursively reachable definitions must match. Do not
    # silently treat two differently named/structured contracts as equivalent.
    definitions = {}
    def walk(node):
        if isinstance(node, dict):
            if '$ref' in node:
                ref = node['$ref']
                if ref not in definitions:
                    definitions[ref] = resolve(doc, ref)
                    walk(definitions[ref])
            for child in node.values():
                walk(child)
        elif isinstance(node, list):
            for child in node:
                walk(child)
    walk(value)
    for requirement in value['security']:
        if not isinstance(requirement, dict):
            raise ValueError('invalid security requirement')
        for name in requirement:
            ref = '#/components/securitySchemes/' + name.replace('~', '~0').replace('/', '~1')
            definition = resolve(doc, ref)
            definitions[ref] = definition
            walk(definition)
    return value, definitions


def compare(expected, actual):
    rows = []
    for path, item in sorted(expected['paths'].items()):
        for method in sorted(METHODS & item.keys()):
            left, left_defs = projection(expected, path, method)
            other = actual['paths'].get(path, {})
            if method not in other:
                state, differences = 'missing', []
            else:
                right, right_defs = projection(actual, path, method)
                differences = sorted(k for k in left.keys() | right.keys() if left.get(k) != right.get(k))
                if left_defs != right_defs:
                    differences.append('referenced_components')
                state = 'review_required' if differences else 'matched'
            rows.append(dict(path=path, method=method.upper(), state=state, differences=differences))
    counts = {state: sum(r['state'] == state for r in rows) for state in ('missing', 'review_required', 'matched')}
    return dict(expected_paths=len(expected['paths']), shared_paths=len(expected['paths'].keys() & actual['paths'].keys()),
                expected_operations=len(rows), counts=counts, operations=rows,
                documentation_matches=bool(rows) and counts['matched'] == len(rows), production_ready=False)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--web-openapi', type=Path, required=True)
    a = parser.parse_args()
    try:
        expected, expected_hash = load(EXPECTED)
        actual, actual_hash = load(a.web_openapi)
        report = compare(expected, actual)
        report.update(schema=1, expected_sha256=expected_hash, web_sha256=actual_hash,
                      note='Offline documentation comparison; not an HTTP test or release approval.')
        print(json.dumps(report, indent=2, ensure_ascii=False))
        return 0 if report['documentation_matches'] else 2
    except (OSError, ValueError, KeyError, TypeError, RecursionError) as error:
        print('BLOCKED: invalid or unsupported OpenAPI: ' + type(error).__name__, file=sys.stderr)
        return 3


if __name__ == '__main__':
    raise SystemExit(main())
