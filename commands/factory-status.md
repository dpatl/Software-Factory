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

End with one line: the single most useful thing the owner could do next.
