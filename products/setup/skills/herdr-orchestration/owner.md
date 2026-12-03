# Owner messaging

Load when (the taskr hub and campaign leads only): before asking the owner anything or handing the owner an action, before parking a campaign, before going idle on unattended work, and when the owner asks what happened. Sub-orchestrators and workers report to their orchestrator instead. Part of herdr-orchestration; `SKILL.md` is the core.

## Notifications

The hub notifies the owner. Campaign leads record owner asks on their own roots and keep campaign status current under [Messages between layers](decisions.md#messages-between-layers). Every open owner ask raises the taskr badge on its pane; only a blocking owner ask also makes a sound ("decision needed"). Workers and sub-orchestrators stay silent: they never write to the owner's inbox, and they report to their orchestrator through taskr. Their `FLEET_ROLE=worker` marker lets notification hooks skip them, and the Claude push setting (`launch.md`) keeps Claude workers off the owner's phone. Herdr's own state sounds cannot be filtered by role; to silence them, set `[ui.sound] enabled = false` in the Herdr config of the machine that attaches the client.

The hub sends the owner a fact only after its gate: an accepted eval row, a PR in the queue, or a failure it read itself. A production failure goes to the owner at once, marked not yet checked.

## Owner asks

The core `SKILL.md` "Owner questions" rule applies: the ledger is the single record of owner questions.

For reversible execution choices within the authorized scope, take the reasonable default, record it with `taskr decide`, and keep going. Ask for destructive, irreversible, outward-facing, product-direction, or authority decisions; keep the owner-ask rules below.

Every current owner decision and every current owner action ("merge these", "restart the client daemon") is a taskr owner ask on your own root. An open owner ask is the only thing that `taskr glance` and taskr-tui show the owner in red, and a note never is. The ask follows your role:

- Campaign lead: when the decision or action stops work, record `taskr ask --owner --blocking --as <me> "<question>"`, stop the dependent work, and wait for the answer. Otherwise record `taskr ask --owner --as <me> "<action or decision>"` and continue. Write one ask per item, so that each clears on its own. When the item is a choice, make it a structured ask: `taskr ask --owner --as <me> --question '<json>'` with 2-4 options in their natural order and the recommended one marked, never moved first (taskr's SKILL.md shows the shape); the owner picks in taskr-tui, and the answer arrives as `A: <label> — <note>`. Name the repository and item in each question (`Merge herdr-kit #12?`), so that two campaigns never ask the same text. Put the facts of each ask in tagged fact lines, as "Fact lines" under "Owner ask format" in taskr's references/orchestrator.md says. A pane conversation is allowed under the ledger rule above. Do not run `herdr notification show`.
- Hub: pick up campaign asks from `owner_ask` events or `taskr asks --owner --open`. File your own asks on the hub root before sending them. Use [Messages between layers](decisions.md#messages-between-layers) for timing. Put one question block per decision in the owner's inbox and group eligible blocks in the same round. Keep option order and pass the lead's tagged fact lines word for word. Apply the checks in taskr's Owner ask format. Use a pane dialog only at the owner's request and record it first. Record the owner's answer at once on the existing ask with `taskr answer`. Use the answer transport in taskr's orchestrator reference if needed. The Claude hook records its own dialogs. Use `--supersede` for a new answer from a second channel. If the daemon is stale and a blocking ask needs the owner's attention, also use `herdr notification show "<short title>" --body "<decision needed>" --sound request` (a no-op under herdr-core).

Use [Messages between layers](decisions.md#messages-between-layers) to route peer requests. If a peer request exposes a decision only the owner can make, the root that needs the decision files the owner ask on its own root. The receiving root must never file the sender's ask on its behalf.

The owner clears an action with `taskr answer <ask id> done`, or in taskr-tui; the hub runs the same command for them when the owner says that it is done. An ask stays open, and red, until it is answered, so never leave an ask open for something that is done or no longer the owner's.

## Review loop at its cap

After round 5 of a review loop (`workflow.md` "Brief variants"), the lead asks the owner with a structured owner ask. The six numbers go in F lines ("Fact lines" under "Owner ask format" in taskr's references/orchestrator.md): rounds; rounds since the last P1; whether all seats ever passed at one head; the artifact's size change; wall time; lanes started. Each option gives its cost in rounds and hours. At its regular read the hub checks that each review loop at round 5 has its owner ask, and tells the lead to file it when it is missing. An ask that recommends against an independent review's remedy names the review in plain words, not by seat name, and names that remedy and the reason.

## Owner notes

Use the ledger and, where used, the Board card for campaign status. Before you go idle on unattended work, write one owner note on your root with `taskr note --owner --as <me> "OWNER: <open ask IDs or nothing>. DONE: <merged, deployed, closed>. HAPPENED: <incidents, holds, decisions while the owner was away>. NOW: <in flight>."`. For other owner-facing context, use an owner note on the relevant root or the channel the host overlay names. Link existing asks by ID and leave their decisions and answers in the ask records. For example, `taskr note --owner --as <me> "OWNER: asks 101 (merge order), 104 (restart the client daemon). DONE: staged the release. HAPPENED: paused the rollout for review. NOW: checking the rollback plan."` Keep notes under 900 characters. Use `OWNER: nothing` when no action is open. Keep longer details in a named campaign document (`taskr doc set <me> plan --name owner-report --file <path>`) and link it from the note. `taskr notes --owner` lists the last 48 hours of owner notes.

## Closing message

Text for the owner goes in the last message of the turn, after the last tool call. Write it for a reader who has seen none of your tool calls or files: first the result or the decision needed, then what you checked yourself and what a lead only reported, in plain words and full sentences.

## Parking

A hold that the owner agreed is `taskr set <me> glance.state=parked` on the campaign root. Name the answered owner ask or the decision that agreed the hold first, in a `taskr decide --as <me> "<hold, and the ask id that agreed it>"` or in the owner note. Only the root sets it, from its own pane on its own host (`TASKR_TASK` and `TASKR_LAUNCH` unset); a worker cannot park its own campaign. `taskr set <me> glance.state=` unparks; run it when work resumes. A parked campaign raises no lead or lane alarm, but its open owner asks stay red, and any newer event in its tree makes it read "parked but active". Run the `parked` command again to renew a hold that is still agreed. Record the hold in `taskr next` or a root note before parking.
