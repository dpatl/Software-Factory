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
| Evaluate | `/factory-evaluate` | `opportunity-evaluator` | Scores each `proposed` opportunity 1-5 on return, cost and risk; marks it `accepted` or `rejected` with notes. |
| Plan | `/factory-plan` | `codebase-mapper`, `task-planner` | Refreshes the project's `CODEBASE.md`, then breaks accepted opportunities into `draft` tasks with dependencies and acceptance criteria. Stops for your approval. |
| Approve | `/factory-approve` | none | You approve the plan. `draft` tasks become `approved`. |
| Run | `/factory-run` | `test-writer`, `implementer`, `reviewer`, `ux-validator`, `reporter` | Works through approved tasks whose dependencies are done, then refreshes the project's `REPORT.md`. |
| Report | `/factory-report` | `reporter` | Rewrites the project's `REPORT.md`: where the product stands, what needs you, each recent change with why it was made and how it was tested, and what is next. |
| Status | `/factory-status` | none | Prints where everything stands. |

## States

Opportunity: `proposed` → `accepted` | `rejected` → `planned` → `in_progress` → `done`

Task: `draft` → `approved` → `in_progress` → `in_review` → `done`, or `blocked`
(needs you; see `blocked_reason`) or `failed` (gave up after the attempt limit).

## Where you come in

1. Write opportunities: insert rows into `factory_opportunities` (or just tell
   Claude "add an opportunity: ...").
2. Approve the task plan after `/factory-plan`.
3. Answer when a task is `blocked`. Then set it back to `approved`.
4. Nothing else by default: `auto_merge` is `true`, so passing work merges on its
   own. Set it to `false` in the project's `config.json` to review pull requests yourself.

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
- `commands/` - the six slash commands.
- `templates/config.json` - starting settings for a project.
- `templates/TRACING.md` - the tracing, cost and tagging rules every agent follows.
- `templates/PROJECTS.md` - the rules that keep projects apart.
- `supabase/schema.sql` - the state tables.
- `install.sh` - copies agents and commands into a project.

## Using the factory on a project

```
./install.sh /path/to/repo project-name
```

This copies the agents and commands into the repo's `.claude/` folder, the
shared rules into `factory/`, and creates the project's folder
`factory/<project-name>/` with its `config.json`. Run it again to update a repo
after the factory changes. The repo also needs its own `CLAUDE.md` with its goal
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
- **Two runs at once** are safe: `/factory-run` claims each task in a single
  statement, so two runs never take the same task. Each run needs its own
  checkout.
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
- `max_tasks_per_run`: how many tasks one `/factory-run` works through.
- `checks`: the lint, type-check and test commands. Filled in by the first
  task that sets up the project.
- `cost`: price per million tokens by model, used for the hypothetical cost.
- `tags`: the allowed tag values.
