---
description: Show where every opportunity and task stands
---

Report the factory's state for the project in `factory/config.json`. Read only;
change nothing.

1. Opportunities by status, in `seq` order, with tasks done / total for each.
2. Tasks that need the owner first: `blocked` (with `blocked_reason`) and `draft`
   (awaiting approval).
3. Tasks `in_progress` or `in_review`, and the next three `approved` tasks whose
   dependencies are all `done`.
4. The last ten rows of `factory_runs`, newest first, and any stage that failed
   in the last 24 hours.

5. Anything running right now: spans with `status = 'started'`, how long each has
   been running, and its latest event from `factory_events`. Flag any span
   started more than an hour ago as probably abandoned.
6. Totals from `factory_run_facts` where `kind = 'stage'`: time, tokens and
   hypothetical cost overall, by stage, and by tag (`factory_tag_metrics`).

End with one line: the single most useful thing the owner could do next.
