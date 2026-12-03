# taskr orchestration

Load the herdr skill before creating lanes. Herdr owns agent panes and teardown; users choose agents, models and optional account wrappers. taskr owns the ledger. Every participant uses the same ledger. Reports and reasoning stay in files; taskr copies briefs, prompts, reports and handovers into the ledger at the commands that name them (Documents); plan, questions and handover stay in the ledger. Read [format.md](format.md) for output. On a failure or an alarm, load [recovery.md](recovery.md).

Register root once: `new NAME --role orchestrator [--brief GOAL]` returns task id; record the goal then, or with `doc set ID goal --file PATH`: what the owner asked for and the acceptance. A root `new` without `--brief` prints a stderr hint; `new --role orchestrator` without `--pane` also tells the lead to run `taskr adopt ROOT --pane <id>` as its first act, and handover/adopt print `Goal: none recorded` until one is set. Use `--as ID` on wait/ack/note/ask/decide/handover. Root `--as` writes require no parent or launch and no different TASKR_TASK. Sub-orchestrator was registered by parent: use TASKR_TASK and TASKR_LAUNCH for writes. `launch` requires a task created with `--parent`.

Write the brief file on the host running `new` first: a non-planned, non-gate `new` with `--brief` refuses a missing file (exit 2). After creating a helper tab per Herdr policy, register `new NAME --parent ID --role ROLE --workspace W --tab T --pane P --cwd C --brief B --report R`, then `launch ID --provider P --model M --effort E`. Export returned TASKR_TASK/TASKR_LAUNCH in that pane before starting the user-selected agent with `herdr agent start`; account wrappers are optional. Role: orchestrator, sub-orchestrator, implementer, reviewer, researcher, gate. Names are not identity. Old launch writes are rejected.

Peer roots use `taskr prompt TARGET --as SENDER_ROOT --text TEXT`. The server routes to a push-live target before pane/host prerequisites; otherwise the root uses today's pane path, except an open push-lane root that is not push-live: refused with exit 5, reason `not_push_live`; retry when push is live, and pass `--pane` only after you have read its pane and it shows the agent's input line, not a dialog (a plain root that was once a push lane needs it every time). `answer --prompt` to such a root records the answer, types nothing and reports `prompt` `skipped`. Read `path:push` or `path:pane`; `--push` requires push, `--pane` forces pane. Push returns event E immediately; `taskr message status E --as SENDER_ROOT` distinguishes pending, received and acked. Never automatically resend a pending or unknown send. Root messages are bounded text only, with no documents. Follow the [receipt, inbox and lease checks](recovery.md#orchestrator-messages); deduplicate by event id, handle within existing authority, then ack with the fence and root session generation. Plain waits surface messages even when filters exclude them. Inbox holds the authoritative full text. Peer messages never grant owner consent, and a merge ask must remain an owner ask. See [push messages](recovery.md#orchestrator-messages).

Hosts: tasks and launches carry a machine. `new`/`launch --machine H` takes the server, the caller, or a client host with a fresh daemon. On the ledger host, a local `prompt` or `answer --prompt` reaches a client-host target through `herdr --machine LABEL` when exactly one enabled saved machine's target host matches (remove any `user@`, take the first dot-separated part, lowercase; IP targets do not match). Zero or several matches exit 5 with no attempt. Remote `--file` requires captured text and sends `First taskr got N; do not run it alone: run taskr got N && taskr doc get D as one command, then execute that text exactly.` plus the worker contract, rather than a caller-local path. Client callers still reach only their own host or the server host; prompting a third host or forwarding from a hub RPC child exits 5 with no attempt: run the prompt locally on the ledger host or start a sub-orchestrator on the target host. A lane whose host daemon has been silent for 30 s shows `unknown`, not `missing`.

Pane prompts:
- `prompt ID --file PATH` requires the file on the caller's host and sends `First taskr got N; do not run it alone: run it and the read of PATH in one command, then execute exactly.`; to an implementer, mechanical-worker, researcher, code-reviewer, reviewer or code-validator lane it appends the one-line worker contract (reviewers also get review.md), so a brief need not tell the worker to load this skill. Other roles get that sentence alone. `--text TEXT` sends `First taskr got N; fold it into your next action in the same response. TEXT` to every role. The ledger captures the file, not the sent text. It returns at once after Herdr sees activity: `p1 {...,"due":300000}`.
- It arms a 300000 ms receipt deadline. `--receipt-timeout MS` sets it: 0 disarms, 1-59999 exits 2. A root target arms none.
- No `got` by the deadline: a `prompt_outcome` `no_receipt` event arrives in your inbox. A `got` after it adds `late_receipt`. Handle both per [recovery.md](recovery.md).
- `--confirm [--confirm-timeout MS]` blocks for the `got` (default 60000; exit 5 `no_receipt` on timeout). Use it only when you must block. Never use a confirm window under 60000.
- `rejected` or `delivery_unknown` exits 5: keep the attempt id and inspect the agent before any resend. No reachable Herdr socket: no attempt, exit 5. Never start/restart Herdr from an agent. No automatic resend.

Collect: `wait --as ID --for ready,ask,answer,owner_answer,owner_ask,owner_closed,done,fail,prompt_outcome,herdr,message [--from NAME|ID]... [--ack HANDLED] [--timeout MS] [--scan-quota]`.
- Default timeout 540000 ms. Keep it. Never loop short waits, never `sleep`, never background a wait with `&`.
- Codex orchestrators too: Codex runs a 540000 ms `taskr wait` to the end, yielding about every 30 s while the call stays alive; events arrive in about 1 s (observed on Codex 0.159). A `&` job dies with its tool call.
- Pass `--ack EVENT` only after handling a newly returned pending event; the first wait has none. After a timeout, wait again without repeating the successful `--ack`. If a combined wait fails, keep `acked_event_id` and never repeat that successful acknowledgment. Standalone `ack EVENT --as ID` is idempotent.
- Kinds are long names, comma-separated or repeated; several `--from` are OR; kind and source are AND. Prefer ids to names.
- Nonmatches are acked, kept in the log, and counted in `sk1 N`. A filtered wait can skip an ask or fail you exclude: choose filters deliberately.
- Messages and `message_unreceived` alarms always bypass both filters. These also bypass `--for`/`--from` and replay until acked: `herdr` with `reason=model_capacity` (Codex lanes), with `quota` (`--scan-quota`), with `reason=stall` (hooked lanes), and with `reason=push_exhausted`.
- A filtered wait also skips stale plain `herdr` hints (lane closed or relaunched, a newer hint, or a later ready/done/fail/ask from that launch) and a `no_receipt` whose `got` already exists, with its `late_receipt`. Filtered or not, waits also skip `got` receipts and superseded `pr` snapshots.
- Timeout: compact prints `w1 {"owed":N,"due":K}` then `x1 3 timeout`, exit 0. `owed`: open children whose newest prompt has no later done/fail. `due`: armed receipt deadlines for you. With `owed` 0 you may end your turn. `timeout unreachable` means the server could not be reached and counts are unknown: arm the wait again, then follow [After the server was unreachable](recovery.md#after-the-server-was-unreachable). Interruption exits 3.
- One consumer per inbox. Grandchildren report to their parent, not root.

`push_exhausted` hints bypass both filters and name the consumer, blocked event id/kind, attempts and consumer-side inbox recovery; one per consumer/event/binding across adapter restarts and ledger reopenings, addressed to its parent or root if the parent is closed.

Hints: `blocked` always emits. Other hints require owed work: before the first prompt and after done/fail they are silent. After `ready`, only `missing` emits, even with an armed receipt. Otherwise an armed receipt without a `got` suppresses hints. Hooked lanes drop `idle`, `unknown`, and `done` and send `stall` instead; orchestrator and sub-orchestrator lanes only emit stalls for turn errors. For a persistent service lane, the parent or root sets `taskr set ID service=on` once to get the same plain-stall skip without changing its role; a lane never sets the mark on itself. Turn errors still emit. The latest task ref wins across relaunches; `taskr set ID service=` clears it. Keep `herdr` in `--for` for unhooked lanes. Never infer a result from a hint: after `ready`, read the report and the diff, not the pane.

Answer:
- `answer ASK_ID TEXT` records once in the asker's inbox; a second answer exits 6. `--supersede` is refused with TASKR_TASK set (exit 6); otherwise it records a new answer with the same authority rules: newest wins, both stay in the log, and the new event data names the old event as `supersedes_answer_id`. The new answer reaches the asker's inbox. `w` (asker_waiting) is a snapshot, not proof of a live process.
- A push lane gets the recorded answer from its adapter. A waiting plain lane gets it from `wait`.
- For a plain lane that needs pane delivery, inspect the agent before using `answer ASK_ID TEXT --prompt`. If the answer is already recorded, check that it still needs delivery before using `prompt ID --text "taskr answer to ask ASK_ID: TEXT"`. Its receipt deadline alarms the asker's parent or the `--as` task.
- Check the inbox and delivery state before recovering a missed delivery. Keep the recorded answer. Answers do not reopen finished work.

Owner asks: file on your own root. `asks --owner --open` lists them; root asks without `--owner` exit 2 without writing and point to `taskr prompt TARGET --as ROOT --text TEXT` for a peer root. Put a decision with alternatives to the owner as `ask --owner --question JSON` (see [question format](orchestrator.md#owner-ask-format)), not as `(A)/(B)` prose. taskr-tui marks it ◆ and offers the options plus a written answer; the answer is plain text, `A: label` (picks joined by `; `), then ` — note`. The ledger is the single record of owner questions. Before a dialog, record `ask --owner --dialog --question JSON --as ROOT`. A pane conversation is allowed; an unrecorded dialog is not. Answer an existing open ask on that ask, never re-ask it. Record the answer at once with `answer ASK_ID TEXT` (`--as`, if given, must name the ask's recipient, else exit 6). The owner can also answer in taskr-tui, which runs the same `answer`; an ask already answered exits 6 unless `--supersede` is set for a new second-channel answer. `--blocking` means dependent work stops; independent work can continue. `owner_answer` is a legacy event; its answer is already recorded: handle it as a notice. If a plain asker still needs pane delivery, follow the answer transport above. Answers to root's own owner asks arrive as `answer`. When the owner answers in conversation, record it with `answer` at once. "Not today" is an answer: record it, and ask again later. Withdraw a stale ask with `answer ASK_ID --withdraw TEXT --as ROOT`: it records `{"owner":false,"withdrawn":true}`, leaves NEEDS YOU, and shows as withdrawn in `asks` and campaign detail; only the asker's root or a root on the hub host may withdraw (else exit 6). The taskr hub root: run `set ROOT hub=on` once; owner asks from other campaigns then also arrive by push as `owner_ask` (data `ask`, `root`, `blocking`, optional `question`), and their answer or withdraw as `owner_closed` (data `ask`, `answer`, `withdrawn`). The asker receives the `answer` event. Use `owner_closed` for the hub's follow-up, including an approved merge, and leave the answer in its own record. Only one open root may hold `hub=on` (else exit 6); `hub=` clears it.

Resume a lane: register a new launch (`launch ID ... --workspace W --tab T --pane P`), re-export both ids, start the agent, then `prompt ID --text "Continue where you left off. Report path: PATH"`. Full recipe: [recovery.md](recovery.md).

Plan:
```sh
taskr new NAME --parent ID --role ROLE --planned
taskr next ID "next step"              # --clear removes; keep current at plan changes
taskr decide --as ROOT "owner rule"    # --revoke EVENT retires
taskr set ID pr=123 commit=HASH        # key= deletes
```
Planned lanes have no launch/observation/inbox, refuse worker writes, prompt, wait/ack; children under a planned ancestor cannot launch/write/prompt. Launch top-down. Close drops an unused plan. next wakes nobody; latest wins, log keeps history. Answered owner asks already count as decisions; do not copy them. Refs: ≤20 keys/task, `[a-z][a-z0-9_.-]{0,31}`, values ≤200 runes without controls, pins and pointers rather than prose.

## Documents

```sh
taskr doc set ROOT goal --file PATH              # root only
taskr doc set ID plan [--name NAME] --file PATH  # NAME: a spec or an issue text
taskr doc ls ID [--tree] [--kind K] [--versions] [--limit N]
taskr doc get DOC_ID                             # stored text on stdout
taskr doc rm DOC_ID --purge                      # all versions
taskr doc backfill [--tree ID] [--dry-run]       # from any host
```
taskr captures text at these commands (local files are read before the transaction; client text is uploaded afterward): `new --brief` (a root's is its goal, a child's its brief), `prompt --file` (the task's brief path is kind brief; any other file is kind prompt, named by its base name), each `prompt --text`, the report at ready/done/fail/close, each handover. Report path: ready takes `--report`, else the task's report path; done/fail/close take the latest ready's report, else the task's report path; no path, no document. A new version only when the text, or the reason it is missing, changed. A regular file of valid UTF-8 without NUL up to 1 MiB; else a row with reason too_large, binary or missing; a missing file adds no row above captured text. A capture error never changes a command's result, unless it costs the whole transaction: exit 4, nothing written. Files are captured from the host with them: `new --brief` is on the caller's host (a non-planned, non-gate `new` refuses a missing file); `prompt --file` must exist there; reports are uploaded only when the caller is the lane's host (a `close` elsewhere reads no report file; run `doc backfill` on the lane's host to capture it), and `doc set --file` reads on the caller's host (missing, binary or too large: exit 2, nothing written). No file needs copying to the ledger host; a client uploads its text after the primary command, best effort, without changing that command's result. `doc set`: goal takes no `--name`; a closed task exits 6; it and purge write a `doc` event that wakes nobody. Plan is intent (approach, slices, order), never status: the next step is `next`, rules are `decide`. Unchanged `doc set` prints `same` and writes nothing; NAME `[a-z0-9][a-z0-9._-]{0,63}`. Handover/adopt print the root's goal (first three lines), its plan with `D decisions, L lanes closed` since that version, and its named documents; a lane's plan documents show only in `doc ls ROOT --tree`. `doc ls`: the latest row of each document, newest first, 100 rows and 32 KiB unless `--limit 0`; `doc get` on an uncaptured row exits 6. `doc backfill` works from any host, reads files there, fills client misses without replacing command captures, and recovers briefs, prompt files and reports, not `--text` prompts, plans or handovers; run it after an upgrade. `doc rm --purge` removes every version of that document, also on a closed task; text another document shares stays, and earlier backups and the write-ahead log may keep it. Any admitted host can read captured text with `doc get`: admit only your own hosts.

`handover --as ROOT [--note TEXT] [--out PATH]` before session end or low context: Markdown identity/cwd/inbox/next/refs, then the note, decisions in force, live/planned lanes, open asks and lanes closed since the previous handover (or, before any, since the adopt before it). Decisions (an answered owner ask counts at its newest answer) and closed lanes show the newest 20 rows, each clipped at 600 characters; older entries are counted, with decision ids and `taskr search` / `taskr campaign ROOT --all` pointers. Live lanes, planned lanes, open asks and the note are never cut. `adopt ROOT [--workspace W --tab T --pane P]` only after the predecessor stops: defaults from HERDR_* caller location, rebinds root, clears the old waiting marker, re-renders the latest handover, preserves the pending inbox. Then `wait --as ROOT`. Sub-orchestrator is relaunched by parent. After owned-tab teardown per Herdr policy, `close ID --outcome accepted|reworked|rejected|abandoned` changes the ledger only: accepted = taken as delivered; reworked = taken after a fix round; rejected = not taken; abandoned = stopped before a result. The optional label is in the closed event's data, shown by `log`; an already-closed lane is unchanged.

Client records: `got`, `ready`, `done`, `fail`, `decide`, `next`, `note`, `close` print `qd1 <request key>` and exit 0 when the server is unreachable or earlier records wait in this host's spool. A full or unwritable spool: exit 5 with `retry with:`; rerun that line. A running client daemon sends them after a pass that reaches the server, or use `taskr spool send` on that host; without a daemon they stay queued until manual send. Do not retry queued records or treat as failure. Every other command still exits 5 with `retry with:`. Inspect `taskr spool ls`; `spool send` tries now on a client host only, `spool rm SEQ|FILE` removes an inspected item. Stuck/refused/bad handling: [Spool](recovery.md#spool).

Search: `taskr search QUERY [--root ID] [--kind K] [--limit N] [--raw]` searches latest captured documents and decision/ask/answer/note summaries (default 20, max 100; raw = FTS5 syntax). A damaged index is repaired by the operator with `taskr search --check|--repair` on the ledger host in a maintenance window ([recovery](recovery.md#daemon)). Examples: `taskr search "retry policy" --root 42`; `taskr search 'timeout OR outage' --kind decision --limit 10 --raw`.

Use the ledger and, where used, the Board card for campaign status. Owner notes give the owner context. A host overlay may designate another channel in their place. `taskr note --owner --as ROOT "OWNER: ..."` stores an owner note on the root's own task (no TASKR_TASK; lanes/sub-orchestrators exit 6, nothing written). Every current owner action belongs in `ask --owner` (add `--blocking` only when it stops work), cleared explicitly with `answer ASK_ID done`. Notes summarize context and link open ask IDs; they never form the action queue. The newest owner note is glance context indefinitely, with its age. `note --owner` warns when an OWNER segment other than "nothing" has no open owner ask; glance shows a dim migration count for such notes. Write `OWNER: nothing` once the legacy items are cleared. Sound notifications fire immediately for blocking owner asks; with `TASKR_CHECKIN=1`, non-blocking owner asks open four hours also sound unless the asker is closed. Badges count all. Queued client notes keep --owner. `notes --owner [--root ID]` lists owner notes newest first (default 48h, 50).

Parking: `set ROOT glance.state=parked` records an owner-agreed hold; cite its authority in a decision/note first. Clear it with `set ROOT glance.state=` on resume. This key is root-only: TASKR_TASK and TASKR_LAUNCH must be unset, on the root's host, and the target must be a root orchestrator. Parked rows are dim with the ref age, keep asks red, suppress coordination alarms, and turn amber "parked but active" if a lane event or a prompt to the lead follows the park; notes, handovers, decisions and refs on the root itself do not count, whoever wrote them. Record the hold in `taskr next` or a root note before parking. Re-run `set ROOT glance.state=parked` to renew a stale hold. Glance alarms cover open owner asks (red), visibility gaps and active lead trouble (amber), idle/done leads without a live lease holding results older than 30 minutes, and unregistered leads silent for 2 hours with lanes open. Lane trouble and ordinary inbox backlog remain in detail. Live lead leases read "waiting". Verdicts are "N need you", "N to check", or "no owner action" (JSON `rolling`; visibility gaps use `unknown`).

Check-in nudges (hub only, opt-in `TASKR_CHECKIN=1`) start with
`taskr check-in (automatic, not the owner): `. They have three replies: process
and acknowledge the lane results; record a root `note` saying why the campaign
is quiet; or park or close the root when appropriate. A root note or `next`
is visible in glance, stops the silence nudge's (90 minutes without tree activity) owner escalation, and does not
rearm a silence nudge. A nudge needs no `got` receipt and grants no owner
authority to park or close. Follow the parking authority, hold record and
host rules above.

Reads: `glance` prints the owner's snapshot (verdict, needs-you, attention, active campaigns) as JSON for the TUI; `glance --brief [--since EVENT|DURATION]` prints it once as plain text for the hub (pass the header's `cursor=` back as `--since` to list only campaigns changed since; asks and attention always print); `glance --watch` is the owner's live split-pane view. `status [--tree ID] [--all]`; `asks [--open] [--tree ID] [--owner] [--limit N] [--all]`; `log ID [--tree] [--since EVENT] [--before EVENT] [--limit N]`; `notes [--owner] [--root ID] [--since EVENT|DURATION] [--limit N]`. Notes lists root notes newest first, text whole, default 48h/50; --owner filters owner notes, --since accepts an integer event id (after it) or a positive Go duration (12h, 90m). Compact reads are bounded: `status --tree` omits closed lanes (`--all` adds them); `log` prints the newest 100 events (`--before` pages back, `--since` forward); `asks` prints open asks plus the latest 20 answered, hiding unanswered asks from closed askers or closed roots unless --all; `--limit 0` lifts limit and cap for log/asks/notes. Notes uses log-shaped j1 records, m1 with omitted older count and --limit 0 to read all; --json uses legacy event objects. Strict input: unknown flags and invalid values exit 2 before any write; relative CLI paths resolve to absolute; `CMD --help` exits 0. Status changes only through new/prompt (open), planned registration, launch, ready/done/fail/close.

Gate: register role gate, launch provider shell/model none/effort none, export ids; each attempt writes its own log (`gates/OID12-N.log`, N the attempt number, never overwritten) and ends `ready --report LOG --kv head=OID --kv exit=RC`, or `fail`. Gate tasks have no liveness/quota events; process exit alone is not gate proof.

Campaign detail: `taskr campaign ROOT [--page N] [--all]` returns one `j1` snapshot (or an untagged object with `--json`): `root`, `goal` (lines), `plan` (doc id/version/age_ms and drift counters), `lanes`, `asks` (all open, latest 20 answered pairs), `decisions`, `docs` (latest metadata, no bodies), `prs` (current stored pr/pr.* refs verbatim), `log`, `log_page` (page/pages/total) and `spark`. The log pages newest first, 100 events per page; out-of-range pages clamp to the last page. All open lanes are included; `--all` also includes closed lanes with their recorded close outcome and unanswered asks. A lane's `brief` and `report` booleans mean captured text, and its `state` reflects ledger status and host-fresh agent observations. `doc get ID` loads a body lazily. PR rows represent the bare pr ref and each pr.<slice> ref except the reserved metadata keys title/state/ci/review; key/value remain verbatim, and number appears only for an all-digits u32 value. Metadata attaches only to the bare pr row from the matching stored pr.* keys, never from GitHub. The read is fresh over RPC and never stored by request key.

Glance targets: `needs_you[].asker_task_id`, `host` and `pane_id` refer to the asker (current launch first); campaigns target their registered lead and include `last.event_id` and `lead_waiting`. `quiet.root_ids` lists folded roots. `server_host` names the producing hub, while `caller_host` is its admitted RPC caller label (empty locally). Focus only when the row host equals caller_host, with empty matching empty. `spark` is 24 fixed ten-minute event buckets per tree, oldest first including the partial current bucket, including events on closed intermediates; future timestamps and events older than the window are excluded. No events yields 24 zeroes. The migration count can be traced with `owner_note_root_ids` even for quiet roots.

## Owner ask format

`taskr ask --owner --as ROOT --question '{"question":"Merge herdr-kit #12?","options":[{"label":"A: Merge now"},{"label":"B: Merge after CI","recommended":true},{"label":"C: Hold","description":"keep it open"}]}'`

Supply one object with `question` and 2–4 `options`, each with a `label` up to 60
characters and optional `description`; at most one option may set `recommended`.
Start labels with `A: `, `B: `, and so on.
Keep the options in their natural order; never move the recommended one first.
Optional `header` and `multiSelect` control the owner picker. `preview` is dropped;
the question object is capped at 4 KiB. Add `--blocking` only when the decision
stops dependent work.

### Fact lines

Every owner ask puts its facts in the ask TEXT as tagged lines, before any
detail. The owner reads the tagged lines by default.

- Each tagged line has at most 80 characters and uses plain words. Keep file
  paths, line numbers, ask or event IDs, and seat or lane names out of tagged lines.
- Write the lines in this order: X lines (what this item leaves out, with its
  follow-up), then N lines (what is not checked), then C lines (what changes
  for a user, a behavior or a test). Write `X0: none` when there is no X
  line, and `N0: none` when there is no N line. Several eval rows with one
  result are one fact: `C3: 6 eval rows: main 9/18, head 18/18`.
- Write every X, N and C line. Never drop a line or merge two facts to make
  the ask shorter.
- X, N and C lines are for an ask about a change. Any other ask (an action, a
  hold, a review-cap ask) writes its facts as F lines (`F1:`, `F2:`), with the
  same limits and no `X0` or `N0` line.
- Write one fact per line. Start each line with its id and a colon (`C1: `).
  Never put two facts in one line.
- After the tagged lines, write a line `---` and then the detail paragraphs.
  Start each paragraph with an anchor (`#a1`, `#a2`). A tagged line may end
  with `[#a1]`. The hub shows the detail to the owner only when the owner
  asks for it.

A plain-text ask (no `--question`) starts TEXT with the question as line 1,
at most 80 characters. In a structured ask, the question goes in the JSON
`question` (at most 80 characters, plain words), and TEXT starts with the
tagged lines (no question line):

`taskr ask --owner --as ROOT "$TEXT" --question '<json>'`

Example (synthetic), a structured ask. The JSON `question` is
`Merge herdr-kit #12 (retry for the sync command)?`, and TEXT is:

```text
X1: Retry on Windows is left out; a follow-up ticket is open
N1: Not checked with a server slower than 30 seconds
C1: Sync now retries 3 times on a network error before it fails
C2: A new flag turns the retry off
C3: 6 eval rows: main 9/18, head 18/18 [#a1]
---
#a1 Each eval row runs the sync against a server that drops the first two
connections. Main fails all rows that need a retry.
```

A long blocking ask from a worker to its lead uses the same tagged lines.
There the only limit is one fact per line.

Hub relay: the hub shows the tagged lines to the owner word for word, one per
line. It never shortens, merges or rewrites a lead's line. When it leaves a
line out, it shows `dropped C3: reason` in its place. The hub refuses an ask
with a tagged line over 80 characters, or with two facts in one line, and tells the
lead to refile it. The lead withdraws the old ask first
(`taskr answer ASK_ID --withdraw TEXT --as ROOT`) and then files a new ask.
The ledger ask comes first, on the filer's own root. Send one unshortened
question block per decision in the owner's inbox. Group blocks by root under
[Messages between layers](https://github.com/olafurns7/herdr-kit/blob/main/products/setup/skills/herdr-orchestration/decisions.md#messages-between-layers).
Use a pane dialog only at the owner's request.

## Claude owner-dialog hook

Wire synchronous `taskr hook claude PreToolUse` and `PostToolUse` commands with
matcher `^AskUserQuestion$`, gated on `HERDR_ENV=1`, not `TASKR_LAUNCH`.
The hook records each structured owner question before the tool runs, reusing
an open owner ask in the caller root's tree with identical question text and
ordered option labels. Only a caller root with `hub=on` can reuse across roots.
It finds the caller's open orchestrator root by `HERDR_PANE_ID` and authenticated host;
without a root it writes nothing. `TASKR_TASK` callers are denied (exit 2)
and use `taskr ask TEXT --blocking` instead. Other tools are no-ops.
Post records `A: label` (multiSelect labels joined by `; `, unmatched free
text and annotation notes after ` — `); a second-channel answer supersedes.
An AFK timeout leaves the ask open and records no answer. Both phases use the
normal CLI/RPC write path and finish within a few seconds. A Pre failure
denies the tool and directs the agent to plain text and the CLI; only transport
or timeout failures say to wait for the server. A Post failure prints the answers
to stderr. No daemon starts.
Claude records the question and answer itself; do not answer again by hand.
If the owner declines the dialog, answer or withdraw the leftover ask.
Codex and pi record dialogs by hand.
