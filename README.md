# AI Factory

A pipeline of Claude Code subagents that turns a list of opportunities into merged
pull requests. State lives in Supabase; the dashboard reads the same tables.

## Pipeline

```
opportunities ──► evaluate ──► plan ──► [you approve] ──► run
   (you write)    score+filter  tasks                      │
        ▲                         ▲                        ▼
        │                         │        tests ► implement ► checks ► review ► ux ► merge
        │                         └── new tasks (from review / ux) ──────┘
        └──────────── new opportunities (anything out of scope) ─────────┘
```

| Step | Command | Agent | What happens |
|---|---|---|---|
| Evaluate | `/factory-evaluate` | `opportunity-evaluator` | Scores each `proposed` opportunity 1-5 on return, cost and risk; marks it `accepted` or `rejected` with notes; writes its finish line and caps; ranks the open ones. |
| Plan | `/factory-plan` | `codebase-mapper`, `task-planner` | Refreshes the project's `CODEBASE.md`, then breaks accepted opportunities into `draft` tasks with dependencies and acceptance criteria. Stops for your approval. |
| Approve | `/factory-approve` | none | You approve the plan. `draft` tasks become `approved`, and the plan gets its first written report. |
| Run | `/factory-run` | `test-writer`, `implementer`, `reviewer`, `ux-validator`, `reporter` | Works through approved tasks whose dependencies are done, then refreshes the project's `REPORT.md` and writes a report on each plan the run touched. |
| Report | `/factory-report` | `reporter` | Rewrites the project's `REPORT.md`: where the product stands, what needs you, each recent change with why it was made and how it was tested, and what is next. Also writes a report for every plan whose report is missing or out of date. |
| Loop | `/factory-loop` | all of the above | One unattended pass: evaluate, plan, approve what `autopilot.approve` allows, run, then list what is waiting on you. Made for a schedule. |
| Status | `/factory-status` | none | Prints where everything stands. |

## States

Opportunity: `proposed` → `accepted` | `rejected` → `planned` → `in_progress` → `done`

Task: `draft` → `approved` → `in_progress` → `in_review` → `done`, or `blocked`
(needs you; see `blocked_reason`) or `failed` (gave up after the attempt limit,
or a follow-up dropped at triage).

## Where you come in

1. Write opportunities: insert rows into `factory_opportunities` (or just tell
   Claude "add an opportunity: ...").
2. Approve the task plan after `/factory-plan`.
3. Answer when a task is `blocked`: reply in the conversation or with
   `/factory-approve <task id>`. The factory writes your answer into the spec
   and sets the task back to `approved`.
4. Triage follow-ups with `/factory-approve`, and decide when an opportunity
   reaches a cap: raise it, close it, or re-plan.
5. Nothing else by default: `auto_merge` is `true`, so passing work merges on its
   own. Set it to `false` in the project's `config.json` to review pull requests yourself.

## Running unattended

`/factory-loop <project>` does one full pass with nobody watching, so a
schedule can run the factory for you (for example a scheduled Claude Code
session every few hours, one per project). It never stops to ask; whatever
needs you is left waiting and listed at the end under `NEEDS OWNER`.

`autopilot.approve` in the project's `config.json` says how much of the plan
gate you hand over:

- `none` (default): plans still wait for `/factory-approve`.
- `clear`: planned tasks approve themselves unless they have an open "Decision
  needed" item, would delete or overwrite data, spend beyond a set budget, need
  a new credential, or reach outside the project's `paths`. Those wait for you.
- `all`: every planned task is approved and open decisions take the planner's
  recommendation. The data, money, credential and paths exclusions still hold.

A pass that finds another pass still running skips itself, and one that finds
an abandoned run closes it and returns its task to the queue.

## How the factory knows when to stop

Left alone, review keeps finding things and the factory keeps polishing one
feature. Five rules keep it on the roadmap:

- **Every opportunity has a finish line and caps.** `/factory-evaluate` writes
  `done_criteria` (observable checks), `max_tasks` and `budget_usd` on the
  opportunity and ranks the open ones. `/factory-run` closes an opportunity
  when its criteria hold, and stops taking its tasks when it reaches a cap; it
  then asks you whether to raise the cap, close it or re-plan. You own the
  finish line and the caps: edit the row to change them.
- **Long-horizon work is checked, not capped.** An opportunity with
  `long_horizon = true` (gathering data, clearing a backlog: anything measured
  in quantities) keeps running past its caps. Each time it passes another
  multiple of a cap the run measures its `done_criteria` and logs a checkpoint;
  it is parked only when a checkpoint shows the numbers have stopped moving.
  The evaluator proposes the flag; set it yourself with
  `update factory_opportunities set long_horizon = true where id = ...`.
- **Follow-ups are rationed and triaged.** A task raises at most
  `followups.max_per_task` follow-ups. They are created as `draft` with
  `origin_task_id` set; only a defect that breaks an acceptance criterion of
  merged work is approved automatically. The rest wait for you in
  `/factory-approve`.
- **Review has a bar.** A review fails only for an unmet acceptance criterion,
  a regression against the default branch, or a safety problem the change
  introduces. Problems already on the default branch are follow-ups; wording
  and documentation are nits fixed without another review. A re-review checks
  the earlier findings and the fix, not the whole change again.
- **Two failed reviews mean redesign, not a third patch.** After
  `max_review_rounds`, or when a reviewer or implementer says `REDESIGN`, the
  planner rewrites the task around a different approach, once. If that fails
  too, the task is `blocked` for you.

The view `factory_opportunity_progress` shows tasks, follow-ups, spend and
review failures per opportunity against its caps. `factory_trace_gaps` lists
spans that break the tracing rules; every command checks it before finishing.

## New project vs existing project

Only the first step of `/factory-plan` differs. `codebase-mapper` writes
the project's `CODEBASE.md`: for an existing codebase it maps what is there; for an
empty repo it records the product brief and the proposed stack instead. Every
later stage reads that file, so the rest of the pipeline is the same.

## Observability and analysis

Everything the factory does is traced in Supabase; see `templates/TRACING.md`.

- `factory_runs` holds one span per agent step, grouped into a trace per command,
  with duration, tokens, tool calls and a hypothetical cost.
- `factory_events` is the live feed of what each agent is doing inside a span.
- `tags` on opportunities and tasks (`area:`, `type:`, `source:`) let you segment
  everything. The vocabulary is in the project's `config.json`.
- Views for analysis: `factory_run_facts` (one row per span with its opportunity,
  task and tags) and `factory_tag_metrics` (time, tokens and cost per tag).

Cost is hypothetical: tokens times the API list prices in the project's `config.json`.
It is for comparing features, not a bill, and it ignores cache discounts and the
orchestrator's own tokens.

## Layout of this repo

- `agents/` - the eight subagents.
- `commands/` - the seven slash commands.
- `templates/config.json` - starting settings for a project.
- `templates/TRACING.md` - the tracing, cost and tagging rules every agent follows.
- `templates/PROJECTS.md` - the rules that keep projects apart.
- `supabase/schema.sql` - the state tables, including `factory_plan_reports`, the written report on each plan.
- `install.sh` - copies agents and commands into a project.

## Using the factory on a project

```
./install.sh /path/to/repo project-name
```

This copies the agents and commands into the repo's `.claude/` folder, the
shared rules into `factory/`, and creates the project's folder
`factory/<project-name>/` with its `config.json`. Run it again to update a repo
after the factory changes.

**Upgrading a project that is already installed.** `install.sh` never touches
an existing project's `config.json` or its database. So when the factory
changes:

1. Apply the new parts of `supabase/schema.sql` to the project's database
   first. The commands use its new columns and views as soon as they are
   installed. Follow the repo's own rules for schema changes; for example,
   apply a migration and commit a copy of it.
2. Re-run `install.sh`.
3. Add any new settings, such as `models`, to each project's `config.json` by
   hand. The repo also needs its own `CLAUDE.md` with its goal
and rules, and a Supabase connection in Claude Code.

## Many projects, one database

Every project writes to the same Supabase tables, and every row carries its
`project` name. `factory/PROJECTS.md` (from `templates/PROJECTS.md`) holds the
rules that keep runs apart: each command and agent works on exactly one project,
filters every query on it, uses only that project's folder, paths and checks, and
never writes another project's rows.

- **Another repo:** run `install.sh` there with a new project name and the same
  `supabase_project_id`.
- **A second project in the same repo** (say a front end beside a pipeline): run
  `install.sh` on the same repo with a second name, then set `paths` in its
  `config.json` to the folders it owns. Name the project when you run a command:
  `/factory-run web-app`. With more than one project in a repo, a command with
  no project named stops and asks.
- **Pausing and limits:** say "pause task <id>" and the run stops that task
  cleanly, records where its partial work is, and parks it as `blocked` until
  you say "resume task <id>". A run that hits a usage limit releases its tasks
  and stops; neither counts as a failed attempt.
- **Two runs at once** are safe: `/factory-run` claims each task in a single
  statement and records the claiming run in `claimed_by_run_id`, so two runs
  never take the same task. Before every agent launch and every write a run
  checks it still owns the task, and a resumed session re-reads each task
  instead of trusting what it remembers. Each run needs its own checkout.
- **Across projects:** `/factory-status all`, or query the tables and the views
  `factory_run_facts` and `factory_tag_metrics` grouped by `project`.

A repo set up before projects had folders keeps its original project's files
directly in `factory/`; that still works.

## Settings (the project's `config.json`)

- `project`: the name on every row this project writes.
- `paths`: the folders this project owns in the repo; `null` means all of it.
- `auto_merge`: `false` means the factory opens a pull request and leaves it for
  you; `true` means it merges once every check passes.
- `max_attempts_per_task`: implementation attempts before a task is `blocked`.
- `autopilot`: what `/factory-loop` may approve on its own (`approve`: `none`,
  `clear` or `all`) and how long a run may go without a new span or event
  before it counts as abandoned (`stale_run_hours`).
- `max_tasks_per_run`: how many tasks one `/factory-run` works through.
- `max_concurrent_runs`: how many `/factory-run` invocations may be live on
  the project at once; a run that finds the cap reached stops without starting.
- `max_review_rounds`: failed reviews a task may have before it is redesigned
  instead of patched again.
- `opportunity_caps`: default `max_tasks` and `budget_usd` (hypothetical) per
  opportunity, used when the opportunity row does not set its own.
- `followups`: `max_per_task` follow-ups one task may raise, and
  `auto_approve`: `defects` (only defects in merged work skip triage), `none`
  or `all`.
- `checks`: the lint, type-check and test commands. Filled in by the first
  task that sets up the project.
- `models`: which model each agent runs on (`agents`), the fallback
  (`default`) and the model for rework after a failed review (`escalate`).
  Every id must appear in `cost`. See "Models" in `templates/TRACING.md`.
- `cost`: price per million tokens by model, used for the hypothetical cost.
- `tags`: the allowed tag values.
