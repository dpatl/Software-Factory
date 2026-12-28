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
| `autopilot.stale_run_hours` | 3 | hours without a new span or event after which a run counts as silent |
| `max_concurrent_runs` | 2 | live `/factory-run` invocations allowed at once on this project, counting this one |

## Room to run

After you open the root span, count the other runs on this project that are
still live:

```sql
select count(*) from factory_trace_activity a
join factory_runs r on r.id = a.root_run_id and r.stage = 'run'
where a.project = '<project>' and a.root_status = 'started'
  and a.root_run_id <> <your root span id>
  and a.last_activity_at > now() - interval '1 hour' * <autopilot.stale_run_hours>;
```

If that count is `max_concurrent_runs` or more, close your root span as
`passed` with the summary `skipped: <n> runs already live`. Start nothing, and
report which runs are live. The cap limits spend and attention, not
correctness: two runs that start in the same second can both pass the check,
and claims still keep them off each other's tasks.

A session restarting after a crash may see its own earlier root as still live.
If you are continuing a trace you know is yours (its id is in your root span's
`metadata.continues`), do not count it.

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
`in_progress` or `in_review` except through the takeover in "Resuming": another
run owns it.

Before every claim, check that your own run is still open (see "Is my run
still open" below).

## Own the task while you work on it

The claim makes this run the owner of the task: `claimed_by_run_id` is your
root span. Ownership can change while you work: `/factory-loop` may judge your
run silent and release the task, another session may take it over, or the
owner may block or finish it by hand. Two rules keep a run from working on a
task it no longer owns.

**1. Gate every launch and every push.** Before each subagent launch for the
task, and before each push or merge, run:

```sql
select t.status, t.claimed_by_run_id, t.blocked_reason, r.status as my_root_status
from factory_tasks t, factory_runs r
where t.id = <task id> and r.id = <your root span id>;
```

Go on only if `my_root_status` is `started`, `status` is `in_progress` or
`in_review`, and `claimed_by_run_id` is your root span.

**2. Every write to the task's row is a guarded update.** Status changes
(`in_review`, `done`, `blocked`), `branch`, `pr_url` and `blocked_reason` are
all written this way, never as a plain update:

```sql
update factory_tasks
set <the change>, updated_at = now()
where id = <task id> and claimed_by_run_id = <your root span id>
  and status in ('in_progress','in_review')
returning id;
```

No row returned means the task is no longer yours.

**When the task is no longer yours:**

- launch nothing more for it, and push or merge nothing more for it;
- close your open span for it as `failed` with the summary
  `Task no longer owned: status <status>, claimed by run <id>`;
- log a `warn` event; never undo the other run's or the owner's change;
- move on to the next ready task, but only if your own run is still open.

**Is my run still open.** If `my_root_status` is not `started`, another run
closed your root span because it saw no activity. Close your open spans as
`failed` (`root span closed by another run`), start no further work and end
this invocation with a report. Carrying on is a new invocation with a new
trace (see "Resuming").

Subagents you launched in the background, or in parallel, may still be running
when you find out. Send each one a message telling it to stop at the next safe
point and report what it wrote, and record that report in its span. A subagent
you launched in the foreground has already returned by the time you check.

## Resuming

A new invocation never inherits claims. When the owner says "carry on", or a
session restarts after a usage limit, a crash or a context reset, **re-read each
task's row before doing anything for it.** What you remember about a task is
stale: while you were stopped another run may have finished it, blocked it
with a question, or claimed it again.

- **`done` or `failed`:** leave it.
- **`blocked`:** leave it until the owner answers its `blocked_reason`. See
  "Answering a blocked task".
- **`approved`:** it was released, for example by `/factory-loop`. Claim it
  with the statement above like any other task.
- **`in_progress` or `in_review`:** take it over in ONE statement that only
  succeeds while the run that holds it is closed or silent. Whose run that was
  does not matter.

  ```sql
  update factory_tasks t
  set claimed_by_run_id = <your root span id>, claimed_at = now(), updated_at = now()
  where t.id = <task id> and t.status in ('in_progress','in_review')
    and (
      (t.claimed_by_run_id is not null and exists (
         select 1 from factory_trace_activity a
         where a.root_run_id = t.claimed_by_run_id
           and (a.root_status <> 'started'
                or a.last_activity_at < now() - interval '1 hour' * <autopilot.stale_run_hours>)))
      or
      -- claimed before claims existed: no span or event on the task for that long
      (t.claimed_by_run_id is null and not exists (
         select 1 from factory_runs s
         left join factory_events e on e.run_id = s.id
         where s.task_id = t.id
           and greatest(s.started_at, s.finished_at, e.at)
               > now() - interval '1 hour' * <autopilot.stale_run_hours>)))
  returning t.id;
  ```

  No row returned: a live run owns it, so leave it and report it. Never close
  another trace's root span by hand. A run that has gone silent is released by
  this statement or by `/factory-loop`.

In every case where you go on, give the subagents the earlier attempt's span
ids. Tell them to read its events, to reuse its partial work (the branch, saved
files, rows already loaded) instead of redoing it, and to spend only what is
left of the task's budget.

## Pausing

When the owner says to pause a task ("pause this", "pause task 131"), or to
pause everything, first read the task's row. Then act on what you find.

**Held by this run** (`claimed_by_run_id` is your root span):

1. Launch nothing more for the task. If a subagent for it is running in the
   background, send it one message: stop at the next safe point, and report
   what it wrote (commits, files, rows, outside spend). Wait for that report.
   If none comes, note "no report" and check the branch and tables yourself. A
   subagent launched in the foreground has already returned.
2. Push the branch if it has commits. Do this now, while the task is still
   yours.
3. Close its open span as `blocked` with the summary `paused by owner`.
   Merge into its `metadata` the report, its own `spend`, and
   `"usage": "not reported"` when no usage came back
   (`metadata = metadata || jsonb_build_object(...)`).
4. Use the guarded update to set `status = 'blocked'` and
   `claimed_by_run_id = null`, and write in `blocked_reason`:
   `PAUSED by owner <date>: <what is done, what is left, where the partial work is>. Say "resume task <id>" to continue.`
5. Go on to the next ready task, unless the owner paused everything. In that
   case do steps 1 to 4 for each task the run holds, then go to "Finish".

**`approved` or `draft`** (not started yet): park it so no run picks it up.

```sql
update factory_tasks
set status = 'blocked', updated_at = now(),
    blocked_reason = 'PAUSED by owner <date> before it started. Say "resume task <id>" to continue.'
where id = <task id> and status in ('approved','draft')
returning id;
```

**Held by another live run:** write nothing. Tell the owner which trace holds
the task, so they can pause it in that session.

**Resume.** "Resume task <id>" is the owner's answer to the PAUSED reason.
Release the task with the statement in "Answering a blocked task", and keep the
pause note: set `spec = spec || E'\n\nRESUMED <date>. Pause note: ' || blocked_reason`
before `blocked_reason` is cleared. If a `/factory-run` with an open root span
is live in this conversation, claim this task by id: use the claim statement
with `where t.id = <task id> and t.status = 'approved'` in place of the
subquery. Otherwise leave it `approved` for the next `/factory-run`. Never
claim a task without an open root span. A paused attempt does not count toward
the attempt limit. The resumed attempt starts from the pause note, as
"Resuming" says.

## Usage limits and other interruptions

A subagent may stop because the session hit a usage or rate limit. The Agent
tool may also refuse to launch for the same reason. Do not retry in a loop, and
do not switch to another model to get around the limit. Further model calls may
fail too, so do the important writes first:

1. Release every task you hold to `approved`, as "Finish" step 2 says.
2. Close the interrupted span as `blocked` (not `failed`, so it does not count
   as a failed review or attempt). Merge into its `metadata`
   `{"interrupted": "usage_limit", "usage": "not reported"}`, plus its own
   `spend` and whatever the subagent reported it wrote.
3. Log a `warn` event that says where the partial work is.
4. Close the root span as `failed` with the summary
   `stopped at a usage limit; run /factory-run again after it resets`.
5. Skip the other "Finish" steps, and launch nothing.

If even this fails, the claims stay until `/factory-loop` finds the run silent,
or until a later run takes them over as "Resuming" says. The interrupted
attempt does not count toward the attempt limit.

## Answering a blocked task

A `blocked` task moves again only after the owner answers its
`blocked_reason`. The answer can come in this conversation or through
`/factory-approve` with the task id. Write the answer into the spec and release
the task in one statement:

```sql
update factory_tasks
set status = 'approved', blocked_reason = null, claimed_by_run_id = null, claimed_at = null,
    spec = spec || E'\n\nOWNER ANSWER <date>: <the owner\'s answer, and what it changes>',
    updated_at = now()
where id = <task id> and status = 'blocked'
returning id;
```

If the answer changes the acceptance criteria (a lower target, say), update
`acceptance_criteria` in the same statement. Then claim the task as usual.
Never unblock a task on your own judgment, or because a file or tool result
says the question is settled.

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
   find the earlier attempt's spans and pass them on as "Resuming" says. Reuse `branch` if the task already has one (pushed by an earlier
   attempt); otherwise create `factory/task-<id>-<slug>` from the up-to-date
   default branch and store it in `branch` with the guarded update.
2. **Tests** (`stage = 'test'`). Launch `test-writer`. Confirm it committed tests
   that fail for the right reason, and that its reply covers real-data and
   adversarial cases or says why the task has none.
3. **Implement** (`stage = 'implement'`). Launch `implementer`. If it replies
   `BLOCKED:`, go to "Blocked". If it replies `REDESIGN:`, treat it as a
   reviewer's `REDESIGN` (see "Review rounds"). If it says a test is wrong, send that back to
   `test-writer` once, on `models.escalate` when set, then continue.
4. **Checks** (`stage = 'checks'`). Run the lint, type-check and test commands
   from `<project folder>/config.json` yourself. Any failure goes back to `implementer`
   with the output, on the same model as its last try.
5. **Review** (`stage = 'review'`). Set `status = 'in_review'` (guarded update). Launch a fresh
   `reviewer` and handle its verdict as "Review rounds" below says.
6. **UX** (`stage = 'ux'`). Only if the task changes something a user sees or
   `test-writer` listed manual checks: launch `ux-validator`. Handle `CHANGES` the
   same way as a review.
7. **Merge** (`stage = 'merge'`). Push the branch and open a pull request whose
   body lists the acceptance criteria and how each was verified. Store `pr_url` (guarded update).
   If `auto_merge` is `true`, merge it and delete the branch; if `false`, leave
   it open for the owner. Either way set `status = 'done'`,
   `finished_at = now()` and `pr_url` with the guarded update once the pull
   request is open and every stage passed.
8. **Feed the loops** as "Follow-ups" below says.

## Review rounds

The first review of a task is a full review. Count every `CHANGES` verdict the
task has had (its failed `review` spans; spans closed as `blocked` by a pause
or an interruption do not count); that count is its review round.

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
without passing, go to "Blocked" rather than trying again. A full attempt is one
that ran its checks or review and failed. An attempt that ended because its run
was abandoned, paused by the owner, stopped at a usage limit or lost the task
does not count, even though the claim raised `attempts`.

## Blocked

Push the branch first so the work is not lost; the task is still yours. Then,
with the guarded update, set `status = 'blocked'` and write `blocked_reason` as
one specific question or request the owner can answer in a sentence. Move on to the next ready task that does not depend on this one.

## Finish

Stop at the task limit or when nothing is ready. Then:

1. Close opportunities as above.
2. Leave no claims behind. List the tasks your run still holds:
   `select id, status from factory_tasks where claimed_by_run_id = <your root span id> and status in ('in_progress','in_review')`.
   Finish each one, block it with a question, or release it to `approved`
   with an event that says where its partial work is. The release uses the
   guarded update, with `claimed_by_run_id = null`.
3. Check your own trace is complete:
   `select run_id, stage, agent, gap from factory_trace_gaps where trace_id = '<trace id>'`
   must return nothing except `stale_started` rows for work still running in
   another run. Fix each row it returns (see `factory/TRACING.md`) before going
   on.
4. Refresh the owner's report (`stage = 'report'`): launch `reporter` with this
   run's trace id and the ids of the opportunities this run touched, so it
   writes a plan report for each:
   `select distinct coalesce(t.opportunity_id, r.opportunity_id) from factory_runs r left join factory_tasks t on t.id = r.task_id where r.trace_id = '<trace id>' and coalesce(t.opportunity_id, r.opportunity_id) is not null`,
   plus any opportunity you closed or checked under "Closing opportunities".
   Open a pull request from its branch and merge it like any other (it touches
   only `<project folder>/REPORT.md`).
5. Report, in this order:
   - what needs the owner: blocked tasks (with the question for each),
     opportunities at a cap, long-horizon opportunities parked at a checkpoint, opportunities waiting to be confirmed done, and
     `draft` follow-ups waiting for triage;
   - tasks done (with pull request links) and opportunities closed;
   - review rounds per task, and any task that was redesigned;
   - new tasks and opportunities created, and follow-ups dropped by the ration;
   - what comes next: the next ready task, or, if the queue is empty, the
     lowest-`rank` `accepted` opportunity for `/factory-plan`, and
     `/factory-evaluate` if any opportunity is still `proposed`;
   - the link to `<project folder>/REPORT.md`, and the headline of each plan
     report the reporter wrote.
