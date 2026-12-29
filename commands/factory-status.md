---
description: Show where every opportunity and task stands for one project, or all
argument-hint: "[project | all]"
---

## Project

Before anything else, read `factory/PROJECTS.md` and settle which ONE project
this command is for. Everything below is scoped to that project: its rows
(`project = '<project>'`), its `<project folder>` and its checks. Name the
project in every subagent prompt.

Arguments: $ARGUMENTS

Report the factory's state for the project. Read only; change nothing. This is
the one command that may cross projects: with the argument `all`, skip the
sections below and print one line per project in the database (tasks by status,
anything blocked or running, tokens and hypothetical cost) so the owner can
compare them.

1. Opportunities from `factory_opportunity_progress`, open ones in `rank` order
   then the rest by `seq`: status, tasks done / total, follow-up tasks, tasks
   worked against `max_tasks`, spend against `budget_usd`, and reviews failed /
   run, and the headline and date of its newest written report from
   `factory_plan_report_latest`, if it has one. For a `long_horizon` opportunity show its last checkpoint's measures
   instead of a cap warning. Mark any that is at or over a cap, any that is `in_progress` with no
   open tasks (ready to close), and any that is open without scores or
   `done_criteria`.
2. Tasks that need the owner first: `blocked` (with `blocked_reason`), `draft`
   planned tasks (awaiting approval) and `draft` follow-ups (awaiting triage),
   counted per opportunity.
3. Tasks `in_progress` or `in_review`, and the next three `approved` tasks whose
   dependencies are all `done`.
4. The last ten rows of `factory_runs`, newest first, and any stage that failed
   in the last 24 hours.

5. Anything running right now: spans with `status = 'started'`, how long each has
   been running, and its latest event from `factory_events`. Flag any span
   started more than an hour ago as probably abandoned. Then the tracing gaps
   of the last seven days from `factory_trace_gaps`, counted by `gap`.
6. Totals from `factory_run_facts` where `kind = 'stage'`: time, tokens and
   hypothetical cost overall, by stage, and by tag (`factory_tag_metrics`).

End with one line: the single most useful thing the owner could do next.
