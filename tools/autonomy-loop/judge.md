# Judge weekly decision-table proposals

The lead writes the gather labels beside `collect.json` before taking the
baseline and gives one Opus judge the verified `judge-input.json`. Read it
and write `judge.json` in the assigned weekly staging folder. The judge may
propose at most three changes for the week. Each accepted proposal becomes
a draft owner ask after the verification gate. The judge's write scope is
`judge.json` in staging.
The judge files no owner ask, makes no taskr write and edits no rule file.

- Skip kinds with `unchanged: true`. The previous verdict carries forward.
- Use `promote` if the kind is eligible in `allowed` and you can state a
  decision worth delegating. Eligibility means the owner selected the
  recommendation in at least 95% of at least 20 decided asks, with zero
  refusals touching money, words users see or production. Give the exact
  rule text with the scope, decision-maker, preconditions and record.
- Use `demote` if the kind is eligible in `allowed` and you can state the
  replacement rule. Eligibility requires an existing delegation and an
  owner reversal or recorded revert. Give the exact replacement text
  that returns the decision to the appropriate authority.
- Use `nothing` with empty `rule_text` for a changed kind you judge and decide
  to leave as it is. Omit a kind if you defer judgment. It remains eligible
  for a later verdict.
- Copy `facts` exactly from the kind's input. Put measured claims in
  `facts`, and write actionable policy in `rule_text`. For a promotion,
  quote a recommended ask of the kind from its recorded question or
  summary. For a demotion, quote a qualifying signal from its ledger text.
  Quote at least 12 characters or the full text if it is shorter. Use the
  quoted event's ID. A verdict of `nothing` may have empty quotes.
- Read `rejected` before proposing. A refusal of the same kind, action and
  exact rule text prevents restaging that text.

```json
[
  {
    "kind": "technical",
    "action": "promote",
    "facts": {
      "decided": 20,
      "recommended": 19,
      "sensitive_refusals": 0,
      "owner_reversals": 0,
      "reverts": 0
    },
    "quotes": [{"event_id": 123, "text": "Technical choice for example.com?"}],
    "rule_text": "The lead decides reversible implementation choices for the approved example.com design and records the evidence before acting."
  }
]
```

Report the path to the lead for `verify.py stage`. The lead controls handing
the verified drafts to the owner.
