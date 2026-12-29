"""Score ten consented, anonymous first-use observations without collecting messages."""
import argparse
import csv
import json
import re
from statistics import median

FIELDS = ("trial", "actions", "received_ms", "assisted")


def score(stream):
    reader = csv.DictReader(stream, strict=True)
    if tuple(reader.fieldnames or ()) != FIELDS:
        raise ValueError("Use exactly trial,actions,received_ms,assisted")
    trials = set()
    quick = []
    delivered = []
    successes = []
    for row in reader:
        if set(row) != set(FIELDS) or any(v is None for v in row.values()):
            raise ValueError("Malformed row")
        if not re.fullmatch(r"[1-9]|10", row["trial"]) or row["trial"] in trials:
            raise ValueError("Use unique anonymous trial numbers from 1 to 10")
        trials.add(row["trial"])
        if row["assisted"] not in ("0", "1"):
            raise ValueError("assisted must be 0 or 1")
        if not re.fullmatch(r"(?:[1-9][0-9]{0,2})?", row["actions"]):
            raise ValueError("actions must be a count or empty if chats were never reached")
        if not re.fullmatch(r"(?:[1-9][0-9]{0,8})?", row["received_ms"]):
            raise ValueError("received_ms must be a duration or empty on failure")
        if not row["actions"] and row["received_ms"]:
            raise ValueError("Missing actions for delivered message")
        unassisted = row["assisted"] == "0"
        quick.append(unassisted and bool(row["actions"]) and int(row["actions"]) <= 3)
        if row["received_ms"]:
            delivered.append(int(row["received_ms"]))
            successes.append(unassisted and delivered[-1] <= 60000)
    if len(trials) != 10:
        raise ValueError("Include all ten trials, including incomplete attempts")
    return dict(trials=10, reached_chats_in_three=sum(quick), delivered=len(delivered),
                median_delivered_ms=median(delivered) if delivered else None,
                unassisted_within_minute=sum(successes), first_message_target_met=sum(successes) >= 9)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("observations", type=argparse.FileType("r", encoding="utf-8-sig"))
    args = parser.parse_args()
    try:
        report = score(args.observations)
    except (csv.Error, ValueError, OSError):
        parser.error("Invalid observation table. See qa/NativeExperience/README.md")
    print(json.dumps(report, indent=2))
    raise SystemExit(0 if report["first_message_target_met"] else 1)
