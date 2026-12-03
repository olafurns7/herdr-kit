#!/usr/bin/env python3
"""Measure owner asks and hub messages using read-only taskr JSON commands."""

import argparse
from collections import Counter, defaultdict
from datetime import datetime, timedelta, timezone
from itertools import combinations
import json
from pathlib import Path
import re
import statistics
import subprocess
import sys

sys.dont_write_bytecode = True

KIND_RULES = [
    ("fleet-policy", r"\b(?:merge (?:freeze|rule|asks|policy)|lane policy|fleet policy|model policy)\b"),
    ("review-round", r"\b(?:(?:another|fifth|sixth|extra) (?:review )?round|(?:review|grant) round|round [2-9])\b"),
    ("merge", r"^(?:[^\w\n]*)(?:merge|enqueue|approve)\b[^\n]*#\d+\b"),
    ("priority", r"\b(?:prioriti[sz]e|reschedule|which (?:campaign|product) first|schedule)\b"),
    ("owner-action", r"\b(?:owner-only|only (?:you|the owner) can)\b"),
    ("technical", r"\b(?:technical (?:choice|option)|within the approved design)\b"),
    ("product", r"\b(?:product direction|user-facing copy|words users see)\b"),
    ("information", r"\b(?:for your information|no decision needed)\b"),
]
KINDS = tuple(kind for kind, _ in KIND_RULES)
RISK = re.compile(
    r"\b(?:money|billing|payments?|pricing|production|prod|(?:user|customer)[- ]facing|"
    r"words users see|(?:public|visible|UI) copy|copy users see)\b", re.I
)
REFERENCES = re.compile(r"\b(?:owner[_ -])?(?:ask|answer)(?:\s+id)?[ #:]*([1-9]\d*)\b", re.I)
BARE_EVENT_IDS = re.compile(r"(?<![#\w])\d{6,}\b")
PRS = re.compile(r"(?:#|\bPR )([1-9]\d*)\b", re.I)
STATUS_PREFIX = re.compile(
    r"^\s*(?:(?:KEY|STATUS|progress|FYI|result|update|validation|receipt)\b|"
    r"done\b|ready\b|re:|re \d+\b)", re.I
)
INSTRUCTION_PREFIX = re.compile(
    r"^\s*(?:please|start|resume|run|use|hold|stop|do|keep|instruction|proceed|continue)\b", re.I
)
HOUR = timedelta(hours=1)
FOLLOWUP = timedelta(hours=6)
PAGE_SIZE = 1000
OUTCOMES = ("recommended", "other_option", "own_words", "withdrawn", "open")
MESSAGE_CLASSES = ("status", "delivery", "restatement", "instruction", "ask_request", "unknown")
REVERT = re.compile(r"^Reverted (" + "|".join(KINDS) + r"): \S", re.I)


def instant(text):
    value = datetime.fromisoformat(text.replace("Z", "+00:00"))
    if value.tzinfo is None:
        raise ValueError(f"timestamp needs a UTC offset: {text}")
    return value.astimezone(timezone.utc)


def timestamp(value):
    return value.isoformat().replace("+00:00", "Z")


def taskr(*args):
    result = subprocess.run(
        ["taskr", "--json", *map(str, args)], check=True,
        stdout=subprocess.PIPE, text=True, encoding="utf-8",
    )
    return [json.loads(line) for line in result.stdout.splitlines() if line]


def root_map(rows):
    parents = {row["id"]: row.get("parent_id") for row in rows if "id" in row}
    roots = {}
    for task in parents:
        root = task
        while parents[root] is not None:
            root = parents[root]
        roots[task] = root
    return roots


def read_log(root, lo, hi, read=taskr):
    """Page backwards by event ID. The trailer tells us whether an older page exists."""
    cursor = []
    while True:
        rows = read("log", root, "--tree", "--limit", PAGE_SIZE, *cursor)
        events = [row for row in rows if row.get("record") == "event"]
        for row in events:
            if lo <= instant(row["created_at"]) < hi:
                yield row
        older = next((row["before"] for row in rows if "older" in row), None)
        if older is None or max(instant(row["created_at"]) for row in events) < lo:
            return
        cursor = ["--before", older]


def owner_ask(event):
    return event["kind"] == "ask" and data(event).get("owner") is True


def data(event):
    return event.get("data") or {}


def event_text(event):
    return event.get("summary") or ""


def question(event):
    return data(event).get("question") or {}


def ask_kind(event):
    prompt = question(event).get("question") or event_text(event).split("\n", 1)[0]
    for kind, pattern in KIND_RULES:
        if re.search(pattern, prompt, re.I):
            return kind
    return "unlabelled"


def picks(event, answer):
    """Match taskr's serialized picks against the actual labels and keys."""
    q = question(event)
    options = q.get("options", [])
    text = event_text(answer).strip()
    keys = [chr(ord("A") + index) for index in range(len(options))]
    rendered = [
        label if label.startswith(f"{key}: ")
        else f"{key}: {label}"
        for key, label in zip(keys, (option["label"] for option in options))
    ]
    max_picks = len(options) if q.get("multiSelect") else min(len(options), 1)
    for count in range(max_picks, 0, -1):
        for selected in combinations(range(len(options)), count):
            choice = "; ".join(rendered[index] for index in selected)
            if text == choice or text.startswith(choice + " — "):
                return selected
    # Some owner answers are recorded verbatim as the exact unkeyed option label.
    matches = tuple(index for index, option in enumerate(options) if text == option["label"])
    return matches if len(matches) == 1 else ()


def outcome(event, answer):
    if answer is None:
        return "open"
    if data(answer).get("withdrawn") is True:
        return "withdrawn"
    selected = picks(event, answer)
    if not selected:
        return "own_words"
    options = question(event)["options"]
    if any(options[index].get("recommended") is True for index in selected):
        return "recommended"
    return "other_option"


def message_class(event, hub, other_root, asks, hub_asks_by_pr, answers, related):
    at = instant(event["created_at"])
    outgoing = event["task_id"] == hub
    body = data(event).get("text") or event_text(event)
    explicit = {int(match) for match in REFERENCES.findall(body)}
    if outgoing:
        ids = explicit | {int(match) for match in BARE_EVENT_IDS.findall(body)}
        matches = {
            answer["id"]: answer
            for ref in ids
            for answer in ([answers[ref]] if ref in answers else related.get(ref, []))
            if answer["id"] in answers and timedelta(0) <= at - instant(answer["created_at"]) <= HOUR
        }
        if matches:
            answer = max(matches.values(), key=lambda row: row["id"])
            if answer["root"] == other_root:
                return "restatement"
            return "delivery"
    else:
        if any(ref in asks and asks[ref]["root"] == other_root and
               instant(asks[ref]["created_at"]) <= at for ref in explicit):
            return "restatement"
        if "MERGE-READY" in body[:160]:
            pr_ids = set(PRS.findall(body[:4000]))
            if any(
                timedelta(0) <= instant(ask["created_at"]) - at <= HOUR
                for pr in pr_ids for ask in hub_asks_by_pr.get(pr, [])
            ):
                return "ask_request"
    if STATUS_PREFIX.match(body):
        return "status"
    if outgoing and INSTRUCTION_PREFIX.match(body):
        return "instruction"
    return "unknown"


def measure(events, roots, selected, hub, start, end):
    selected = set(selected)
    cutoff = end + FOLLOWUP
    events = {row["id"]: {**row, "root": roots[row["task_id"]]} for row in events}
    links = defaultdict(list)
    answers = {}
    asks = {key: row for key, row in events.items() if owner_ask(row)}
    hub_asks_by_pr = defaultdict(list)
    for row in asks.values():
        if row["root"] == hub:
            for pr in set(PRS.findall(event_text(row))):
                hub_asks_by_pr[pr].append(row)
    for row in events.values():
        if row["kind"] == "answer" and (
            data(row).get("owner") is True or row.get("related_event_id") in asks
        ):
            if instant(row["created_at"]) < cutoff:
                links[row["related_event_id"]].append(row)
                if data(row).get("withdrawn") is not True:
                    answers[row["id"]] = row

    def in_window(row):
        return start <= instant(row["created_at"]) < end

    owner_rows, messages, signals = [], [], []
    for row in sorted(events.values(), key=lambda item: item["id"]):
        if not in_window(row):
            continue
        if row["id"] in asks and row["root"] in selected:
            owner_rows.append(ask_row(row, links[row["id"]]))
        if row["kind"] == "message":
            peer = message_peer(row, roots, hub)
            if peer in selected or (hub in selected and peer is not None):
                messages.append({
                    "id": row["id"], "peer_root": peer,
                    "direction": "from_hub" if row["task_id"] == hub else "to_hub",
                    "class": message_class(row, hub, peer, asks, hub_asks_by_pr, answers, links),
                })
        if row["root"] in selected:
            signal = reversal_signal(row, events, asks)
            if signal:
                signals.append(signal)

    report = {
        "schema": 1, "start": timestamp(start), "end": timestamp(end),
        "answer_cutoff": timestamp(cutoff), "roots": sorted(selected), "hub": hub,
        "asks": owner_rows, "messages": messages, "signals": signals,
    }
    report["tallies"] = tallies(report)
    return report


def ask_row(row, linked):
    at = instant(row["created_at"])
    question_text = question(row).get("question") or event_text(row)
    q_texts = [question_text, event_text(row)] + [
        option["label"] for option in question(row).get("options", [])
    ]
    recommended = any(option.get("recommended") is True for option in question(row).get("options", []))
    last = max(linked, key=lambda answer: answer["id"], default=None)
    first = min((answer for answer in linked if data(answer).get("withdrawn") is not True),
                key=lambda answer: answer["id"], default=None)
    bucket = outcome(row, last)
    return {
        "id": row["id"], "root": row["root"], "created_at": row["created_at"],
        "kind": ask_kind(row), "question": question_text, "summary": event_text(row),
        "blocking": data(row).get("blocking") is True, "outcome": bucket,
        "has_recommendation": recommended,
        "sensitive": any(RISK.search(text) for text in [*q_texts, event_text(last) if last else ""]),
        "answer_id": last["id"] if last else None, "answer": event_text(last) if last else "",
        "answer_seconds": round((instant(first["created_at"]) - at).total_seconds(), 3)
        if first and bucket != "withdrawn" else None,
    }


def message_peer(row, roots, hub):
    sender, recipient = row["task_id"], row.get("recipient_task_id")
    other = recipient if sender == hub else sender if recipient == hub else None
    peer = roots.get(other, other)
    return peer if peer != hub else None


def reversal_signal(row, events, asks):
    kind, ref = None, row.get("related_event_id")
    if row["kind"] == "answer" and ref in asks:
        previous = events.get(data(row).get("supersedes_answer_id"))
        ask = asks[ref]
        if (previous and data(row).get("owner") is True and
                data(previous).get("withdrawn") is not True and
                (picks(ask, previous) or event_text(previous).strip()) !=
                (picks(ask, row) or event_text(row).strip())):
            kind = "owner_reversal"
    elif row["kind"] == "revoke":
        kind = "revocation"
    elif row["kind"] in ("note", "decision") and REVERT.match(event_text(row)):
        kind = "revert"

    if kind:
        return {
            "id": row["id"], "type": kind, "root": row["root"], "related_id": ref,
            "kind": REVERT.match(event_text(row))[1].lower() if kind == "revert"
            else ask_kind(asks[ref]) if ref in asks else "unlabelled",
            "text": event_text(row),
        }
    return None


def counts(rows):
    outcomes = Counter(row["outcome"] for row in rows)
    decided = sum(outcomes[item] for item in OUTCOMES[:3])
    recommended = outcomes["recommended"]
    eligible = [row for row in rows if row["has_recommendation"] and row["outcome"] in OUTCOMES[:3]]
    overrides = sum(row["outcome"] != "recommended" for row in eligible)
    times = sorted(row["answer_seconds"] for row in rows if row["answer_seconds"] is not None)
    return {
        "asks": len(rows), "blocking": sum(row["blocking"] for row in rows),
        **{name: outcomes[name] for name in OUTCOMES},
        "decided": decided, "recommendation_acceptance": recommended / decided if decided else None,
        "override_count": overrides, "override_denominator": len(eligible),
        "override_rate": overrides / len(eligible) if eligible else None,
        "sensitive_refusals": sum(
            row["sensitive"] and row["outcome"] in ("other_option", "own_words") for row in rows
        ),
        "answer_seconds_median": statistics.median(times) if times else None,
        "answer_seconds_p90": times[(9 * len(times) - 1) // 10] if times else None,
    }


def tallies(report):
    by_kind, by_root, by_root_kind = defaultdict(list), defaultdict(list), defaultdict(list)
    messages = defaultdict(Counter)
    for row in report["asks"]:
        by_kind[row["kind"]].append(row)
        by_root[row["root"]].append(row)
        by_root_kind[row["root"], row["kind"]].append(row)
    for row in report["messages"]:
        messages[row["peer_root"]][row["direction"], row["class"]] += 1
    return {
        "owner_asks": counts(report["asks"]),
        "by_kind": {kind: counts(rows) for kind, rows in sorted(by_kind.items())},
        "by_root": {
            str(root): {
                "asks": counts(by_root[root]),
                "by_kind": {kind: counts(rows) for (other, kind), rows in sorted(by_root_kind.items())
                            if other == root},
                "by_blocking": {
                    name: counts([row for row in by_root[root] if row["blocking"] == blocking])
                    for name, blocking in (("blocking", True), ("nonblocking", False))
                },
            } for root in report["roots"]
        },
        "hub_messages": {
            direction: {kind: sum(count[direction, kind] for count in messages.values())
                        for kind in MESSAGE_CLASSES}
            for direction in ("from_hub", "to_hub")
        },
        "hub_by_peer": {
            str(root): {
                direction: {kind: counter[direction, kind] for kind in MESSAGE_CLASSES}
                for direction in ("from_hub", "to_hub")
            } for root, counter in sorted(messages.items())
        },
    }


def collect(start, end, hub, requested, read=taskr):
    roots = root_map(read("status", "--all"))
    selected = set(requested) if requested else set(roots.values())
    if not (selected | {hub}) <= set(roots.values()):
        raise ValueError("--hub and --root must be taskr root IDs")
    logs = {
        row["id"]: row for root in sorted(selected | {hub})
        for row in read_log(root, start - HOUR, end + FOLLOWUP, read)
    }
    # A reversal can refer to an ask and an answer from before the measurement window.
    for row in list(logs.values()):
        previous = data(row).get("supersedes_answer_id")
        if row["kind"] != "answer" or not previous or not start <= instant(row["created_at"]) < end:
            continue
        for ref in (previous, row["related_event_id"]):
            if ref not in logs:
                root = roots[row["task_id"]]
                logs.update({
                    event["id"]: event
                    for event in read("log", root, "--tree", "--since", ref - 1, "--before", ref + 1)
                    if event.get("record") == "event" and event["id"] == ref
                })
    return measure(logs.values(), roots, selected, hub, start, end)


def compare(before, after):
    if any(before[key] != after[key] for key in ("schema", "roots", "hub")):
        raise ValueError("trial inputs must have the same schema, roots and hub")
    start = instant(before["start"])
    split = instant(before["end"])
    end = instant(after["end"])
    if split != instant(after["start"]) or not start < split < end or split - start != end - split:
        raise ValueError("trial inputs must cover adjacent windows of equal length")
    return {
        "hub": before["hub"], "roots": before["roots"],
        "before": {key: before[key] for key in ("start", "end", "tallies")},
        "after": {key: after[key] for key in ("start", "end", "tallies")},
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--selftest", action="store_true")
    parser.add_argument("--compare", nargs=2, type=Path, metavar=("BEFORE", "AFTER"))
    parser.add_argument("--hub", type=int)
    parser.add_argument("--root", type=int, action="append", help="repeat to select campaign roots")
    parser.add_argument("--start", help="inclusive timestamp with UTC offset")
    parser.add_argument("--end", help="exclusive timestamp with UTC offset")
    args = parser.parse_args()
    if args.selftest:
        import selftest
        selftest.collect_test()
        print("collect self-test: ok")
        return
    if args.compare:
        before, after = (json.loads(path.read_text(encoding="utf-8")) for path in args.compare)
        print(json.dumps(compare(before, after), indent=2, ensure_ascii=False))
        return
    if not (args.hub and args.start and args.end):
        parser.error("--hub, --start and --end are required")
    start, end = instant(args.start), instant(args.end)
    if start >= end:
        raise ValueError("--start must precede --end")
    print(json.dumps(collect(start, end, args.hub, args.root), indent=2, ensure_ascii=False))


if __name__ == "__main__":
    try:
        main()
    except subprocess.CalledProcessError as error:
        print(f"collect: {error}", file=sys.stderr)
        sys.exit(error.returncode)
    except (OSError, ValueError, KeyError) as error:
        sys.exit(f"collect: {error}")
