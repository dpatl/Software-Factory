---
description: Build approved tasks - tests, implementation, checks, review, UX check, pull request
argument-hint: "[project] [max number of tasks; default from the project's config.json]"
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

Run the factory. Arguments: $ARGUMENTS (an optional project name, then an
optional task limit; the limit defaults to `max_tasks_per_run`).

You are the orchestrator. Subagents cannot launch other subagents, so you launch
each one, read its reply, and update Supabase yourself. Log every stage to
`factory_runs` (started, then passed / failed / blocked with a short summary).

## Settings and their defaults

Read `<project folder>/config.json`. A project set up before these settings
existed may not have them; use the default then.

| Setting | Default | Meaning |
|---|---|---|
| `max_review_rounds` | 2 | `CHANGES` verdicts a task may get before it is redesigned instead of patched again |
| `opportunity_caps.max_tasks` | 15 | tasks worked per opportunity, unless the opportunity row sets `max_tasks` |
| `opportunity_caps.budget_usd` | 40 | hypothetical spend per opportunity, unless the row sets `budget_usd` |
| `followups.max_per_task` | 3 | follow-up tasks one task may create |
| `followups.auto_approve` | `defects` | which follow-ups skip the owner: `defects`, `none` or `all` |

## Pick the next task

Claim the next task in ONE statement, so that two runs on the same project can
never take the same task. A task is only ready while its opportunity is under
both of its caps, or is marked `long_horizon`:

```sql
update factory_tasks t
set status = 'in_progress', started_at = now(), attempts = attempts + 1, updated_at = now(),
    claimed_by_run_id = <your root span id>, claimed_at = now()
where t.id = (
  select c.id from factory_tasks c
  where c.project = '<project>' and c.status = 'approved'
    and not exists (
      select 1 from factory_task_deps d join factory_tasks p on p.id = d.depends_on_task_id
      where d.task_id = c.id and p.status <> 'done')
    and exists (
      select 1 from factory_opportunity_progress g
      where g.opportunity_id = c.opportunity_id
        and (g.long_horizon
          or (g.tasks_worked < coalesce(g.max_tasks, <opportunity_caps.max_tasks>)
              and g.spent_usd < coalesce(g.budget_usd, <opportunity_caps.budget_usd>))))
  order by c.priority, c.id
  limit 1 for update of c skip locked)
returning t.id, t.title;
```

If it returns no row, nothing is ready: report why (nothing approved,
everything is waiting on a blocked task, or the remaining tasks belong to an
opportunity that reached a cap) and stop. Never pick up a task that is already
`in_progress`; another run owns it.

## Own the task while you work on it

The claim makes this run the owner of the task: `claimed_by_run_id` is your
root span. Ownership can change while you work. Another session may take over a
run it thinks is dead, `/factory-loop` may release it, or the owner may block
or finish the task by hand. So check before you act, every time:

```sql
select status, claimed_by_run_id, blocked_reason from factory_tasks where id = <task id>;
```

Run it **before each subagent launch** for the task and **before each write** to
its row, branch or pull request (status changes, push, merge). Go on only if
`status` is `in_progress` or `in_review` and `claimed_by_run_id` is your root
span. Otherwise the task is no longer yours:

- launch nothing more for it, and push or merge nothing more for it;
- close your open span for it as `failed` with the summary
  `Task no longer owned: status <status>, claimed by run <id>`;
- log a `warn` event, never undo the other run's or the owner's change, and
  move on to the next ready task.

A subagent that is already running when you find this out gets one message
telling it to stop at the next safe point and report what it wrote; record
that report in the span.

## Resuming

A new invocation never inherits claims, not even its own. When the owner says
"carry on", or a session restarts after a usage limit, a crash or a context
reset, **re-read each task's row before doing anything for it.** What you
remember about a task is stale: while you were stopped another run may have
finished it, blocked it with a question, or claimed it again.

- `done`, `failed` or `blocked`: leave it. A `blocked` task is only picked up
  again after the owner answers its `blocked_reason`, by `/factory-approve` or
  by the owner in so many words.
- `approved`: it was released (for example by `/factory-loop`). Claim it with
  the statement above like any other task.
- `in_progress` or `in_review` and claimed by an earlier run of yours: take it
  over in ONE statement that only succeeds while that run is closed or silent:

  ```sql
  update factory_tasks t
  set claimed_by_run_id = <your root span id>, claimed_at = now(), updated_at = now()
  where t.id = <task id> and t.status in ('in_progress','in_review')
    and t.claimed_by_run_id = <old root span id>
    and exists (
      select 1 from factory_trace_activity a
      where a.root_run_id = <old root span id>
        and (a.root_status <> 'started'
             or a.last_activity_at < now() - make_interval(hours => <autopilot.stale_run_hours>)))
  returning t.id;
  ```

  If the old root span is your own earlier trace and you know it is dead,
  close it first (`failed`, summary `superseded by trace <new trace id>`), so
  the statement can succeed. No row returned: someone else owns it; leave it.
- In every case where you go on, give the subagents the earlier attempt's span
  ids and tell them to read its events and reuse its partial work (branch,
  saved files, rows already loaded) instead of redoing it, and to spend only
  what is left of the task's budget.

**An opportunity at its cap is a question for the owner, not a failure.** Log a
`warn` event, leave its tasks `approved`, and put it in the final report with
tasks worked, spend, what its `done_criteria` still lack, and the choice: raise
the cap, close it as it stands, or re-plan what is left. Never raise a cap
yourself. A general "keep building without approvals" from the owner does not
raise caps.

## Long-horizon opportunities

Some work is meant to run long: gathering data, processing a backlog, anything
whose finish line is a quantity and where each task adds measurable units. An
opportunity with `long_horizon = true` is not stopped by its caps. Its caps are
**checkpoints** instead: what matters is not how much it has spent but whether
the spending still buys progress.

- **When.** After each merge on a long-horizon opportunity, check whether
  `tasks_worked` has passed another multiple of its `max_tasks`, or `spent_usd`
  another multiple of its `budget_usd` (the config defaults when null), since
  its last checkpoint event.
- **Measure.** At a checkpoint, measure every `done_criteria` quantity with a
  query and log one `info` event on the opportunity:
  `message = 'Checkpoint <n> for opportunity <id>'`,
  `data = {"checkpoint": n, "opportunity_id": id, "tasks_worked": .., "spent_usd": .., "measures": {"<criterion>": <number>, ...}}`.
  Compare with the previous checkpoint's `measures` (the first compares with
  the numbers in `eval_notes` or `done_criteria` at the start).
- **Still moving** (any measure moved at least 10% of the way from its previous
  value to its target): carry on. Put the checkpoint in the final report as
  units gained per task and per dollar since the last one, so the owner can see
  the trend.
- **Stalled** (no measure moved that much): the work has hit diminishing
  returns or the approach has stopped working. Set `long_horizon = false`,
  which puts the opportunity back under its caps and so parks it, add a line
  to `eval_notes` (`Parked at checkpoint <n>: <what stopped moving>`), log a
  `warn` event, and ask the owner in the final report: change the approach,
  lower the target, or close it as it stands.

Everything else still applies to long-horizon work exactly as written: review
rounds and redesign, the follow-up ration and triage, and real spending limits
set by the owner (API credits, paid data) which are never yours to exceed.
Only the owner or `/factory-evaluate` sets `long_horizon`; never set it to
`true` yourself to get past a cap.

## For each task

1. **Start.** The claim above already set `status = 'in_progress'`,
   `started_at`, `attempts` and `claimed_by_run_id`. If `attempts` is above 1,
   find the earlier attempt's spans and pass them on as "Resuming" says. Create branch `factory/task-<id>-<slug>` from the
   up-to-date default branch and store it in `branch`.
2. **Tests** (`stage = 'test'`). Launch `test-writer`. Confirm it committed tests
   that fail for the right reason, and that its reply covers real-data and
   adversarial cases or says why the task has none.
3. **Implement** (`stage = 'implement'`). Launch `implementer`. If it replies
   `BLOCKED:`, go to "Blocked". If it replies `REDESIGN:`, treat it as a
   reviewer's `REDESIGN` (see "Review rounds"). If it says a test is wrong, send that back to
   `test-writer` once, then continue.
4. **Checks** (`stage = 'checks'`). Run the lint, type-check and test commands
   from `<project folder>/config.json` yourself. Any failure goes back to `implementer`
   with the output.
5. **Review** (`stage = 'review'`). Set `status = 'in_review'`. Launch a fresh
   `reviewer` and handle its verdict as "Review rounds" below says.
6. **UX** (`stage = 'ux'`). Only if the task changes something a user sees or
   `test-writer` listed manual checks: launch `ux-validator`. Handle `CHANGES` the
   same way as a review.
7. **Merge** (`stage = 'merge'`). Push the branch and open a pull request whose
   body lists the acceptance criteria and how each was verified. Store `pr_url`.
   If `auto_merge` is `true`, merge it and delete the branch; if `false`, leave
   it open for the owner. Either way set `status = 'done'`,
   `finished_at = now()` once the pull request is open and every stage passed.
8. **Feed the loops** as "Follow-ups" below says.

## Review rounds

The first review of a task is a full review. Count every `CHANGES` verdict the
task has had (its failed `review` spans); that count is its review round.

- **`PASS`.** Continue. `[nit]` findings go to `implementer` in one short pass
  (wording, comments, documentation only); re-run checks and do NOT review
  again.
- **`CHANGES`, round below `max_review_rounds`.** Send the must-fix findings,
  with their repro cases, to `implementer`, launched on `models.escalate` when
  that is set (see "Models" in `factory/TRACING.md`): a cheaper model gets the
  first try, a stronger one the fix. Re-run checks. Then launch a fresh
  `reviewer` in **re-review mode**: give it the earlier must-fix findings and the
  commit the last review saw. A re-review checks those findings and the fix diff
  only; see `reviewer`.
- **`CHANGES` at `max_review_rounds`, or `REDESIGN` at any round.** Stop
  patching. The approach is not converging, and another patch is the most
  expensive thing the factory can do. Redesign once:
  1. Log a `warn` event with the round count and the findings so far.
  2. Launch `task-planner` in redesign mode (`stage = 'plan'`, with the
     `task_id`), giving it the task, every must-fix finding from every round and
     the reviewer's `APPROACH` notes. It rewrites the task's `spec` and
     `acceptance_criteria` around a different approach, or splits the task.
  3. If the redesign needs an owner decision, go to "Blocked" with that question.
     Otherwise make sure the first line of the task's `spec` now reads
     `Redesigned after <n> review rounds: <one-line reason>`, keep the old
     branch pushed under `factory/task-<id>-<slug>-v1`, recreate the task's
     branch from the default branch, and start the task again from step 2.
     Review rounds count afresh from the redesign.
  4. A task is redesigned at most once; that first `spec` line is the marker.
     If a redesigned task reaches `max_review_rounds` again, go to "Blocked":
     ask the owner whether to accept the current behaviour, drop the task, or
     give a direction.

## Follow-ups

Follow-ups are how the factory drifts from the roadmap, so they are rationed.

- **From each task take at most `followups.max_per_task`.** Rank what the
  reviewer, `ux-validator` and implementer raised by effect on a user of the
  product, keep the top ones, and log the rest in one `info` event (titles
  only) so nothing is silently lost. Before inserting, look at the opportunity's
  existing tasks and skip anything already covered; add a note to that task
  instead.
- **Every follow-up is a new task** on the same opportunity with
  `created_by = 'validator'`, `origin_task_id` = the task that raised it, and
  `status = 'draft'`.
- **Then apply `followups.auto_approve`:**
  - `defects` (default): set to `approved` only a follow-up that is a defect in
    merged work which breaks one of that work's acceptance criteria or a safety
    rule, and tag it `type:fix`. Hardening, edge cases outside the criteria,
    refactors, documentation and new scope stay `draft`.
  - `none`: everything stays `draft`.
  - `all`: everything is `approved` (the factory's old behaviour).
  An owner instruction to keep building without approvals covers planned tasks.
  It changes this setting only if the owner says so about follow-ups.
- **Drafts wait for triage.** They are listed in the final report, grouped by
  opportunity, for `/factory-approve`.
- Each `NEW_OPPORTUNITIES` item becomes a `factory_opportunities` row with
  `source = 'factory'`, `status = 'proposed'`, on this project unless it
  plainly belongs to another project in `factory/PROJECTS.md` terms.

## Closing opportunities

After each merge, and once more before "Finish", look at every opportunity of
this project that is `in_progress`:

- If it has no task that is `approved`, `in_progress`, `in_review` or
  `blocked`, check its `done_criteria` one by one against the product (a query,
  a command, a file) and log the evidence in one event.
  - All hold: set `status = 'done'`. Remaining `draft` follow-ups stay as a
    backlog; they do not keep it open.
  - Some do not hold: leave it `in_progress` and say in the final report which
    criterion is unmet and whether a `draft` task covers it.
- An opportunity with no `done_criteria` cannot be closed by you: if all its
  tasks are `done`, ask the owner in the final report to confirm it is done or
  to state what is missing.

## Attempt limit

Steps 3 to 6 may loop. When a task has used `max_attempts_per_task` full attempts
without passing, go to "Blocked" rather than trying again.

## Blocked

Set `status = 'blocked'` and write `blocked_reason` as one specific question or
request the owner can answer in a sentence. Push the branch so the work is not
lost. Move on to the next ready task that does not depend on this one.

## Finish

Stop at the task limit or when nothing is ready. Then:

1. Close opportunities as above.
2. Check your own trace is complete:
   `select run_id, stage, agent, gap from factory_trace_gaps where trace_id = '<trace id>'`
   must return nothing except `stale_started` rows for work still running in
   another run. Fix each row it returns (see `factory/TRACING.md`) before going
   on.
3. Refresh the owner's report (`stage = 'report'`): launch `reporter` with this
   run's trace id, open a pull request from its branch and merge it like any
   other (it touches only `<project folder>/REPORT.md`).
4. Report, in this order:
   - what needs the owner: blocked tasks (with the question for each),
     opportunities at a cap, long-horizon opportunities parked at a checkpoint, opportunities waiting to be confirmed done, and
     `draft` follow-ups waiting for triage;
   - tasks done (with pull request links) and opportunities closed;
   - review rounds per task, and any task that was redesigned;
   - new tasks and opportunities created, and follow-ups dropped by the ration;
   - what comes next: the next ready task, or, if the queue is empty, the
     lowest-`rank` `accepted` opportunity for `/factory-plan`, and
     `/factory-evaluate` if any opportunity is still `proposed`;
   - the link to `<project folder>/REPORT.md`.
