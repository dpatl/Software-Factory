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
| Plan | `/factory-plan` | `codebase-mapper`, `task-planner` | Refreshes `factory/CODEBASE.md`, then breaks accepted opportunities into `draft` tasks with dependencies and acceptance criteria. Stops for your approval. |
| Approve | `/factory-approve` | none | You approve the plan. `draft` tasks become `approved`. |
| Run | `/factory-run` | `test-writer`, `implementer`, `reviewer`, `ux-validator` | Works through approved tasks whose dependencies are done. |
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
4. Review pull requests while `auto_merge` is `false` in `factory/config.json`.

## New project vs existing project

Only the first step of `/factory-plan` differs. `codebase-mapper` writes
`factory/CODEBASE.md`: for an existing codebase it maps what is there; for an
empty repo it records the product brief and the proposed stack instead. Every
later stage reads that file, so the rest of the pipeline is the same.

## Layout of this repo

- `agents/` - the seven subagents.
- `commands/` - the five slash commands.
- `templates/config.json` - starting settings for a project.
- `supabase/schema.sql` - the state tables.
- `install.sh` - copies agents and commands into a project.

## Using the factory on a project

```
./install.sh /path/to/project project-name
```

This copies the agents and commands into the project's `.claude/` folder and
creates `factory/config.json` if it is missing. Run it again to update a project
after the factory changes. The project also needs its own `CLAUDE.md` with its
goal and rules, and a Supabase connection in Claude Code. The Supabase tables are
shared and separated by the `project` column.

## Settings (`factory/config.json`)

- `auto_merge`: `false` means the factory opens a pull request and leaves it for
  you; `true` means it merges once every check passes.
- `max_attempts_per_task`: implementation attempts before a task is `blocked`.
- `max_tasks_per_run`: how many tasks one `/factory-run` works through.
- `checks`: the lint, type-check and test commands. Filled in by the first
  task that sets up the project.
