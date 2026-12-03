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
    r"^\s*(?:KEY|STATUS|progress|FYI|result|update|validation|receipt|correction|"
    r"done|ready|verified|checked|merged|landed|live check)\b", re.I
)
INSTRUCTION_PREFIX = re.compile(
    r"^\s*(?:please|start|resume|run|use|hold|stop|do|keep|instruction|proceed|continue)\b", re.I
)
ROUTING_PREFIX = re.compile(
    r"^\s*(?:[\w-]+\s+(?:(?:->\s+[\w-]+|\d+)\s+)?)?\d+:\d+(?::\d+)?Z?\b[: ,.]*", re.I
)
REPORT_PREFIX = re.compile(r"^\s*(?:[\w-]+\s+)?(?:hourly\b|re(?=:|\s+\d+\b))", re.I)
HOUR = timedelta(hours=1)
FOLLOWUP = timedelta(hours=6)
PAGE_SIZE = 1000
TRIAL_LIMITS = {"owner_asks": (172, 40, 60), "owner_inbox_messages": (267, 60, 90)}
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


def read_log(task, lo, hi, read=taskr, *, first_ask=None):
    """Page campaign traffic backwards or a single asker's answer history forwards."""
    forward = first_ask is not None
    flag, trailer = ("--since", "next") if forward else ("--before", "before")
    cursor = [flag, first_ask - 1] if forward else []
    scope = [] if forward else ["--tree"]
    while True:
        rows = read("log", task, *scope, "--limit", PAGE_SIZE, *cursor)
        events = [row for row in rows if row.get("record") == "event"]
        page_end = None
        for row in events:
            at = instant(row["created_at"])
            if lo <= at < hi:
                yield row
            page_end = at if page_end is None else max(page_end, at)
        if page_end is None or (page_end >= hi if forward else page_end < lo):
            return
        next_id = next((row[trailer] for row in rows if trailer in row), None)
        # Some taskr JSON builds omit the trailer even when they return a full page.
        if next_id is None and len(events) == PAGE_SIZE:
            next_id = (max if forward else min)(row["id"] for row in events)
        if next_id is None:
            return
        cursor = [flag, next_id]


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
    original = data(event).get("text") or event_text(event)
    body = ROUTING_PREFIX.sub("", original, count=1)
    body = ROUTING_PREFIX.sub("", body, count=1)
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
    if REPORT_PREFIX.match(body) or STATUS_PREFIX.match(body):
        return "status"
    if outgoing and INSTRUCTION_PREFIX.match(body):
        return "instruction"
    return "unknown"


def measure(events, roots, selected, hub, start, end, owner_ids=None):
    selected = set(selected)
    cutoff = end + FOLLOWUP
    events = {row["id"]: {**row, "root": roots[row["task_id"]]} for row in events}
    links = defaultdict(list)
    answers = {}
    asks = {key: row for key, row in events.items() if owner_ask(row)}
    if owner_ids is None:
        owner_ids = asks.keys()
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
        if row["id"] in owner_ids:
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
        "asks": owner_rows, "messages": messages, "signals": signals, "owner_inbox": None,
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
    dates = utc_days(instant(report["start"]), instant(report["end"]))
    by_day = Counter(instant(row["created_at"]).date().isoformat() for row in report["asks"])
    return {
        "owner_asks": counts(report["asks"]),
        "owner_asks_by_utc_day": {day: by_day[day] for day in dates},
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
            } for root in sorted(by_root.keys() | set(report["roots"]))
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


def collect(start, end, hub, requested, read=taskr, inbox_log=None):
    collected_at = datetime.now(timezone.utc)
    cutoff = min(end + FOLLOWUP, collected_at)
    owner_rows = {
        row["id"]: row for row in read("asks", "--owner", "--all", "--limit", 0)
        if start - HOUR <= instant(row["created_at"]) < cutoff
    }
    roots = root_map(read("status", "--all"))
    selected = set(requested) if requested else set(roots.values())
    if not (selected | {hub}) <= set(roots.values()):
        raise ValueError("--hub and --root must be taskr root IDs")
    logs = {
        row["id"]: row for root in sorted(selected)
        for row in read_log(root, start - HOUR, cutoff, read)
    }
    # Each answer is written on the task that filed the ask. Read only the
    # relevant part of those tasks' logs when their campaign traffic is excluded.
    first_asks = {}
    for row in owner_rows.values():
        task = row["task_id"]
        if roots[task] not in selected:
            first_asks[task] = min(row["id"], first_asks.get(task, row["id"]))
    logs.update({
        row["id"]: row for task, first in first_asks.items()
        for row in read_log(task, start - HOUR, cutoff, read, first_ask=first)
        if row["kind"] == "answer"
    })
    logs.update(owner_rows)
    tasks_seen = {row["task_id"] for row in logs.values()}
    tasks_seen.update(row["recipient_task_id"] for row in logs.values()
                      if row["kind"] == "message" and row.get("recipient_task_id"))
    if tasks_seen - roots.keys():
        # A lane can be registered after the initial status read, while logs are paging.
        roots = root_map(read("status", "--all"))
    missing = tasks_seen - roots.keys()
    if missing:
        raise ValueError(f"taskr status is missing log tasks: {sorted(missing)}")
    # A reversal can refer to an ask and an answer from before the measurement window.
    for row in list(logs.values()):
        previous = data(row).get("supersedes_answer_id")
        if (row["kind"] != "answer" or not previous or roots[row["task_id"]] not in selected
                or not start <= instant(row["created_at"]) < end):
            continue
        for ref in (previous, row["related_event_id"]):
            if ref not in logs:
                root = roots[row["task_id"]]
                logs.update({
                    event["id"]: event
                    for event in read("log", root, "--tree", "--since", ref - 1, "--before", ref + 1)
                    if event.get("record") == "event" and event["id"] == ref
                })
    report = measure(logs.values(), roots, selected, hub, start, end, owner_rows.keys())
    report["collected_at"] = timestamp(collected_at)
    if inbox_log is not None:
        report["owner_inbox"] = inbox_counts(inbox_log, start, end, collected_at=collected_at)
    return report


def utc_days(start, end):
    day = start.replace(hour=0, minute=0, second=0, microsecond=0)
    days = []
    while day < end:
        days.append(day.date().isoformat())
        day += timedelta(days=1)
    return days


def inbox_counts(paths, start, end, *, collected_at=None):
    if isinstance(paths, Path):
        paths = [paths]
    dates = utc_days(start, end)
    count_until = min(end, collected_at) if collected_at is not None else end
    daily = Counter()
    tracks = defaultdict(Counter)
    line_count, first, last = 0, None, None
    for path in paths:
        with path.open(encoding="utf-8") as lines:
            for line_no, line in enumerate(lines, 1):
                try:
                    row = json.loads(line)
                    at = instant(row["time"])
                    track = row.get("track")
                except (ValueError, KeyError, TypeError, AttributeError) as error:
                    raise ValueError(f"{path.name}:{line_no}: invalid Inbox line ({error})") from error
                line_count += 1
                first = min(first, at) if first is not None else at
                last = max(last, at) if last is not None else at
                if start <= at < count_until:
                    day = at.date().isoformat()
                    daily[day] += 1
                    tracks[str(track) if track is not None else "untracked"][day] += 1
    return {
        "line_count": line_count,
        "first_time": timestamp(first) if first is not None else None,
        "last_time": timestamp(last) if last is not None else None,
        "by_utc_day": {day: daily[day] for day in dates},
        "by_track": {track: {day: counts[day] for day in dates}
                     for track, counts in sorted(tracks.items())},
    }


def trial_metric(before, after, duration_days, limits, *, elapsed_days=None):
    baseline, target, stop = limits
    after_days = duration_days if elapsed_days is None else elapsed_days
    before_mean = sum(before.values()) / duration_days if before is not None else None
    after_mean = sum(after.values()) / after_days if after is not None and after_days else None
    stop_days = [day for day, count in (after or {}).items() if count >= stop]
    missed_days = [day for day, count in (after or {}).items() if count >= target]
    verdict = None
    if after is not None:
        verdict = "MET" if elapsed_days is None else "PENDING"
    if after_mean is not None:
        if after_mean >= stop or stop_days:
            verdict = "STOP"
        elif after_mean >= target or missed_days:
            verdict = "MISSED"
    return {
        "baseline_per_day": baseline, "target_under_per_day": target, "stop_at_per_day": stop,
        "before_daily_mean": before_mean, "after_daily_mean": after_mean,
        "verdict": verdict, "missed_target_utc_days": missed_days, "stop_utc_days": stop_days,
    }


def trial_window(report, start, observed_end):
    days = set(utc_days(start, observed_end))
    tallies = dict(report["tallies"])
    if "owner_asks_by_utc_day" not in tallies:
        raise ValueError("recollect both windows with this version to get all-roots daily asks")

    def observed(counts):
        return {day: count for day, count in counts.items() if day in days}

    tallies["owner_asks_by_utc_day"] = observed(tallies["owner_asks_by_utc_day"])
    inbox = report.get("owner_inbox")
    if inbox is not None:
        inbox = {
            **inbox, "by_utc_day": observed(inbox["by_utc_day"]),
            "by_track": {track: observed(counts) for track, counts in inbox["by_track"].items()},
        }
    return {
        "start": report["start"], "end": report["end"], "collected_at": report.get("collected_at"),
        "tallies": tallies, "owner_inbox": inbox,
    }


def inbox_span(inbox, start, end):
    fields = ("line_count", "first_time", "last_time")
    if inbox is None or any(key not in inbox for key in fields):
        return None
    return {
        **{key: inbox[key] for key in fields},
        "covers_window": bool(
            inbox["line_count"] and instant(inbox["first_time"]) <= start
            and instant(inbox["last_time"]) >= end
        ),
    }


def compare(before, after):
    if any(before[key] != after[key] for key in ("schema", "roots", "hub")):
        raise ValueError("trial inputs must have the same schema, roots and hub")
    start = instant(before["start"])
    split = instant(before["end"])
    after_start = instant(after["start"])
    end = instant(after["end"])
    if any(at != at.replace(hour=0, minute=0, second=0, microsecond=0)
           for at in (start, split, after_start, end)):
        raise ValueError("trial window bounds must be at 00:00 UTC")
    if split != after_start or not start < split < end or split - start != end - split:
        raise ValueError("trial inputs must cover adjacent windows of equal length")
    if "collected_at" not in after:
        raise ValueError("recollect the after window with this version to record collected_at")
    collected_at = instant(after["collected_at"])
    observed_end = max(split, min(end, collected_at))
    duration_days = (split - start) / timedelta(days=1)
    elapsed_days = (observed_end - split) / timedelta(days=1) if collected_at < end else None
    before_window = trial_window(before, start, split)
    after_window = trial_window(after, split, observed_end)
    before_inbox, after_inbox = before_window["owner_inbox"], after_window["owner_inbox"]
    before_span = inbox_span(before_inbox, start, split)
    after_span = inbox_span(after_inbox, split, observed_end)
    inbox = trial_metric(
        before_inbox["by_utc_day"] if before_span and before_span["covers_window"] else None,
        after_inbox["by_utc_day"] if after_span and after_span["covers_window"] else None,
        duration_days, TRIAL_LIMITS["owner_inbox_messages"], elapsed_days=elapsed_days,
    )
    inbox.update(before_log_span=before_span, after_log_span=after_span)
    return {
        "hub": before["hub"], "roots": before["roots"],
        "before": before_window, "after": after_window,
        "trial": {
            "owner_asks": trial_metric(
                before_window["tallies"]["owner_asks_by_utc_day"],
                after_window["tallies"]["owner_asks_by_utc_day"],
                duration_days, TRIAL_LIMITS["owner_asks"], elapsed_days=elapsed_days,
            ),
            "owner_inbox_messages": inbox,
        },
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--selftest", action="store_true")
    parser.add_argument("--compare", nargs=2, type=Path, metavar=("BEFORE", "AFTER"))
    parser.add_argument("--hub", type=int)
    parser.add_argument("--root", type=int, action="append", help="repeat to select hub traffic peers")
    parser.add_argument("--inbox-log", action="append", type=Path,
                        help="optional JSONL of sent owner Inbox messages (repeat for rotated files)")
    parser.add_argument("--start", help="inclusive timestamp with UTC offset")
    parser.add_argument("--end", help="exclusive timestamp with UTC offset")
    args = parser.parse_args()
    if args.selftest:
        import selftest
        selftest.collect_test()
        print("collect self-test: ok")
        return
    if args.compare:
        if args.inbox_log:
            parser.error("--inbox-log belongs on each collection command")
        before, after = (json.loads(path.read_text(encoding="utf-8")) for path in args.compare)
        print(json.dumps(compare(before, after), indent=2, ensure_ascii=False))
        return
    if not (args.hub and args.start and args.end):
        parser.error("--hub, --start and --end are required")
    start, end = instant(args.start), instant(args.end)
    if start >= end:
        raise ValueError("--start must precede --end")
    report = collect(start, end, args.hub, args.root, inbox_log=args.inbox_log)
    print(json.dumps(report, indent=2, ensure_ascii=False))


if __name__ == "__main__":
    try:
        main()
    except subprocess.CalledProcessError as error:
        print(f"collect: {error}", file=sys.stderr)
        sys.exit(error.returncode)
    except (OSError, ValueError, KeyError) as error:
        sys.exit(f"collect: {error}")
