---
description: One unattended pass for one project - evaluate, plan, approve what is clear, build, and say what needs the owner
argument-hint: "[project] [max number of tasks; default from the project's config.json]"
---

## Project

Before anything else, read `factory/PROJECTS.md` and settle which ONE project
this command is for. Everything below is scoped to that project: its rows
(`project = '<project>'`), its `<project folder>` and its checks. Name the
project in every subagent prompt.

Arguments: $ARGUMENTS (an optional project name, then an optional task limit)

This command is how the factory runs with nobody watching, usually from a
schedule. It does one pass and ends. It adds no rules of its own to the other
commands: each step below IS that command, so read its file in
`.claude/commands/` and follow it in full, tracing included (each step opens
its own trace). Nobody is there to answer, so never stop to ask a question:
where another command says "ask the owner", leave the item waiting and list it
in the final report instead.

## Settings

Read `<project folder>/config.json`.

| Setting | Default | Meaning |
|---|---|---|
| `autopilot.approve` | `none` | Which planned tasks this command may approve without the owner: `none` (plans wait for `/factory-approve`), `clear` (see "Approve") or `all` |
| `autopilot.stale_run_hours` | 3 | A run with no new span or event for this long is treated as abandoned |

These settings are the owner's standing instruction. Never change them, and
never act as if `autopilot.approve` were wider than it is.

## 0. Is another pass running

Select this project's open root spans and their last sign of life:

```sql
select root_run_id, trace_id, root_started_at, last_activity_at
from factory_trace_activity
where project = '<project>' and root_status = 'started';
```

A run counts as live while its `last_activity_at` (newest span or event) is
within `stale_run_hours`, however long ago it started: long harvests and
rate-limited fetches are normal.

- One is live: another pass is working. Reply `NEEDS OWNER: no` and
  "skipped, another run is in progress", and end. Write nothing.
- Silent ones are abandoned. Close each with a guarded update, which closes
  it only while it is still silent, so a run that has just come back to life
  keeps its work:

  ```sql
  update factory_runs set status = 'failed', finished_at = now(),
         summary = 'abandoned, closed by /factory-loop'
  where id = <root_run_id> and status = 'started'
    and exists (select 1 from factory_trace_activity a
                where a.root_run_id = <root_run_id>
                  and a.last_activity_at < now() - interval '1 hour' * <stale_run_hours>)
  returning id;
  ```

  Only if it returns the row, close the run's open child spans the same way
  and release its tasks:

  ```sql
  update factory_tasks
  set status = 'approved', claimed_by_run_id = null, claimed_at = null, updated_at = now()
  where claimed_by_run_id = <root_run_id> and status in ('in_progress','in_review')
  returning id, branch;
  ```

  A task claimed before claims existed has no `claimed_by_run_id`. Release
  those that have gone just as quiet:

  ```sql
  update factory_tasks t
  set status = 'approved', updated_at = now()
  where t.project = '<project>' and t.claimed_by_run_id is null
    and t.status in ('in_progress','in_review')
    and not exists (
      select 1 from factory_runs s
      left join factory_events e on e.run_id = s.id
      where s.task_id = t.id
        and greatest(s.started_at, s.finished_at, e.at)
            > now() - interval '1 hour' * <stale_run_hours>)
  returning id, branch;
  ```

  For each released task, log an `info` event that names the abandoned run,
  its branch and its last events, so the next attempt picks up the partial work
  instead of redoing it. Then carry on.

## 1. Evaluate

If any opportunity is `proposed`, or is open without scores or `done_criteria`,
do `/factory-evaluate`. Otherwise skip it.

## 2. Plan

Plan only when the project has nothing to build: no task is `approved` and
ready, and no planned task is waiting as `draft`. Then do `/factory-plan` for
the next opportunity (its own rule picks which). If there is nothing accepted
to plan, skip it.

## 3. Approve

Act only as far as `autopilot.approve` allows. With `none`, skip this step.

With `clear`, approve each `draft` task that the planner created
(`created_by = 'planner'`) unless one of these holds, in which case leave it
`draft`:

- its spec has a "Decision needed" item with no answer written in;
- it would delete or overwrite data, drop or rename a table or column, or
  remove files that are not build output;
- it would spend money or paid credits beyond a budget already in the config,
  or needs a credential, account or secret that does not exist yet;
- it changes files outside the project's `paths`, or changes the factory's own
  settings, commands or agents;
- it depends on a task that is being left `draft`.

With `all`, approve every planner task; for a "Decision needed" item choose the
option the planner recommended and write "Decided by autopilot: <choice>" into
the spec. The data, money, credential and out-of-paths exclusions above still
apply.

Follow-up tasks (`created_by = 'validator'`) are never approved here; the
`followups.auto_approve` rule in `/factory-run` already decides those.

For what you approve, do steps 3 and 4 of `/factory-approve`, and log one event
per task: "Approved by autopilot (`autopilot.approve` = <value>)". This setting
is the owner's say-so that `/factory-approve` requires.

## 4. Build

Do `/factory-run` with the task limit. Where it would ask the owner (an
opportunity at its cap, a blocked task), leave the row in the waiting state it
describes and move on to the next ready task.

## 5. Report

Reply in exactly this shape, and nothing after it:

```
NEEDS OWNER: yes | no
PROJECT: <project>
DID: <one line: evaluated N, planned N tasks, approved N, built N, merged PR links>
WAITING ON OWNER:
- <task or opportunity id and title> -> <the one question or decision, answerable in a sentence>
NEXT: <what the next pass will pick up, or "nothing to do">
```

`NEEDS OWNER` is `yes` when anything is listed under `WAITING ON OWNER`: a
blocked task, a draft task left unapproved in step 3, an opportunity at its
cap, or a parked long-horizon opportunity. List only what is new or still
unanswered; do not pad it. If the pass found nothing to do at all, say so in
`DID` and skip the report refresh in `/factory-run`.
