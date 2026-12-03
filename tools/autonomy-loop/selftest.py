"""Synthetic collector and verifier checks, invoked by the two command entry points."""

from copy import deepcopy
import json
from pathlib import Path
import tempfile
from unittest.mock import patch

import collect
import verify


def check(condition, name):
    if not condition:
        raise AssertionError(name)


def refuses(function, reason):
    try:
        function()
    except ValueError as error:
        check(reason in str(error), f"expected {reason!r}, got {error!r}")
    else:
        raise AssertionError(f"accepted invalid input: {reason}")


def fixture():
    source = Path(__file__).parent / "fixtures" / "taskr.json"
    return json.loads(source.read_text(encoding="utf-8"))


def measured(source):
    return collect.measure(
        source["events"], collect.root_map(source["status"]), source["roots"],
        source["hub"], collect.instant(source["start"]), collect.instant(source["end"]),
    )


def collect_test():
    source = fixture()
    report = measured(source)
    asks = {row["id"]: row for row in report["asks"]}
    messages = {row["id"]: row["class"] for row in report["messages"]}
    check({key: ask["outcome"] for key, ask in asks.items()} == {
        100: "other_option", 103: "own_words", 108: "open", 109: "withdrawn", 116: "own_words",
    }, "owner ask window, withdrawal and supersession")
    check(asks[100]["answer_seconds"] == 240 and asks[116]["answer_seconds"] == 60,
          "first-answer latency and six-hour follow-up")
    check(asks[100]["blocking"] and asks[100]["kind"] == "technical", "structured ask and kind")
    check(messages == {101: "instruction", 102: "restatement", 106: "delivery",
                       107: "restatement", 114: "status"}, "peer filtering and message classes")
    check([signal["type"] for signal in report["signals"]] == ["owner_reversal", "revert"],
          "detect reversals and explicit reverts")
    check(report["tallies"]["by_kind"]["technical"]["override_rate"] == 1, "override denominator")
    check(report["tallies"]["owner_asks"]["answer_seconds_p90"] == 240, "nearest-rank p90")
    extra = deepcopy(source)
    extra["events"].append({
        "id": 120, "task_id": 20, "recipient_task_id": source["hub"], "kind": "message",
        "created_at": "2026-01-05T00:02:30Z", "summary": "MERGE-READY for example.com #49",
    })
    check(measured(extra)["tallies"]["hub_messages"]["to_hub"]["ask_request"] == 1,
          "match a lead request to a later hub ask")
    extra["events"].extend([
        {"id": 121, "task_id": 20, "recipient_task_id": 10, "kind": "message",
         "created_at": "2026-01-05T00:20:00Z", "summary": "Example hourly 00:20Z. Fixture updated."},
        {"id": 122, "task_id": 20, "recipient_task_id": 10, "kind": "message",
         "created_at": "2026-01-05T00:21:00Z", "summary": "Example 00:21Z re 101: fixture is ready."},
        {"id": 123, "task_id": 10, "recipient_task_id": 20, "kind": "message",
         "created_at": "2026-01-05T00:22:00Z", "summary": "Hub -> 20 00:22Z: Hub 10:122: Please run the test."},
        {"id": 124, "task_id": 20, "recipient_task_id": 10, "kind": "message",
         "created_at": "2026-01-05T00:23:00Z", "summary": "00:23Z Example re 101: fixture updated."},
    ])
    routed = {row["id"]: row["class"] for row in measured(extra)["messages"] if row["id"] >= 121}
    check(routed == {121: "status", 122: "status", 123: "instruction", 124: "status"},
          "routed message prefixes")

    events = {row["id"]: row for row in source["events"]}
    ask, answer = events[100], events[104]
    check(collect.outcome(ask, answer) == "recommended", "keyed recommendation with note")
    check(collect.outcome(ask, {"summary": "B: something else"}) == "own_words", "free text with key")
    check(collect.outcome(ask, {"summary": "Other: defer"}) == "own_words", "explicit free text")
    deep = deepcopy(ask)
    deep["data"]["question"]["multiSelect"] = True
    check(collect.outcome(deep, {"summary": "A: Keep current; B: Add the flag"}) == "recommended",
          "multi-select serialized picks")
    check(collect.outcome(ask, {"summary": "B: Add the flag"}) == "recommended", "keyed choice")
    deep["data"]["question"]["options"][1]["label"] = "Hold: review; then ship — safely"
    check(collect.outcome(deep, {"summary": "B: Hold: review; then ship — safely — note"}) ==
          "recommended", "punctuation inside option labels")

    calls = []
    expanded_status = source["status"] + [{"id": 22, "parent_id": 20}]
    roots = collect.root_map(expanded_status)
    owner_rows = [row for row in source["events"] if collect.owner_ask(row)] + source["owner_asks_extra"]
    logs = source["events"] + [source["answer_extra"], {
        "id": 142, "task_id": 22, "kind": "note", "record": "event",
        "created_at": "2026-01-12T00:01:00Z", "summary": "New lane after status read.",
    }]

    def read(*args):
        calls.append(args)
        if args == ("status", "--all"):
            return source["status"] if calls.count(args) == 1 else expanded_status
        if args == ("asks", "--owner", "--all", "--limit", 0):
            return owner_rows
        command, root, *_ = args
        check(command == "log" and root in (10, 20, 30), "read-only selected taskr calls")
        if "--since" in args:
            check("--tree" not in args, "read the filing task for cross-root answers")
            return [row for row in logs if row["id"] > args[-1] and root in
                    (row["task_id"], row.get("recipient_task_id"))][:2]
        rows = [row for row in logs
                if root in (roots[row["task_id"]], roots.get(row.get("recipient_task_id")))]
        if "--before" in args:
            rows = [row for row in rows if row["id"] < args[-1]]
        return rows[-2:]  # Installed taskr JSON reads can omit the pagination trailer.

    start, end = collect.instant(source["start"]), collect.instant(source["end"])
    inbox_fixture = Path(__file__).parent / "fixtures" / "inbox.jsonl"
    with patch.object(collect, "PAGE_SIZE", 2):
        paged = collect.collect(start, end, source["hub"], source["roots"], read, inbox_fixture)
    check(paged["messages"] == report["messages"]
          and ("log", 20, "--tree", "--limit", 2, "--before", 119) in calls,
          "page full JSON log without a trailer and deduplicate overlapping traffic")
    check(calls.count(("status", "--all")) == 2, "refresh task IDs created during collection")
    other_ask = paged["asks"][-1]
    check(other_ask["id"] == 140 and other_ask["outcome"] == "recommended" and
          other_ask["answer_seconds"] == 300, "owner asks JSON outside selected traffic roots")
    check(paged["tallies"]["by_root"]["30"]["asks"]["asks"] == 1, "preserve all-roots split")
    check(paged["tallies"]["owner_asks_by_utc_day"]["2026-01-07"] == 0, "include zero-ask days")
    inbox = paged["owner_inbox"]
    check(sum(inbox["by_utc_day"].values()) == 4 and inbox["by_utc_day"]["2026-01-07"] == 1,
          "Inbox interval boundaries and timezone conversion")
    check(inbox["by_track"]["example"]["2026-01-05"] == 2 and
          inbox["by_track"]["untracked"]["2026-01-11"] == 1, "Inbox track counts")
    after = deepcopy(paged)
    after.update(start=paged["end"], end="2026-01-19T00:00:00Z")
    after["tallies"]["owner_asks_by_utc_day"] = {"2026-01-12": 40}
    after["owner_inbox"]["by_utc_day"] = {"2026-01-12": 90}
    trial = collect.compare(paged, after)["trial"]
    owner_asks, owner_inbox = trial["owner_asks"], trial["owner_inbox_messages"]
    check(owner_asks["before_daily_mean"] == 6 / 7 and owner_asks["after_daily_mean"] == 40 / 7 and
          owner_asks["baseline_per_day"] == 172 and owner_asks["verdict"] == "MISSED", "ask trial verdict")
    check(owner_inbox["before_daily_mean"] == 4 / 7 and owner_inbox["after_daily_mean"] == 90 / 7 and
          owner_inbox["baseline_per_day"] == 267 and owner_inbox["verdict"] == "STOP", "Inbox stop day")
    check(collect.trial_metric({}, {"day": 59}, 1, collect.TRIAL_LIMITS["owner_inbox_messages"])
          ["verdict"] == "MET", "below Inbox target")
    check(collect.trial_metric({}, {"day": 60}, 1, collect.TRIAL_LIMITS["owner_asks"])
          ["verdict"] == "STOP", "ask stop boundary")
    check(collect.trial_metric({}, None, 1, collect.TRIAL_LIMITS["owner_inbox_messages"])
          ["verdict"] is None, "missing Inbox data does not become zero messages")
    refuses(lambda: collect.compare(report, report), "adjacent windows")


def claim(kind, action, facts, event_id, quote):
    return {
        "kind": kind, "action": action, "facts": dict(facts),
        "quotes": [{"event_id": event_id, "text": quote}],
        "rule_text": f"The lead decides {kind} for the example.com campaign and records the evidence.",
    }


def verify_test():
    report = measured(fixture())
    labelled = verify.labels(report, [[
        {"ask_id": 108, "kind": "information", "quote": "Which way"},
        {"ask_id": 108, "kind": "product", "quote": "made up"},
        {"ask_id": 100, "kind": "product", "quote": "Technical choice"},
    ]])
    check(labelled["labels"]["accepted"] == {108: "information"}
          and len(labelled["labels"]["dropped"]) == 2, "drop invalid gather labels")
    conflict = verify.labels(report, [[
        {"ask_id": 108, "kind": "information", "quote": "Which way"},
    ], [{"ask_id": 108, "kind": "product", "quote": "Which way"}]])
    check(not conflict["labels"]["accepted"], "drop conflicting labels")

    prototype = report["asks"][0]
    for index, kind in enumerate(("merge", "product", "review-round", "priority")):
        report["asks"].extend([
            {**prototype, "id": 200 + index * 20 + i, "kind": kind, "outcome": "recommended",
             "question": f"Approve the {kind} option for example.com?"} for i in range(20)
        ])
    # Exactly 95%, followed below by a sensitive refusal mutation.
    report["asks"] = [row for row in report["asks"] if row["id"] != 103]
    asks = {row["id"]: row for row in report["asks"]}
    asks[219]["outcome"] = "other_option"
    asks[116]["kind"] = "unlabelled"
    report["tallies"] = collect.tallies(report)
    rules = {"technical": {"approval_event": 100, "rule_text": "The lead decides technical changes."}}
    kinds = verify.evidence(report, rules, {})
    proposals = [
        claim(kind, "promote", kinds[kind]["facts"], 200 + i * 20, "for example.com")
        for i, kind in enumerate(("merge", "product", "review-round", "priority"))
    ]
    demote = claim("technical", "demote", kinds["technical"]["facts"], 113, "removed the example.com flag")
    demote["rule_text"] = "The owner decides technical changes."
    good = [proposals[0], demote]
    accepted, prior = verify.verify(report, rules, {}, [], good)
    check(accepted == good, "accept verified promotion and demotion")
    refuses(lambda: verify.verify(report, rules, prior, [], good), "unchanged evidence")
    refuses(lambda: verify.verify(report, rules, {}, [], proposals), "more than three")
    for field, value, reason in (
        ("facts", {**good[0]["facts"], "decided": 99}, "numbers do not match"),
        ("quotes", [{"event_id": 200, "text": "absent quote"}], "quote missing"),
        ("quotes", [{"event_id": 220, "text": "for example.com"}], "quote missing"),
    ):
        changed = [{**good[0], field: value}]
        refuses(lambda: verify.verify(report, rules, {}, [], changed), reason)

    changed = deepcopy(report)
    next(row for row in changed["asks"] if row["id"] == 219)["sensitive"] = True
    changed["tallies"] = collect.tallies(changed)
    refuses(lambda: verify.verify(changed, rules, {}, [], good), "not supported")
    changed["asks"] = [row for row in changed["asks"] if row["id"] != 219]
    changed["tallies"] = collect.tallies(changed)
    refuses(lambda: verify.verify(changed, rules, {}, [], good), "not supported")
    changed = {**report, "signals": []}
    refuses(lambda: verify.verify(changed, rules, {}, [], [demote]), "not supported")

    with tempfile.TemporaryDirectory() as temp:
        run = Path(temp)
        stage = run / "2026-W02"
        stage.mkdir()
        (run / "collect.json").write_text(verify.pretty(report), encoding="utf-8")
        (run / "rules.json").write_text(verify.pretty(rules), encoding="utf-8")
        baseline = verify.snapshot(stage, [run])
        (stage / "judge.json").write_text(verify.pretty(good), encoding="utf-8")
        outside = run / "outside-stage"
        outside.write_text("changed", encoding="utf-8")
        refuses(lambda: verify.stage_proposals(stage, baseline), "change outside staging")
        check(not (stage / "verified").exists(), "no output on failed filesystem proof")
        outside.unlink()
        check(verify.stage_proposals(stage, baseline) == 2, "publish two staged ask drafts")
        output = stage / "verified"
        check(good[0]["rule_text"] in (output / "merge.owner-ask.md").read_text(encoding="utf-8"),
              "ask preserves exact rule text")
        refuses(lambda: verify.stage_proposals(stage, baseline), "already has verified output")
        verify.refuse(stage, "merge", 400)
        verify.refuse(stage, "merge", 400)
        rejected = verify.rejected_rows(output / "rejected.tsv")
        check(len(rejected) == 1, "refusal carries forward once")
        refuses(lambda: verify.verify(report, rules, {}, rejected, good), "already refused")
