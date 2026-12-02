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

## Pick the next task

Claim the next task in ONE statement, so that two runs on the same project can
never take the same task:

```sql
update factory_tasks t
set status = 'in_progress', started_at = now(), attempts = attempts + 1, updated_at = now()
where t.id = (
  select c.id from factory_tasks c
  where c.project = '<project>' and c.status = 'approved'
    and not exists (
      select 1 from factory_task_deps d join factory_tasks p on p.id = d.depends_on_task_id
      where d.task_id = c.id and p.status <> 'done')
  order by c.priority, c.id
  limit 1 for update skip locked)
returning t.id, t.title;
```

If it returns no row, nothing is ready: report why (nothing approved, or
everything is waiting on a blocked task) and stop. Never pick up a task that is
already `in_progress`; another run owns it.

## For each task

1. **Start.** The claim above already set `status = 'in_progress'`,
   `started_at` and `attempts`. Create branch `factory/task-<id>-<slug>` from the
   up-to-date default branch and store it in `branch`.
2. **Tests** (`stage = 'test'`). Launch `test-writer`. Confirm it committed tests
   that fail for the right reason.
3. **Implement** (`stage = 'implement'`). Launch `implementer`. If it replies
   `BLOCKED:`, go to "Blocked". If it says a test is wrong, send that back to
   `test-writer` once, then continue.
4. **Checks** (`stage = 'checks'`). Run the lint, type-check and test commands
   from `<project folder>/config.json` yourself. Any failure goes back to `implementer`
   with the output.
5. **Review** (`stage = 'review'`). Set `status = 'in_review'`. Launch a fresh
   `reviewer`. On `CHANGES`, send the must-fix findings to `implementer`, re-run
   checks, and review again with another fresh reviewer.
6. **UX** (`stage = 'ux'`). Only if the task changes something a user sees or
   `test-writer` listed manual checks: launch `ux-validator`. Handle `CHANGES` the
   same way as a review.
7. **Merge** (`stage = 'merge'`). Push the branch and open a pull request whose
   body lists the acceptance criteria and how each was verified. Store `pr_url`.
   If `auto_merge` is `true`, merge it and delete the branch; if `false`, leave
   it open for the owner. Either way set `status = 'done'`,
   `finished_at = now()` once the pull request is open and every stage passed.
8. **Feed the loops.**
   - Each `[follow-up]` and implementer follow-up becomes a new task on the same
     opportunity with `created_by = 'validator'`: `approved` if it is a defect in
     work already approved, `draft` if it adds scope.
   - Each `NEW_OPPORTUNITIES` item becomes a `factory_opportunities` row with
     `source = 'factory'`, `status = 'proposed'`, on this project unless it
     plainly belongs to another project in `factory/PROJECTS.md` terms.
   - If every task of the opportunity is `done`, set the opportunity to `done`.

## Attempt limit

Steps 3 to 6 may loop. When a task has used `max_attempts_per_task` full attempts
without passing, go to "Blocked" rather than trying again.

## Blocked

Set `status = 'blocked'` and write `blocked_reason` as one specific question or
request the owner can answer in a sentence. Push the branch so the work is not
lost. Move on to the next ready task that does not depend on this one.

## Finish

Stop at the task limit or when nothing is ready. Then refresh the owner's report
(`stage = 'report'`): launch `reporter` with this run's trace id, open a pull
request from its branch and merge it like any other (it touches only
`<project folder>/REPORT.md`). Finally report: tasks done (with pull request links),
tasks blocked (with the question for each), new tasks and opportunities
created, what `/factory-run` would pick up next, and the link to
`<project folder>/REPORT.md`.
