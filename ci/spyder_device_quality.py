"""Evaluate physical two-phone measurements. Never self-attest or approve a release."""
import argparse
from collections import Counter, defaultdict
import hashlib
import json
from pathlib import Path
import re
from statistics import median
import sys

LIMIT = 4 * 1024 * 1024
DAY = 86_400_000_000
MODELS = ("iPhone 11", "iPhone 17")
ONLINE = ("wifi_direct", "mobile_direct", "relay")
COUNTS = {"wifi_direct": 100, "mobile_direct": 100, "relay": 100, "weak": 10,
          "wifi_to_lte": 5, "lte_to_wifi": 5, "locked": 10, "offline": 3}
BINDINGS = ("build_number", "version", "source_manifest_sha256", "network_sha256")
MATRIX = {f"{case}-{n:03d}": case for case, count in COUNTS.items() for n in range(1, count + 1)}


class Invalid(ValueError):
    pass


def require(value, cause):
    if not value:
        raise Invalid(cause)


def exact(row, fields):
    require(type(row) is dict and row.keys() == set(fields), "missing or unexpected fields")


def duration(value, maximum=7 * DAY):
    require(type(value) is int and 0 < value <= maximum, "expected a bounded integer duration in microseconds")
    return value


def digest(value):
    require(isinstance(value, str) and re.fullmatch("[0-9a-f]{64}", value)
            and len(set(value)) > 1, "invalid SHA-256")
    return value


def data(raw):
    def unique(items):
        out = dict(items)
        require(len(items) == len(out), "duplicate JSON field")
        return out

    require(0 < len(raw) <= LIMIT, "invalid evidence size")
    return json.loads(raw.decode("utf-8"), object_pairs_hook=unique)


def describe(values):
    if not values:
        return {"n": 0}
    times = sorted(values)
    return {"n": len(times), "median_ms": median(times) / 1000,
            "p95_ms": times[(95 * len(times) - 1) // 100] / 1000, "max_ms": times[-1] / 1000}


def schema(case):
    fields = {"id", "display_us", "ack_us", "e2ee", "route"}
    if case in ("wifi_to_lte", "lte_to_wifi"):
        fields.add("reconnect_us")
    if case == "locked":
        fields.update(("push_us", "unlock_us"))
    if case == "offline":
        fields.add("offline_us")
    return fields


def plan():
    # An unfilled plan must never be usable as evidence. No production values.
    labels = [{"id": label, **{field: None for field in sorted(schema(case) - {"id"})}}
              for label, case in MATRIX.items()]
    return {"schema": 1, **{key: None for key in BINDINGS}, "phones": {
        model: {"physical": None, "capture_sha256": None, "chat_open_us": [], "frames_us": [],
                "sent": [dict(row) for row in labels], "received": [], "persisted_after_restart": []}
        for model in MODELS}}


def intake(phone):
    exact(phone, ("physical", "capture_sha256", "chat_open_us", "frames_us", "sent",
                  "received", "persisted_after_restart"))
    require(phone["physical"] is True, "physical capture required")
    digest(phone["capture_sha256"])
    for key, lower, limit in (("chat_open_us", 20, 1000), ("frames_us", 1, 18000),
                              ("sent", len(MATRIX), len(MATRIX)), ("received", 0, 4096),
                              ("persisted_after_restart", 0, 4096)):
        rows = phone[key]
        require(type(rows) is list and lower <= len(rows) <= limit, "invalid coverage for " + key)
    for item in phone["persisted_after_restart"]:
        require(type(item) is str and item in MATRIX, "unexpected post-restart label")


def score(sender, recipient, hz):
    failed = set()
    opens = [duration(t) for t in sender["chat_open_us"]]
    frames = [duration(t) for t in sender["frames_us"]]
    require(sum(frames) >= 10_000_000, "record at least ten seconds of active scrolling")
    if max(opens) > 100_000:
        failed.add("chat_open")
    # Frames are measured while continuously scrolling at the target refresh
    # rate, never during idle, power-saving or reduced-motion intervals.
    slow = sum(t * hz > 1_500_000 for t in frames)
    if (not (98 * hz * sum(frames) <= len(frames) * 100_000_000 <= 102 * hz * sum(frames))
            or slow * 100 > len(frames) or max(frames) > 50_000):
        failed.add("scroll")
    received = defaultdict(list)
    for item in recipient["received"]:
        exact(item, ("id", "visible_us"))
        label = item["id"]
        require(type(label) is str and label in MATRIX, "unknown incoming label")
        received[label].append(duration(item["visible_us"]))
    persisted = Counter(recipient["persisted_after_restart"])
    missing = len(MATRIX.keys() - received.keys())
    lost = len(MATRIX.keys() - persisted.keys())
    duplicates = sum(len(v) - 1 for v in received.values())
    disk_duplicates = sum(n - 1 for n in persisted.values())
    if missing or lost or duplicates or disk_duplicates:
        failed.add("integrity")
    accepted, by_case, display, reconnect = set(), defaultdict(list), [], []
    confirmed = 0
    for row in sender["sent"]:
        label = row.get("id") if type(row) is dict else None
        require(type(label) is str and label in MATRIX and label not in accepted, "invalid outgoing label")
        accepted.add(label)
        case = MATRIX[label]
        exact(row, schema(case))
        if row["e2ee"] is not True:
            failed.add("e2ee")
        route = row["route"]
        require(route in ("direct", "relay", "mailbox"), "missing delivery route")
        expected = {"wifi_direct": "direct", "mobile_direct": "direct",
                    "relay": "relay", "offline": "mailbox"}.get(case)
        if expected and route != expected:
            failed.add("route." + case)
        display.append(duration(row["display_us"]))
        if row["ack_us"] is not None:
            duration(row["ack_us"])
            confirmed += 1
        else:
            failed.add("unconfirmed")
        if "reconnect_us" in row:
            reconnect.append(duration(row["reconnect_us"]))
        if case == "locked":
            if row["push_us"] is None or duration(row["push_us"]) >= duration(row["unlock_us"]):
                failed.add("locked_push")
        if case == "offline":
            if duration(row["offline_us"]) < DAY or (row["ack_us"] is not None
                                                     and row["ack_us"] < row["offline_us"]):
                failed.add("offline")
        arrivals = received.get(label)
        if not arrivals:
            continue
        elapsed = min(arrivals)
        if case == "offline" and elapsed < row["offline_us"]:
            failed.add("offline")
        if case == "locked" and elapsed < duration(row["unlock_us"]):
            failed.add("locked_visibility")
        by_case[case].append(elapsed)
    if max(display) > 50_000:
        failed.add("local_display")
    if max(reconnect) > 2_000_000:
        failed.add("reconnect")
    summary = {key: describe(by_case[key]) for key in COUNTS}
    for case in ONLINE:
        sample = summary[case]
        if sample["n"] != COUNTS[case] or sample["median_ms"] > 200 or sample["p95_ms"] > 1000:
            failed.add("delivery." + case)
    return dict(failed=sorted(failed), chat_open=describe(opens), display=describe(display),
                frame_intervals=describe(frames), fps=round(len(frames) * 1_000_000 / sum(frames), 2),
                target_hz=hz, slow_frames=slow, reconnect=describe(reconnect), online_and_faults=summary,
                sent=len(accepted), confirmed=confirmed, missing=missing, lost_after_restart=lost,
                duplicates=duplicates, duplicates_after_restart=disk_duplicates)


def evaluate(raw, expected=None):
    doc = data(raw)
    exact(doc, ("schema", "phones", *BINDINGS))
    require(type(doc["schema"]) is int and doc["schema"] == 1, "wrong schema")
    require(type(doc["build_number"]) is str and re.fullmatch(r"[1-9][0-9]{0,17}", doc["build_number"])
            and type(doc["version"]) is str and re.fullmatch(r"[0-9]+(?:\.[0-9]+){1,2}", doc["version"]),
            "invalid version or build")
    digest(doc["source_manifest_sha256"])
    digest(doc["network_sha256"])
    if expected is not None:
        require(all(doc[k] == expected.get(k) for k in BINDINGS), "measurement belongs to another build or network")
    exact(doc["phones"], MODELS)
    a, b = [doc["phones"][model] for model in MODELS]
    intake(a)
    intake(b)
    require(a["capture_sha256"] != b["capture_sha256"], "independent device traces required")
    directions = {MODELS[0]: score(a, b, 60), MODELS[1]: score(b, a, 120)}
    return dict(schema=1, production_ready=False, device_quality_sha256=hashlib.sha256(raw).hexdigest(),
                measurement_thresholds_met=all(not item["failed"] for item in directions.values()),
                bound_to_candidate=expected is not None, by_sender=directions)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    group = parser.add_mutually_exclusive_group(required=True)
    group.add_argument("--plan", action="store_true", help="print an empty schedule, never accepted as evidence")
    group.add_argument("--check", type=Path)
    opts = parser.parse_args()
    if opts.plan:
        print(json.dumps(plan(), indent=2))
        return 0
    try:
        path = opts.check
        require(not path.is_symlink() and path.is_file() and path.stat().st_size <= LIMIT, "invalid file")
        with path.open("rb") as inp:
            result = evaluate(inp.read(LIMIT + 1))
        print(json.dumps(result, sort_keys=True, indent=2))
        return 0 if result["measurement_thresholds_met"] else 2
    except (ValueError, TypeError, OSError, RecursionError) as exc:
        print("BLOCKED: " + (str(exc) if isinstance(exc, Invalid) else "malformed device capture"), file=sys.stderr)
        return 2


if __name__ == "__main__":
    raise SystemExit(main())
