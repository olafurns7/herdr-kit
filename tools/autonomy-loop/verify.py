#!/usr/bin/env python3
"""Check evidence and stage decision-table proposals for the owner."""

import argparse
from collections import defaultdict
import csv
from datetime import timedelta
import hashlib
import io
import json
from pathlib import Path
import stat
import sys
import tempfile

sys.dont_write_bytecode = True

import collect

MAX_PROPOSALS = 3
REJECT_COLUMNS = ("kind", "action", "rule_sha256", "owner_event")
CHECKOUT = Path(__file__).resolve().parents[2]


def load(path):
    return json.loads(path.read_text(encoding="utf-8"))


def encode(value):
    return json.dumps(value, ensure_ascii=False, sort_keys=True)


def pretty(value):
    return json.dumps(value, ensure_ascii=False, indent=2, sort_keys=True) + "\n"


def digest(value):
    return hashlib.sha256(value.encode("utf-8")).hexdigest()


def snapshot(stage, watch):
    """Fingerprint filesystem contents and modes outside the staging directory."""
    stage = stage.resolve(strict=True)
    records = {}

    def visit(path):
        if path == stage:
            return
        key = str(path)
        try:
            mode = path.lstat().st_mode
        except FileNotFoundError:
            records[key] = ["absent"]
            return
        if stat.S_ISLNK(mode):
            records[key] = ["link", str(path.readlink())]
        elif stat.S_ISREG(mode):
            hashed = hashlib.sha256()
            with path.open("rb") as source:
                for block in iter(lambda: source.read(1 << 20), b""):
                    hashed.update(block)
            records[key] = ["file", mode, hashed.hexdigest()]
        elif stat.S_ISDIR(mode):
            records[key] = ["directory", mode]
            for child in sorted(path.iterdir()):
                if child.name != ".git" or child.is_symlink() or not child.is_dir():
                    visit(child)
        else:
            records[key] = ["special", mode]

    paths = sorted({str(path.resolve(strict=True)) for path in watch})
    for path in paths:
        visit(Path(path))
    return {"stage": str(stage), "watch": paths, "paths": records}


def check_snapshot(stage, before):
    stage = stage.resolve(strict=True)
    if str(stage) != before["stage"]:
        raise ValueError("snapshot belongs to another staging folder")
    if not {str(CHECKOUT), str(stage.parent)} <= set(before["watch"]):
        raise ValueError("snapshot must watch the checkout root and run directory")
    after = snapshot(stage, map(Path, before["watch"]))
    if before["paths"] != after["paths"]:
        changed = sorted(
            path for path in before["paths"].keys() | after["paths"].keys()
            if before["paths"].get(path) != after["paths"].get(path)
        )
        raise ValueError("change outside staging: " + ", ".join(changed[:10]))


def quoted(quote, text):
    return (isinstance(quote, str) and bool(quote.strip())
            and len(quote) >= min(12, len(text)) and quote in text)


def labels(report, submissions):
    asks = {row["id"]: row for row in report["asks"]}
    choices = defaultdict(set)
    dropped = []
    for index, rows in enumerate(submissions, 1):
        if not isinstance(rows, list):
            dropped.append({"lane": index, "reason": "labels must be a list"})
            continue
        for row in rows:
            if not isinstance(row, dict):
                dropped.append({"lane": index, "reason": "invalid label"})
                continue
            ask_id = row.get("ask_id")
            ask = asks.get(ask_id) if type(ask_id) is int else None
            kind = row.get("kind")
            if (
                ask and ask["kind"] == "unlabelled" and kind in collect.KINDS
                and quoted(row.get("quote"), ask["question"])
            ):
                choices[ask["id"]].add(kind)
            else:
                dropped.append({"lane": index, "ask_id": ask_id, "reason": "invalid label"})
    accepted = {key: next(iter(kinds)) for key, kinds in choices.items() if len(kinds) == 1}
    dropped.extend({"ask_id": key, "reason": "conflicting labels"} for key in sorted(choices)
                   if len(choices[key]) > 1)
    report = {
        **report, "asks": [{**row, "kind": accepted.get(row["id"], row["kind"])}
                           for row in report["asks"]],
        "labels": {"accepted": accepted, "dropped": dropped},
    }
    report["tallies"] = collect.tallies(report)
    return report


def iso_week(report):
    start, end = collect.instant(report["start"]), collect.instant(report["end"])
    if (start.weekday() != 0 or start != start.replace(hour=0, minute=0, second=0, microsecond=0)
            or end - start != timedelta(days=7)):
        raise ValueError("staging requires a complete UTC week (Monday to Monday)")
    year, week, _ = start.isocalendar()
    return f"{year}-W{week:02d}"


def rejected_rows(path):
    if not path.exists():
        return []
    with path.open(encoding="utf-8", newline="") as source:
        reader = csv.DictReader(source, delimiter="\t")
        if tuple(reader.fieldnames or ()) != REJECT_COLUMNS:
            raise ValueError("unexpected rejected.tsv columns")
        return list(reader)


def rejected_text(rows):
    out = io.StringIO(newline="")
    writer = csv.DictWriter(out, REJECT_COLUMNS, delimiter="\t", lineterminator="\n")
    writer.writeheader()
    writer.writerows(rows)
    return out.getvalue()


def evidence(report, rules, previous):
    kinds = {}
    labelled = {row["id"]: row["kind"] for row in report["asks"]}
    for kind in collect.KINDS:
        rule = rules.get(kind)
        events = [
            row for row in report["signals"] if rule and (
                row["type"] in ("owner_reversal", "revert") and
                labelled.get(row["related_id"], row["kind"]) == kind
                or row["type"] in ("owner_reversal", "revocation") and
                row["related_id"] == rule["approval_event"]
            )
        ]
        counts = report["tallies"]["by_kind"].get(kind, collect.counts([]))
        facts = {
            "decided": counts["decided"], "recommended": counts["recommended"],
            "sensitive_refusals": counts["sensitive_refusals"],
            "owner_reversals": sum(row["type"] != "revert" for row in events),
            "reverts": sum(row["type"] == "revert" for row in events),
        }
        fingerprint = digest(encode([facts, rule, [row["id"] for row in events]]))
        allowed = ["nothing"]
        if (rule is None and facts["decided"] >= 20
                and facts["recommended"] * 100 >= 95 * facts["decided"]
                and facts["sensitive_refusals"] == 0):
            allowed.append("promote")
        if rule and events:
            allowed.append("demote")
        kinds[kind] = {
            "facts": facts, "rule": rule, "signals": events, "allowed": allowed,
            "fingerprint": fingerprint,
            "unchanged": previous.get(kind, {}).get("fingerprint") == fingerprint,
        }
    return kinds


def check_quotes(row, asks, signals):
    matched = set()
    for quote in row["quotes"]:
        event_id, text = quote["event_id"], quote["text"]
        if type(event_id) is not int:
            raise ValueError(f"{row['kind']}: quote event ID must be an integer")
        if event_id in asks and any(quoted(text, asks[event_id][key]) for key in ("question", "summary")):
            matched.add("ask")
        elif event_id in signals and quoted(text, signals[event_id]):
            matched.add("signal")
        else:
            raise ValueError(f"{row['kind']}: quote missing from ledger event {event_id}")
    needed = {"promote": "ask", "demote": "signal"}.get(row["action"])
    if needed and needed not in matched:
        quote_type = {"ask": "an ask quote", "signal": "a signal quote"}[needed]
        raise ValueError(f"{row['kind']}: {row['action']} requires {quote_type}")


def verify(report, rules, previous, rejected, rows):
    kinds = evidence(report, rules, previous)
    if sum(row.get("action") in ("promote", "demote") for row in rows) > MAX_PROPOSALS:
        raise ValueError("more than three proposals in the week")
    proposals, verdicts, seen = [], dict(previous), set()
    for row in rows:
        kind, action = row["kind"], row["action"]
        if kind not in kinds or kind in seen:
            raise ValueError(f"unknown or duplicate kind: {kind}")
        seen.add(kind)
        item = kinds[kind]
        if item["unchanged"]:
            raise ValueError(f"{kind}: unchanged evidence already has a verdict")
        if action not in item["allowed"]:
            raise ValueError(f"{kind}: action {action} is not supported by the evidence")
        if encode(row["facts"]) != encode(item["facts"]):
            raise ValueError(f"{kind}: numbers do not match collected evidence")
        if row.keys() != {"kind", "action", "facts", "quotes", "rule_text"}:
            raise ValueError(f"{kind}: unexpected verdict fields")
        if type(row["quotes"]) is not list:
            raise ValueError(f"{kind}: quotes must be a list")
        if any(quote.keys() != {"event_id", "text"} for quote in row["quotes"]):
            raise ValueError(f"{kind}: unexpected quote fields")

        asks = {ask["id"]: ask for ask in report["asks"] if ask["kind"] == kind
                and (action != "promote" or ask["outcome"] == "recommended")}
        check_quotes(row, asks, {signal["id"]: signal["text"] for signal in item["signals"]})
        rule_text = row["rule_text"]
        if not isinstance(rule_text, str) or (action == "nothing") != (not rule_text.strip()):
            raise ValueError(f"{kind}: only a proposal has exact rule text")
        if action != "nothing":
            rule_hash = digest(rule_text)
            if any((ref["kind"], ref["action"], ref["rule_sha256"]) == (kind, action, rule_hash)
                   for ref in rejected):
                raise ValueError(f"{kind}: owner already refused this exact rule")
            proposals.append(row)
        verdicts[kind] = {"fingerprint": item["fingerprint"], "action": action}
    return proposals, verdicts


def weekly_inputs(stage):
    top = stage.parent
    report = load(top / "collect.json")
    if report["schema"] != 1:
        raise ValueError("unsupported collect schema")
    week = iso_week(report)
    if stage.name != week:
        raise ValueError(f"use {week} as the staging folder name")
    rules = load(top / "rules.json")
    for kind, rule in rules.items():
        if (kind not in collect.KINDS or set(rule) != {"approval_event", "rule_text"}
                or type(rule["approval_event"]) is not int or rule["approval_event"] < 1
                or not isinstance(rule["rule_text"], str) or not rule["rule_text"].strip()):
            raise ValueError(f"invalid delegated rule: {kind}")
    history = top / "previous.json"
    previous = load(history) if history.exists() else {}
    rejected = rejected_rows(top / "rejected.tsv")
    paths = [top / f"labels-{lane}.json" for lane in range(1, 4)]
    submissions = [load(path) if path.exists() else [] for path in paths]
    labelled = labels(report, submissions)
    return labelled, rules, previous, rejected


def ask_text(row):
    facts = row["facts"]
    return (
        f"Approve the exact decision-table text below to {row['action']} {row['kind']}?\n\n"
        f"{row['rule_text']}\n\n"
        f"Recommendation picked in {facts['recommended']} of {facts['decided']} decided asks. "
        f"{facts['sensitive_refusals']} sensitive refusals, "
        f"{facts['owner_reversals']} owner reversals and {facts['reverts']} reverts.\n\n"
        "Approve this exact text / Hold\n"
    )


def stage_proposals(stage, before):
    check_snapshot(stage, before)
    report, rules, previous, rejected = weekly_inputs(stage)
    proposals, verdicts = verify(report, rules, previous, rejected, load(stage / "judge.json"))
    output = stage / "verified"
    if output.exists() or output.is_symlink():
        raise ValueError("this week already has verified output")
    with tempfile.TemporaryDirectory(dir=stage) as pending:
        work = Path(pending) / "verified"
        work.mkdir()
        (work / "proposals.json").write_text(pretty(proposals), encoding="utf-8")
        (work / "verdicts.json").write_text(pretty(verdicts), encoding="utf-8")
        (work / "rejected.tsv").write_text(rejected_text(rejected), encoding="utf-8")
        (work / "labelled.json").write_text(pretty(report), encoding="utf-8")
        for row in proposals:
            (work / f"{row['kind']}.owner-ask.md").write_text(ask_text(row), encoding="utf-8")
        work.rename(output)
    return len(proposals)


def refuse(stage, kind, event_id):
    output = stage / "verified"
    if output.is_symlink():
        raise ValueError("verified output must be a directory in staging")
    proposal = next((row for row in load(output / "proposals.json") if row["kind"] == kind), None)
    if not proposal or event_id < 1:
        raise ValueError("refusal must name a verified proposal kind and a positive owner event ID")
    rejected = output / "rejected.tsv"
    rows = rejected_rows(rejected)
    row = {
        "kind": kind, "action": proposal["action"], "rule_sha256": digest(proposal["rule_text"]),
        "owner_event": str(event_id),
    }
    if row not in rows:
        rows.append(row)
        with tempfile.TemporaryDirectory(dir=output) as pending:
            new_file = Path(pending) / "rejected.tsv"
            new_file.write_text(rejected_text(rows), encoding="utf-8")
            new_file.replace(rejected)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--selftest", action="store_true")
    commands = parser.add_subparsers(dest="command")
    for name in ("snapshot", "inputs", "stage", "refuse"):
        command = commands.add_parser(name)
        command.add_argument("folder", type=Path)
        if name == "snapshot":
            command.add_argument("--watch", action="append", default=[], type=Path)
        elif name == "stage":
            command.add_argument("--baseline", required=True, type=Path)
        elif name == "refuse":
            command.add_argument("kind", choices=collect.KINDS)
            command.add_argument("owner_event", type=int)
    args = parser.parse_args()
    if args.selftest:
        import selftest
        selftest.verify_test()
        print("verify self-test: ok")
        return
    if not args.command:
        parser.error("choose a command or --selftest")
    if args.folder.is_symlink() or not args.folder.is_dir():
        raise ValueError("staging folder must be an existing directory")
    folder = args.folder.resolve(strict=True)
    if args.command == "snapshot":
        print(pretty(snapshot(folder, [CHECKOUT, folder.parent, *args.watch])), end="")
    elif args.command == "inputs":
        report, rules, previous, rejected = weekly_inputs(folder)
        print(pretty({
            "report": report, "kinds": evidence(report, rules, previous), "rejected": rejected,
        }), end="")
    elif args.command == "stage":
        baseline_path = args.baseline.resolve(strict=True)
        before = load(baseline_path)
        protected = [folder, *(Path(path) for path in before["watch"])]
        if any(path.is_relative_to(root) for root in protected
               for path in (args.baseline.absolute(), baseline_path)):
            raise ValueError("baseline must be outside staging and watched roots")
        count = stage_proposals(folder, before)
        print(f"verified {count} owner proposals")
    else:
        refuse(folder, args.kind, args.owner_event)
        print(f"recorded refusal for {args.kind}")


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, KeyError, TypeError, AttributeError) as error:
        raise SystemExit(f"verify: {error}")
