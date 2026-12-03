# Weekly autonomy review

The lead collects a week's owner asks and hub messages, checks any labels,
and gives one judge the evidence for changes to decision-table rows. The
verifier can stage up to three exact rules as drafts for the owner. Applying a
rule still requires the owner's approval and the normal review or overlay
workflow.

## What carried over from the dream

| Three-night finding | Weekly loop |
| --- | --- |
| Collection by script, read-only Haiku gathering, one Opus judge and script verification finished each night with zero verification failures in roughly 15–20 minutes. | Keep that sequence. Use Haiku only for the unlabelled asks. The lead runs the commands and hands off their outputs. |
| The gather proof dropped 10, 22 and 6 unsupported rows. | Keep the exact quote check before the judge sees the labels. |
| `rejected.tsv` carried refusals forward. Both refusals were caught by the hub when it reviewed the proposed changes. | Keep the refusal log. The verifier checks the week's proposals before producing owner ask drafts. |
| The dream asked the owner to attribute 19–23 lines each night. Its two recorded replies confirmed the pane evidence. | Drop unsupported labels. Reserve owner attention for exact rule changes. |
| The old proof failed on answers beginning with B, C or Other. Night three had 73 affected rows. | Match the ledger's rendered picks to the structured question's option labels and recommendation flag. |
| About 230 old quotes per night were judged “cannot tell” again. | Carry a verdict forward when a kind's decision counts, current rule and reversal or revert evidence are unchanged. |
| The brief grew by hand each night. | Put the promotion and demotion criteria, evidence checks and proposal cap in Python. |

## Collect the evidence

Use Python 3.9 or later and a taskr CLI with JSON reads. Work from a clean
checkout and keep the run directory private. The JSON can contain live ask
and answer text. Choose the hub root ID and dates for the actual run. Owner
asks always come from all roots via `taskr --json asks --owner --all --limit 0`.
The report keeps the split by asking root. Use `--root` once per campaign
when measuring only those campaigns' traffic to and from the hub. For the
weekly review, omit `--root` to include all hub traffic and reversal signals.
Allow time for the CLI to page through the required logs.

This example uses one folder for the measured UTC week. Keep the same location
for each weekly batch so a completed week uses its existing verified output.

```sh
umask 077
run="$HOME/autonomy-loop/runs/2026-W02"
stage="$run/2026-W02"
baseline="$run.baseline.json"
mkdir -p "$stage"
python3 -B tools/autonomy-loop/collect.py --hub 10 \
  --start 2026-01-05T00:00:00Z --end 2026-01-12T00:00:00Z > "$run/collect.json"
```

Asks and messages count from inclusive start to exclusive end. The
collector takes the latest answer before end plus six hours for each ask.
Allow the six hours to elapse before recording comparable results. A
superseding answer replaces the previous decision. Time to answer uses the
first non-withdrawn answer and excludes asks whose final disposition was
withdrawn. The report includes medians and nearest-rank p90s in seconds, with
blocking and nonblocking asks reported separately.

The outcome buckets are recommended option, another option, own words,
withdrawn and open. A structured multi-select that includes the recommended
option counts as recommended. Free-form answers without a recognizable
structured pick count as own words. Promotion uses all decided asks
as its denominator, including unstructured asks answered in the owner's own
words. Override rate divides the count of other options and own words by
decided asks that offered a recommendation.

A hub delivery or restatement matches a recent answer by ask or answer ID.
The outgoing message is a restatement when the recipient is in the asking
root, and a delivery when the answer went to another root. An incoming
message explicitly citing its own filed ask counts as a restatement.
A `MERGE-READY` followed by a hub ask on the same PR within an hour is an ask
request. Status and instruction counts use message prefixes, including
hourly reports and replies after campaign routing headers. Unmatched
messages are reported as unknown. These heuristics can miss unmarked
messages, messages that precede the recorded answer and words passed on
from the owner's pane. The collector has no data on actual work time lost
waiting. Inbox sends come from a separate input during the trial.

A reversal uses a superseding owner answer that changes the previous
selection or free-text decision, or a `revoke` of the recorded approval.
A revert uses an existing ledger note or decision starting with
`Reverted KIND: ` and a description of the completed revert. The collector
has no visibility into unrecorded reverts. The lead can use the trial report
to document any independent revert check separately.

## Label, judge and verify

1. Write `rules.json` beside `collect.json`. Use `{}` when none of the kinds are
   currently delegated. Each entry describes an existing delegation and gives
   the taskr event ID of its approval. For example:

   ```json
   {
     "technical": {
       "approval_event": 123,
       "rule_text": "The lead decides reversible technical choices within the approved design and records the evidence."
     }
   }
   ```

   Copy the last verified `verdicts.json` to `previous.json` and carry the latest
   `rejected.tsv` forward into the same directory. Both inputs are optional for
   the first run.

2. Use the [gather brief](gather.md) for up to three read-only label lanes.
   Give them disjoint sets of unlabelled asks.

3. The lead copies each gather report's JSON into `labels-1.json` through
   `labels-3.json` beside `collect.json`. Capture the baseline after writing
   the labels and before handing off to the judge. Keep the baseline in a
   lead-controlled location outside staging and the watched roots. The
   verifier fingerprints the checkout and run directory, skipping staging
   and Git administrative directories. Pass an extra `--watch PATH` for each
   rule overlay or other authorized workspace path. The verifier resolves
   watch roots and records symlinks it encounters inside those roots. Generate
   the judge input after quote verification.

   ```sh
   python3 -B tools/autonomy-loop/verify.py snapshot "$stage" > "$baseline"
   python3 -B tools/autonomy-loop/verify.py inputs "$stage" > "$stage/judge-input.json"
   ```

4. Give one Opus judge the [judge brief](judge.md) and the verified input. The
   judge writes `judge.json` inside staging. Run the gate and use the owner
   ask drafts only if it succeeds.

   ```sh
   python3 -B tools/autonomy-loop/verify.py stage "$stage" --baseline "$baseline"
   ```

   A successful gate produces `verified/` with one `*.owner-ask.md` per
   proposal, the verified proposal and verdict JSON, labelled measurement,
   and `rejected.tsv`. An owner refusal can be carried forward with the
   already-recorded owner event ID supplied by the lead:

   ```sh
   python3 -B tools/autonomy-loop/verify.py refuse "$stage" technical 456
   ```

   Carry the resulting `verified/rejected.tsv` into the next week. It records
   the refused action and a hash of the exact rule text. The scripts do not
   file an owner ask or write to the ledger.

## Compare a trial

Run `collect.py` with the same hub and owner-selected campaign root for the
seven days before the change and the seven days beginning at the change.
Use adjacent windows of whole UTC days. The trial runs from
`2026-12-08T00:00Z` to `2026-12-15T00:00Z` and uses `2026-12-01T00:00Z`
to `2026-12-08T00:00Z` as its before window.
Pass `--inbox-log PATH` on both collections to count sent owner Inbox messages.
Repeat the flag for rotated files. Each JSONL line contains one message with
an ISO-8601 `time` with an offset and optional `track` and `stream` fields.
The collector counts every in-window line once, breaks out counts by UTC
date and track, and uses `untracked` when a track is absent. It records the
combined line count and earliest and latest message times from the supplied
files.

Use the same labeling strategy on both sides. The compare command checks
root selection and window alignment, then puts both sets of tallies and
trial verdicts in one JSON file.

```sh
python3 -B tools/autonomy-loop/collect.py --compare before.json after.json > trial.json
```

The report shows daily means and the UTC dates that cross each threshold.
The reference baselines are 172 owner asks and 267 owner Inbox messages per
day. A daily mean or any observed UTC date yields `MISSED` at 40 asks or 60
Inbox messages, and `STOP` at 60 asks or 90 Inbox messages. Below those
thresholds, a finished window yields `MET` and an unfinished window yields
`PENDING`. An unfinished after window uses the elapsed time through
`collected_at`, the UTC time when collection started, and lists only
observed dates.

The Inbox verdict includes the log span and coverage for each window. The
after verdict requires a nonempty log with a first timestamp at or before
the start and a last timestamp at or after the observed end. For an
unfinished window, use `collected_at` as the observed end.

Also read owner asks by kind and blocking status, override numerators and
denominators, both directions of hub message traffic by class and p90
answer time. Include the absolute counts, unknown-message share and chosen
windows when reporting the trial.

To automate the cadence, the owner can install a weekly job in their
scheduler that runs the collection command on the previous UTC Monday to
Monday window, after Monday 06:00 UTC. Keep the collection and human-run
staging steps in the same weekly run directory.

## Checks

```sh
python3 -B tools/autonomy-loop/collect.py --selftest
python3 -B tools/autonomy-loop/verify.py --selftest
```
