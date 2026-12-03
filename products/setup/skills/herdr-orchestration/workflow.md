# Workflow: ledger, brief variants, reviews, and results

Load when: registering a campaign root or changing its plan; configuring durable local loops; writing an orchestrator, sub-orchestrator, or code-reviewer brief; during a status pass; at settled waits on a reviewer; running a head gate; working without a ledger; when a prompt stalls or an agent is blocked or its status looks wrong. Part of herdr-orchestration; `SKILL.md` is the core (brief header, universal brief rules, wait command).

## Goal, plan, and documents

Record the campaign's goal when you register its root task: `taskr new <campaign> --role orchestrator --brief <goal file>`, or later `taskr doc set <root> goal --file <path>`. The goal is the owner's request in the owner's own words, with the acceptance. Do not paraphrase it. `taskr handover` and `taskr adopt` show it first.

The plan doc is a taskr document: `taskr doc set <root> plan --file <path>`. It holds intent only: the approach, the slices, and their order. Sequence independently verifiable slices (the tickets' dependencies set their order, `SKILL.md` "Launch"); name each slice's check and partition shared scope into disjoint lane coverage with no gaps. Record it again when the plan changes. Put the next step in `taskr next` and a ruling in `taskr decide`, never in the plan. A spec or an issue text that several lanes share is a named document: `taskr doc set <root> plan --name <name> --file <path>`. taskr reads goals, plans, briefs, and prompt files on the host that runs the command (reports on the lane's host), and captures their text and handovers when the command that names them runs, so `taskr doc get` keeps them after teardown. `taskr doc set`, `taskr doc backfill`, and `taskr new --brief` work from client hosts without copying files to the server; `new --brief` and `prompt --file` require a file that exists on the command's host.

## Waits and recurring checks

Use one blocking command: `taskr wait`, `slotr run`, `gh pr checks --watch`, or `timeout N sh -c 'until COND; do sleep S; done'`; never repeated sleep or poll tool calls. A priority hold or fair-turn wait is normal queued work. Do not cancel or requeue to move up, and do not stop competing holders. Ask the taskr hub for a resource decision when a blocker needs one.
Run recurring watches and polls as `herdr-loop` in their own shell tab (`launch.md`), never cron, `/loop`, or a scheduled wakeup inside an orchestrator session.

## Ledger records

Use the ledger for every campaign so registrations, receipts, questions, plans, and decisions survive a session change. Before reading logs lane by lane for "what did we decide about X", run `taskr search <terms> --root <root>`. Apart from a herdr-loop CHECK script and its last-seen marker, and a session-cap handover file ("Context cost"), do not write campaign logs, handoff files, state journals, marker files, watch scripts, `*.pane` files, or pane-grep loops. Reports, decision reasoning, and review evidence checkpoints (`journal=`, below) stay in files.

Record each decision, sha, and next step in the ledger as it lands (`taskr decide`, `taskr set`, `taskr next`). Lane done is not ticket done: when acceptance holds (review READY at a green gated head, or report accepted), the lead runs `taskr work done W --note TEXT` in that same step; `taskr work cancel` drops a ticket. Verdicts and their reasoning stay in the report files; taskr copies each report's text into the ledger when the lane reports it. The scratchpad under `/tmp` does not survive a reboot.

When a lane raises a blocker the lead cannot settle now, keep its ask open. Record what is known, the decider and the upstream ask or decision ID in `taskr next`. Answer the lane's ask once when the decision lands. At each settled wait, read `taskr asks --open --tree <root>` and make sure every open blocking ask has a named decider. Route the upstream decision under [Messages between layers](decisions.md#messages-between-layers).

Before reporting done, audit each claim against its evidence (commit, check output, review verdict); cite that evidence in the final report and name what was not verified.

## Brief variants

A fully specified brief makes every decision itself. Wherever something could be unexpected, it says "stop and report", never "decide" or "choose". A fully specified brief also gives every write an exact validation gate and says "stop and report" when a step ends with finish reason `length` or produces no edit.

A fix brief closes the review's findings and adds no design: no rule, table, state, disposition or ticket that no finding requires. A finding that needs new design goes to the owner once, as a design revision. A review seat's brief gives the artifact, base and head, ticket, and spec or register only. It carries no ruling history and no earlier verdicts, and stays under about 8 KB.

For an explicitly owner-authorized `orchestrator` brief, record that authorization and its scope; replace the worker prohibitions with its actual delegation and publication limits under the core's "Roles and briefs" and "Gates before publishing" sections and `lanes.md`. The role alone grants no publication rights.

A campaign lead that the hub starts gets a `role=orchestrator` brief. The brief carries the owner's words, the acceptance, and the publication scope that the owner gave. For a Claude push lead, the hub registers the independent root and uses `herdr-lead` (`launch.md` "Hub and campaign workspaces"). Its brief says **"herdr-lead adopted you; skip adopt"**: use the supplied root and generation, read the saved handover, and handle push through taskr MCP tools with fenced acks, without plain wait/ack. For a plain lead, the lead registers itself as the root of its own campaign from its own pane, with its own location, not as a child of the hub:

```bash
loc=$(herdr pane current --current)
taskr new <campaign> --role orchestrator --brief <goal> \
  --workspace "$(printf '%s\n' "$loc" | jq -er '.result.pane.workspace_id')" \
  --tab "$(printf '%s\n' "$loc" | jq -er '.result.pane.tab_id')" \
  --pane "$(printf '%s\n' "$loc" | jq -er '.result.pane.pane_id')"
```

A root records no pane unless it is given one, and taskr publishes `taskr_parent` only for a root with a pane. Registration is a hub gate: for a plain lead, the first ledger act on its root is `taskr adopt <root> --pane <pane id>` from its own pane (the workspace and tab default to the `HERDR_*` ids), also when `taskr new` already carried the location; it repeats adopt after a session restart. For a helper-started push lead, `herdr-lead` owns this single adopt, including on resume: adopting again invalidates the channel. The hub checks startup as in `launch.md` "Hub and campaign workspaces". taskr derives the sidebar tokens `taskr_parent` and `taskr_campaign` from the campaign root. With the hub as root, all campaigns merge into one campaign and the sidebar loses the orch level. The hub records the lead's root id with `taskr note --owner` on its own root, or in its next owner note; that note is context, not an owner action (`owner.md`).

Every campaign-lead and sub-orchestrator brief names its permitted lanes, escalation rules, and independent review requirements from the operator policy.

Independent review requirements apply to every review loop: PR, spec or plan. When the review ticket is filed, its acceptance holds this stop line: "done at no P0 or P1 finding; P2 and P3 findings become tickets". It also holds a cap of 5 rounds. After round 5 the lead asks the owner (`owner.md` "Review loop at its cap"). Each P2 or P3 ticket has an owner, and its id goes in the MERGE-READY line of the owner merge ask and in the PR body; the PR goes on without a fix round. The first full review uses the full seat set. After a fix, one fresh seat reviews the fix diff; the full set runs again only when the fix adds files or behaviour. Operator policy can add a seat for named high-risk areas.

A ticket that moves to another lead is a checkpoint, not a continuation. Its review loop stops and reopens with a state line on the new lead's root (`taskr note`): rounds, open findings, artifact size.

In a `sub-orchestrator` brief, write "Do not commit, push, open a PR, or update the issue tracker." instead, because that brief grants agent starts. Its Ownership field bounds every brief it writes, and it gives each of its helpers a tab in the task workspace under `launch.md`. It cannot nest or publish; ordinary worker briefs may not create a workspace, worktree, tab, or pane.

### Zoom-out at round 3

When round 2 of a review loop (PR, spec or plan) ends with a P0 or P1 finding, the lead seats one fresh, read-only zoom-out reviewer at that head, while the fixer works. The seat has read none of the earlier rounds. Its brief names the artifact, the ticket's intent, and the rule or behaviour that the fix rounds change; it does not quote or start from a finding. The seat answers four questions, widest first, then gives one of three verdicts. The template gives the seat's lines; the lead adds the core header and its `Task topology:`, `Acceptance:` and `Validation:` lines (`SKILL.md` "Brief and wait"). The owner merge ask carries that verdict as one line. The seat is not a round: the 5-round cap and the round-5 owner ask stay. The operator policy picks the seat's lane.

```text
Objective: zoom-out seat. Artifact: <PR, spec or plan> base=<OID> head=<OID>. Rule under repair: <rule or behaviour>.
Read-only. Do not read earlier rounds, reviews or findings.
1. What does the user need here, and which part owns each fact?
2. Why does the rule under repair exist, and which upstream design makes it need so many cases?
3. Trace one flow from top to bottom. List each place that decides the same thing.
4. Where else does the same pattern occur, and does it have the same fault?
5. Verdict, one of: the rule is right (give the full case table); a smaller design removes it (give its size and risk); ship this and redesign after.
```

## Review journal

Give each reviewer brief the author's stated intent, exact base/head, scope, and allowed checks. A code-reviewer brief names `head=OID` and the green proof at that head under the repository's proof rule (the CI run, or the gate receipt: attempt, command, scope, exit, log). The reviewer reads `BASE..OID`, checks that the receipt matches the head and names skipped suites, and runs no build or suite. For a check that the gate does not cover, it asks the parent with `taskr ask --blocking`; the parent runs that check under the proof rule (in the gate lane as a new attempt only where the rule is a local gate) and answers with its receipt. Without the receipt, the reviewer withholds READY; CI state is the exception below. Gate green is evidence to inspect, not proof of correctness. A review fix goes to the done-but-open lane or a new fixer; its new head needs a new gate and review at that head. CI state is not a finding: a seat writes no P0 or P1 for a missing, pending or red CI run at the head and states the CI state in its report; the parent decides the head by the proof rule (`decisions.md` G). When Codex has no quota as a seat that would use Codex starts (a `model_capacity` hint or the operator's quota source; `herdr-launch --quota` reads Claude only), and the review rule does not require Codex (if it does, the `lanes.md` quota stop parks the loop), the lead names the fallback in the brief and the seat adds `--kv fallback=codex-out` to its ready line.
Request Act / Consider / Noted / Dismissed findings under [the review reference](../herdr-practices/references/review.md) when the optional practices pack is installed; otherwise include the needed criteria in the brief.

This checkpoint policy applies to substantial Herdr reviews in all repositories. In each `code-reviewer` brief, include `journal=<absolute path>` in the header (usually the report sibling `<report>.live.md`) and grant writes only to the named report and journal, with a temporary sibling permitted solely for atomic journal replacement. Keep reviewed source files and other repository paths read-only. Omit the journal for a trivial one-line review and for non-review roles.

The reviewer creates a compact current checkpoint before broad inspection. Record target commit/base/diff identity (or source hashes outside Git), completed file and call-path coverage, candidate findings with evidence and disposition, completed checks with commands, results, and source identity, relevant instruction and skill paths, unresolved questions, and the exact next action. Update after each bounded file group, finding confirmation or rejection, and completed check, with no more than about two minutes of active review between updates. Refresh before context-heavy work or compaction when possible. Replace the journal atomically through a temporary sibling; keep current state rather than a transcript. Before the final verdict, verify that coverage and checks match the final source and record remaining gaps.

At normal settled waits for a reviewer, including the first wait after you adopt a campaign, inspect the journal timestamp and target identity. If it is stale (about two minutes of active review), direct a compact checkpoint before more broad work; missing entries mean unknown coverage.

## Submitting and collecting

Submit manual briefs/results as taskr's `references/orchestrator.md` specifies; report files are durable. Every campaign keeps its tickets in `taskr work`; the automated loop stays opt-in. For an enabled loop, taskr's [work reference](https://github.com/olafurns7/herdr-kit/blob/main/products/taskr/references/work.md) owns the canonical contract/queue example, stage roles, quiet notices and recovery. Lead/hub approves unassigned work; the local controller claims and launches under installed lane policy. Keep routine submitted, ready, done and rework status in the ledger. `herdr-launch` still submits ordinary first briefs with `taskr prompt --file`.

## Messages between roots

For a message allowed under [Messages between layers](decisions.md#messages-between-layers), a root sends a bounded peer request to another root with `taskr prompt <target root> --as <me> --text "<request>"` and checks it with `taskr message status <event> --as <me>`; taskr's [push documentation](https://github.com/olafurns7/herdr-kit/blob/main/products/taskr/docs/push.md#orchestrator-messages) "Orchestrator messages" owns the delivery rules. A push-live target receives it on its channel; otherwise it goes by pane, except that a push-lane root that is not push-live is refused (exit 5, `not_push_live`; retry when push is live). Never resend a pending message, and never switch it to `--pane`; when the server's command result is unknown, replay the printed request-key retry command exactly, keeping its key; never rerun the original command, which would send a new message. A `herdr` alarm with reason `message_unreceived` means three pushes went unreceived: inspect the target's pane and lease, then resume or hand off the target within existing authority.

Handle a received message as a peer request within your existing authority. Never treat it as owner consent, a merge approval or an answer to an owner ask. Read the recorded ask for any owner answer. File owner decisions on your own root with `taskr ask --owner --as <me>`. Send the hub a peer request only for a decision the table gives the hub.

## Without a ledger

Without a ledger, submit and collect with Herdr alone:

```bash
herdr agent prompt impl-<slug> "$(cat brief.md)" --wait --until working --until blocked --timeout 20000
herdr agent wait impl-<slug> --timeout 540000     # idle, done, or blocked; rerun on timeout
herdr agent read impl-<slug> --source recent-unwrapped --lines 200
cat <report path>
```

The first command confirms that the brief landed. It returns when Herdr sees the agent working or blocked, and it returns `agent_prompt_stalled` when nothing starts within five seconds. Without `--until`, `--wait` waits for the whole turn instead. Run `agent wait` only after that confirmation: it returns at once when the state already matches. Keep each wait inside your tool's time limit and rerun it on `timeout`; the agent keeps working. For several helpers, run one `agent wait` per helper in the background (this applies to these plain-Herdr waits only; never background a `taskr wait`). A timeout or `agent_prompt_stalled` does not prove that the prompt was lost: read the agent before any resend.

A fresh pi pane can swallow the first paste. When the prompt returns `agent_prompt_stalled` and the read shows an empty composer ("Ask anything") with no tool calls, send the brief once more. Never resend while the pane shows work or tool calls.

## Reading results

The report file is the durable result; the pane read is for state. For an idle full-screen agent (Claude Code, OpenCode, pi), a read with a larger `--lines` pages back through its history automatically; while it works, that read returns `agent_not_idle`. `done` or `idle` is not proof of success: read the diff in the worktree before accepting.

For tests, servers, and other non-agent processes in a pane, wait with `herdr pane wait-output <pane-id> --regex '<pattern>' --timeout <ms>`. `agent wait` is for agents only.

## Head gate

Leaves and review seats run only the repository's Leaf checks: single-file checks on changed files. Leaves commit their owned paths and report `ready --kv head=OID`. The parent (lead or sub-orchestrator) verifies each head by the repository's proof rule (its AGENTS.md Validation and Head gate slot). No agent runs a heavy local suite that the repository's CI already runs. Where the proof rule is a local gate, the parent runs one clean, admitted gate per head; a gate needs no model. For that gate, set up once per campaign: `git worktree add --detach <campaign worktree>-gate` (disposable, never an editing worktree); a helper tab under `launch.md`, registered with `--role gate`, launched with `--provider shell --model none --effort none`, ids exported (`herdr-launch` has no gate lane); and the evidence folder `<campaign folder>/gates/`, outside the gate worktree. For each attempt N, pin the full OID and send this line with one `herdr pane run` (GATE_CMD and its cost from the Head gate slot; INSTALL_STEP is `true` when the gate installs dependencies itself):

```sh
L=/ABS/CAMPAIGN/gates/OID12-N.log   # absolute, outside the gate worktree, one per attempt
( cd GATE_WT && git checkout --detach --force OID && git clean -ffdxq || exit 90
  command -v slotr >/dev/null || exit 91
  exec slotr run --pool heavy --cost MIB --campaign C --purpose "gate OID12 #N" \
    --task "$TASKR_TASK" --pane "$HERDR_PANE_ID" -- sh -c 'INSTALL_STEP || exit 92; GATE_CMD'
) >"$L" 2>&1; rc=$?; test -s "$L" || rc=93
taskr ready "gate OID12 #N exit=$rc" --report "$L" --kv head=OID --kv exit=$rc --kv cmd=CMD_ID --kv clean=ffdx
```

Do not add `tee`: the exit status comes from the command. While a host's installed slotr predates the supervisor's exit-status file (`slotr: PASS RUN` / `slotr: FAIL RUN: exit N` lines), its client can report success for a failed unit, so a slotr run passes only when all hold: the unit is inactive; its journal (`journalctl --user -u RUN`) has no `Main process exited, code=exited, status=` or `Failed with result` line; the lane's own exit is 0; and there is a `Consumed` journal line or a program-written result file with pass counts, cited by path and sha256. A successful `ready` does not prove the log was captured: read the log path. A repository may keep a dependency cache through `git clean` only when its Head gate slot names the cache and says how its validity for the gated inputs is shown; by default `git clean -ffdxq` removes it. Exit 90 (checkout or clean), 91 (no slotr), 92 (install), 93 (no log), and a slotr stop are incomplete, not red, and no lane is charged. A host without slotr drops the slotr check and wrapper by an explicit brief line, never by fallback. Without a ledger, end with `echo "gate-exit=$rc"` and wait with `herdr pane wait-output` for it.

Run one gate at a time per campaign. When a gate ends, gate the newest head that contains every reported ready head (`git merge-base --is-ancestor`); this batches heads. The dedupe key is the full OID, the exact gate command (with scope and BASE), and the cleanup; do not run a green key again, and run a different key at the same OID as a new attempt. Record the latest `gate.head`, `gate.exit`, and `gate.log` on the root with `taskr set`. A stopped gate (exit 75 with `slotr: stopped RUN: REASON`) is incomplete: keep the run and reason, retry once for `emergency_available_mib`, `stop_available_mib`, `stop_psi_full_avg10`, or `lease_expired`; a second stop, a `manual` stop, another or unknown reason, or a configuration error is the parent's decision (raise the cost or lease, gate later, or ask the owner). A payload's own exit 75 without the slotr line is red.

On red, failing files are a hint, not proof of cause: read the failure and its dependency path. Send the failure to the one lane at fault, or each lane its part; when the cause is unclear (tooling, lockfile, a provider change that breaks a consumer), start an integration fixer with the batch's heads. Send it with `taskr prompt LANE --file gates/FAIL-OID12-N.md`: head, command, exit, failing excerpt, log path, and optionally the one focused command, under the heavy-command lock, that the leaf may run once per fix round. The leaf fixes, commits, and reports a new head. This policy caps fix rounds: after three red gates charged to one lane, the parent decides (fixer lane, smaller slice, or owner ask). On green, each lane whose reported head the gated head contains (`git merge-base --is-ancestor`) stays done but open until review at that exact gated head is READY; then close them (`accepted` or `reworked`) and tear down their tabs.

With a branch per lane, the parent merges each lane branch into the campaign branch. On a conflict, record base, head, and paths, run `git merge --abort`, and prompt the leaf: "merge campaign base BASE into your branch, resolve inside your owned paths, commit, report the new head". A conflict in paths that the leaf does not own goes to the parent or a fixer. Then merge again.

## Context cost

Long-lived orchestrator contexts dominate Claude cost. Keep worker output out of your context: read the report file and `git diff --stat`, not full transcripts, and open a diff hunk only when a decision needs it. On a status pass, leads, sub-orchestrators, and the hub read only each worker report's opening `## Report head` section. When accepting a result, merging, or making a decision, read the full relevant report and the diff for code changes. Prefer a fresh orchestrator session per task, with a `taskr handover`, over a multi-day session. The host layer owns compaction settings.

Session cap: a worker lane whose newest ledger event (its own, or a prompt or answer sent to it) is 12 h old or older, or whose session has read 150 M tokens, starts its next round in a fresh session. `herdr-lead idle <root> [--hours N] [--tokens N]` lists those lanes, and as `unread` any whose tokens it cannot read, read-only; run it at each settled wait and before each handover, or as a herdr-loop CHECK. Active time never counts toward the 12 h, and nothing is stopped, prompted or relaunched automatically. Before the next round for a listed lane, do not prompt the old session. Write a handover file in the campaign directory (brief path, report path, what the report says is done, open findings, the exact next step), stop the old agent (`teardown.md` "Per-worker teardown"), and start the round fresh (`recovery.md` "Fresh round after the session cap"). The cap never restarts a Claude orchestrator: hub, campaign leads and sub-orchestrators keep their sessions.

## Blocked or odd status

On `blocked`: read the dialog with `agent read`, decide from evidence, and ask the owner (a blocking owner ask, `owner.md`) before approving anything the brief did not authorize. When a status looks wrong, run `herdr agent explain <name>` before you act on it. Under `HERDR_KIT_BACKEND=hc` status comes only from the agent's own OSC 7501 reports, never from screen text (a plain program has none), and `agent explain` does not exist: read the pane instead. A Codex "Hooks need review" dialog means that the launch lacked `--dangerously-bypass-hook-trust`: quit that worker and launch it again with the flag. Do not trust the hooks for the owner, and do not continue without them.
