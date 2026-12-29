# Projects

One factory database serves many projects. Every factory row carries a `project`
name, and every command and agent works on exactly ONE project at a time. These
rules keep runs on different projects from touching each other's work.

## Which project am I working on

- **Commands.** If the first word of the command's arguments is the name of a
  project in this repo, that is the project and the rest are the command's own
  arguments (`/factory-run web-app 3`). If no project is named and the repo has
  exactly one project, use it. If the repo has more than one and none is named,
  STOP and ask the owner which. Never guess and never work on two in one command.
- **Subagents.** The orchestrator names the project in your prompt. If it did
  not, stop and say so. Do not read it from a config file yourself.
- Say the project name in the first line of every reply and report.

## The project folder

Each project has a folder holding its `config.json`, `CODEBASE.md` and
`REPORT.md`. Wherever the factory's instructions say `<project folder>`:

- `factory/<project>/` if that folder exists;
- otherwise `factory/`, but only if `factory/config.json` has `"project"` equal
  to this project's name (a repo's original project).

The projects in a repo are the `project` values of `factory/config.json` and of
every `factory/*/config.json`. If the named project has no folder, stop: it is
not installed in this repo. `factory/TRACING.md` and this file are shared.

## Scope rules

1. **Rows.** Every read of `factory_opportunities`, `factory_tasks`,
   `factory_runs`, `factory_events` and `factory_plan_reports` that selects work to do filters on
   `project = '<project>'`. Every insert sets `project` to the same value. Before
   acting on an opportunity or task id you were given, check its `project`
   matches; if it does not, stop and report it instead of doing the work.
2. **Never write another project's rows.** No status changes, follow-up tasks or
   events on another project. An idea that belongs to another project becomes a
   `proposed` opportunity on that project with `source = 'factory'`, and nothing
   else.
3. **Dependencies stay inside a project.** If a task needs something another
   project must build first, mark it `blocked` with that as the reason.
4. **Files.** `paths` in the project's `config.json` lists the parts of the repo
   this project owns (`null` means the whole repo). Change files only inside
   those paths and the project folder. A needed change outside them is a blocker
   or a new opportunity for the owning project, not something to do quietly.
5. **Checks.** Run the `checks` from this project's `config.json`, not another
   project's.
6. **Branches.** Task branches are `factory/task-<id>-<slug>` (task ids are
   unique across projects). Report branches are
   `factory/report-<project>-<YYYY-MM-DD>`.
7. **One checkout per run.** Two runs at once in the same repo each need their
   own checkout (separate cloud sessions, or separate git worktrees locally).

## Looking across projects

Only the owner's analysis crosses projects. The same tables and the views
`factory_run_facts` and `factory_tag_metrics` hold every project, so:

```sql
select project, count(*) filter (where status = 'done') as done, count(*) as tasks
from factory_tasks group by project;

select project, stage, sum(total_tokens) as tokens, sum(est_cost_usd) as cost
from factory_run_facts where kind = 'stage' group by project, stage;
```
