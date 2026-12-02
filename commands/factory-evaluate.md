---
description: Score and filter every proposed opportunity for one project
argument-hint: "[project]"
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

Evaluate the factory's proposed opportunities.

1. Read `<project folder>/config.json`.
2. Select opportunities for this project with `status = 'proposed'`, ordered by
   `seq`. If there are none, say so and stop.
3. For each one, insert a `factory_runs` row (`stage = 'evaluate'`,
   `agent = 'opportunity-evaluator'`, `status = 'started'`, `opportunity_id`),
   then launch the `opportunity-evaluator` subagent with the opportunity id.
   Independent opportunities can be evaluated in parallel.
4. When each returns, confirm the opportunity row now has three scores, a status
   of `accepted` or `rejected`, and `eval_notes`. Update the run row to `passed`
   with the agent's one-line result and `finished_at = now()`. If the agent did
   not finish, mark the run `failed` with the reason and leave the opportunity
   `proposed`.
5. Print a table: seq, title, return, cost, risk, decision, main reason. Then say
   which opportunities `/factory-plan` will take first.
