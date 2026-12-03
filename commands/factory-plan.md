---
description: Turn accepted opportunities into a draft task plan, then stop for approval
argument-hint: "[project] [opportunity seq numbers, e.g. 1-5; default: the next accepted one]"
---

## Project

Before anything else, read `factory/PROJECTS.md` and settle which ONE project
this command is for. Everything below is scoped to that project: its rows
(`project = '<project>'`), its `<project folder>` and its checks. Name the
project in every subagent prompt.

## Tracing

Before anything else, read `factory/TRACING.md` and follow it for this whole
command: open a trace with a root span, open and close one span per subagent
launch or check, record the usage the Agent tool reports and the hypothetical
cost, and log an event at each transition. End your report with the trace id,
total time, total tokens and total hypothetical cost.

Plan work for: $ARGUMENTS (an optional project name, then opportunity numbers)

1. Read `<project folder>/config.json`. Pick the opportunities to plan: the ones named in
   the arguments, otherwise the lowest-`rank` opportunity with `status = 'accepted'`
   (lowest `seq` if none has a rank yet).
   Only `accepted` opportunities that have scores and `done_criteria` can be
   planned; if one named is still `proposed`, or has no scores or no finish
   line, say to run `/factory-evaluate` first. This holds even when the owner
   has told the factory to keep building without approvals.
   Before planning something new, look at `factory_opportunity_progress`: if an
   opportunity that is `in_progress` has no open tasks left, close it or ask
   the owner about it first (see "Closing opportunities" in `/factory-run`)
   rather than leaving it open behind the new plan.
2. Map: log a run (`stage = 'map'`) and launch `codebase-mapper` to write or
   refresh `<project folder>/CODEBASE.md`. Skip this if the file is newer than the last
   merged change.
3. Plan: for each opportunity in `seq` order, log a run (`stage = 'plan'`) and
   launch `task-planner` with its id. Plan them one after another, not in
   parallel, so later plans can depend on earlier tasks.
4. Check the result yourself: every new task has a spec and testable acceptance
   criteria, dependencies point at real tasks, and there are no cycles
   (a recursive query over `factory_task_deps`). Fix or re-run what fails.
5. Show the owner the plan: tasks in execution order with dependencies, any
   "Decision needed" items first, and a rough size for the whole plan.
6. STOP. Do not start implementation. Tell the owner to reply with approval or
   changes, or to run `/factory-approve`. This is the factory's one routine human
   gate.
