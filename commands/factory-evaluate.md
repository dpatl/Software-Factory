---
description: Score, filter and rank the opportunities for one project
argument-hint: "[project] [opportunity ids to score again; default: every proposed or unscored one]"
---

## Project

Before anything else, read `factory/PROJECTS.md` and settle which ONE project
this command is for. Everything below is scoped to that project: its rows
(`project = '<project>'`), its `<project folder>` and its checks. Name the
project in every subagent prompt.

Arguments: $ARGUMENTS

## Tracing

Before anything else, read `factory/TRACING.md` and follow it for this whole
command: open a trace with a root span, open and close one span per subagent
launch or check, record the usage the Agent tool reports and the hypothetical
cost, and log an event at each transition. End your report with the trace id,
total time, total tokens and total hypothetical cost.

Evaluate the factory's opportunities, then rank everything that is open.

1. Read `<project folder>/config.json`.
2. Select what to score, ordered by `seq`:
   - every opportunity with `status = 'proposed'`, whoever wrote it (`source`
     `user` or `factory`);
   - every opportunity that is `accepted`, `planned` or `in_progress` but has no
     scores or no `done_criteria` (it got in without an evaluation);
   - any ids named in the arguments.
   If there are none, skip to step 5.
3. For each one, insert a `factory_runs` row (`stage = 'evaluate'`,
   `agent = 'opportunity-evaluator'`, `status = 'started'`, `opportunity_id`),
   then launch the `opportunity-evaluator` subagent with the opportunity id.
   Evaluate them one after another in `seq` order, not in parallel: each
   evaluation compares against the scores already written.
   For an opportunity that is already `planned` or `in_progress`, tell the
   evaluator to write scores, `done_criteria` and caps but to leave `status` as
   it is.
4. When each returns, confirm the opportunity row now has three scores,
   `done_criteria`, `max_tasks`, `budget_usd`, `long_horizon`, a status and
   `eval_notes`. Update
   the run row to `passed` with the agent's one-line result and
   `finished_at = now()`. If the agent did not finish, mark the run `failed`
   with the reason and leave the opportunity as it was.
5. **Rank.** Do this yourself, in one statement, over every opportunity of the
   project that is `accepted`, `planned` or `in_progress`. Order by:
   opportunities already `in_progress` or `planned` first (finish what is
   started), then `roi_score * 2 - cost_score - risk_score` descending, then
   `roi_score` descending, then `seq`. Then move any opportunity above one it
   depends on (its `eval_notes` say what it depends on) to just below it. Write
   `rank` 1, 2, 3 and so on; set `rank = null` on `rejected` and `done` rows.
6. **Check the scores discriminate.** If more than half of the open
   opportunities share the same `roi_score`, say so plainly in the report and
   re-launch the evaluator on the tied ones with the instruction to break the
   tie; do this once.
7. Print a table in rank order: rank, seq, title, return, cost, risk, caps
   (marked "checkpoints" where `long_horizon` is true), decision, main reason. Show each opportunity's `done_criteria` under it. Then
   say which opportunity `/factory-plan` will take first, and ask the owner to
   correct any finish line or cap that looks wrong (they own both).
