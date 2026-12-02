# Tracing, cost and tags

Every factory command leaves a complete trace in Supabase. The dashboard and all
later analysis are built on it, so tracing is part of the work, not an extra.

## Trace and spans (`factory_runs`)

- **Trace.** One slash command invocation = one trace. At the start, get an id
  with `select gen_random_uuid()` and insert the root span: `kind = 'command'`,
  `stage` = the command's stage (`run` for `/factory-run`, `report` for
  `/factory-report`), `agent = 'orchestrator'`, `status = 'started'`,
  `trace_id`.
- **Span.** Each subagent launch, and each check the orchestrator runs itself, is
  one span: `kind = 'stage'`, the same `trace_id`, `parent_run_id` = the root
  span's id, plus `opportunity_id` / `task_id`, `stage`, `agent`, `attempt` and
  `model`. Insert it with `status = 'started'` BEFORE the work begins, and pass
  the span id and trace id to the subagent in its prompt.
- **Close every span.** When the work returns, set `status` (`passed`, `failed`
  or `blocked`), a one or two sentence `summary`, `finished_at = now()`, and the
  usage figures below. A span must never be left `started`: if an agent dies or
  is abandoned, close its span as `failed` with the reason.
- **Close the trace.** Update the root span last. Leave its `total_tokens` and
  `est_cost_usd` null so sums over `kind = 'stage'` are not double counted; put
  the totals in its `summary`.

`duration_seconds` is computed by the database from `started_at` and
`finished_at`. Do not write it.

## Usage and hypothetical cost

- `total_tokens` and `tool_calls` come from the usage the Agent tool reports when
  a subagent finishes. Record exactly what it reports. If nothing is reported,
  leave them null and say so in `metadata` (`{"usage": "not reported"}`). Never
  estimate or invent token counts.
- `est_cost_usd` = `total_tokens` x blended rate / 1,000,000, where the blended
  rate = `assumed_input_share` x input rate + (1 - `assumed_input_share`) x output
  rate for the span's `model`, all from `cost` in `<project folder>/config.json`.
- This is a hypothetical API cost for comparison between features. It is not a
  bill: the factory runs on a subscription, and the figure ignores prompt-cache
  discounts, so it reads high. The orchestrator's own tokens are not captured.

## Events (`factory_events`)

Events are the live feed: what is happening right now inside a span.

- Subagents insert an event at each meaningful step: starting, each major
  decision or finding, before a long operation, and on any error (`level =
  'warn'` or `'error'`). Three to eight per span; one plain sentence each in
  `message`; structured details in `data`.
- The orchestrator inserts an event at each transition (task picked, sent back
  for changes, blocked, pull request opened, merged).
- Always set `project`, `trace_id` and `run_id`.

Every span and event belongs to exactly one project; see `factory/PROJECTS.md`.

## Tags

Tags make the trace segmentable. They live in `tags` (a text array) on
opportunities and tasks, lowercase, in `key:value` form, from the vocabulary in
`tags` in `<project folder>/config.json`. Every opportunity and task gets exactly one
`area:` and one `type:` tag, and any `source:` or other tags that apply.

- The evaluator tags the opportunity.
- The planner tags each task: it inherits the opportunity's `area:` and `source:`
  tags unless the task clearly belongs elsewhere, and gets its own `type:`.
- Add a new tag value to `<project folder>/config.json` only when nothing existing fits,
  and say so in the reply.

For analysis use the views `factory_run_facts` (one row per span with its
opportunity, task and tags resolved) and `factory_tag_metrics` (time, tokens and
hypothetical cost per tag).
