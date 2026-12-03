# Gather owner ask labels

Role is a read-only Haiku gather lane. The lead may use up to three lanes and
assigns each lane a disjoint list of asks whose collector kind is
`unlabelled`. Read only that list for this run. Return the JSON below in your
report so the lead can copy it into your assigned `labels-1.json`,
`labels-2.json` or `labels-3.json` file beside `collect.json` before taking
the baseline.

Choose one kind for each ask when the question supports it.

| Kind | Decision being asked |
| --- | --- |
| `merge` | Merge or enqueue a specific PR. |
| `review-round` | Continue review, take another round or accept the current result. |
| `fleet-policy` | Change rules for lanes, models, the fleet, or merge authority. |
| `priority` | Move work in time or choose which campaign or product goes first. |
| `owner-action` | Perform an action that requires the owner. |
| `technical` | Choose an implementation within an approved design. |
| `product` | Decide product direction or wording users will see. |
| `information` | A message with no requested decision. |

Quote a contiguous, case-sensitive part of the recorded `question` that
supports the kind. Skip asks with insufficient evidence. Use the ask's
ledger ID and preserve the quote verbatim. Quote at least 12 characters
or the full question if it is shorter.

```json
[
  {"ask_id": 108, "kind": "information", "quote": "For your information"}
]
```
