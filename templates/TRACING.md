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
- **One invocation, one trace.** Every time a command is started or resumed
  (a new session, a continued run, the owner saying "carry on") it opens a NEW
  trace with its own root span. Never add spans to a trace whose root span is
  already closed; put the earlier trace's id in the new root span's `metadata`
  (`{"continues": "<trace id>"}`) instead.
- **`model` is never null.** Every `kind = 'stage'` span records the model that
  did the work: the subagent's model for a subagent span, your own model for a
  check or merge you run yourself. If you do not know it, find out before you
  insert the span; do not leave it for later.

## Models: which model runs each agent

The project's `config.json` says which model each agent runs on, in `models`:

```json
"models": {
  "default": "claude-opus-5-5",
  "agents": { "implementer": "claude-sonnet-5-5", "reviewer": "claude-opus-5-5" },
  "escalate": "claude-opus-5-5"
}
```

- **Every subagent launch names its model.** Take `models.agents.<agent>`, or
  `models.default` when the agent is not listed, and pass its family name
  (`haiku`, `sonnet`, `opus` or `fable`) as the Agent tool's `model`. Never
  leave the choice to whatever the session happens to run on.
- **Record what actually ran.** The span's `model` is the model id the Agent
  tool or the subagent reports for the run. Only when nothing is reported,
  record the configured id. A family name can resolve to a newer version than
  the one configured, and the trace must show the real one.
- **Check the configured choices.** `models.default`, `models.escalate` and
  every value in `models.agents` must be keys of `cost.usd_per_million_tokens`.
  If one is not, stop before launching anything and report the config error.
  The `note` field is not checked.
- **Never refuse to record an observed id.** If a model that ran has no row in
  `cost`, record its id anyway. Price it with the row of the same family (the
  newest version in the table), and failing that with `cost.default_model`.
  Log a `warn` event asking for the price to be added.
- **The reviewer is never weaker than the author.** Order the families
  haiku < sonnet < opus < fable. The author is the model that wrote the latest
  commit under review. If the configured `reviewer` ranks below it, launch the
  reviewer on the author's model and log a `warn` event.
- **Escalate rework.** Three launches use `models.escalate` when it is set:
  the implementer after a `CHANGES` verdict, a test sent back to `test-writer`,
  and the `task-planner` redesign. A failed check goes back to the implementer
  on the model of its last try. After a redesign, the task starts again on the
  configured models.
- **The owner decides.** An owner instruction about models in the conversation
  ("use Fable for this task") wins for that run. Note it in the root span's
  `metadata` (`{"model_override": "..."}`). Never change `models` in the config
  yourself.
- **No `models` in the config** (a project set up before this setting): every
  agent runs on your own model, as before, and the span records it.

## Check the trace before you finish

Before closing the root span, every command runs:

```sql
select run_id, stage, agent, gap from factory_trace_gaps where trace_id = '<trace id>';
```

It must return no rows. Fix what it returns:

| `gap` | Meaning | Fix |
|---|---|---|
| `stale_started` | a span has been `started` for over an hour | close it as `failed` with the reason, unless the work is really still running |
| `no_trace` | span without a `trace_id` | set it |
| `no_root_span` | stage span whose trace has no `kind = 'command'` span | insert the root span |
| `no_model` | stage span with no `model` | set the model that did the work |
| `no_usage` | finished subagent span with no `total_tokens` and no note | record the reported usage, or merge `{"usage": "not reported"}` into `metadata` (`metadata || ...`, never overwrite it) |
| `root_has_usage` | root span carries tokens or cost | set both to null; totals go in `summary` |
| `bad_spend` | `metadata.spend` is not an object of non-negative numbers | rewrite it as this span's own spend, per resource |
| `left_claims` | a closed run still holds `in_progress` or `in_review` tasks | finish, block or release each (guarded update, `claimed_by_run_id = null`), with an event saying where the partial work is |

`/factory-status` shows the same view for the whole project.

`duration_seconds` is computed by the database from `started_at` and
`finished_at`. Do not write it.

## Usage and hypothetical cost

- `total_tokens` and `tool_calls` come from the usage the Agent tool reports when
  a subagent finishes. Record exactly what it reports. If nothing is reported,
  leave them null and say so in `metadata` (`{"usage": "not reported"}`). Never
  estimate or invent token counts.
- `est_cost_usd` = `total_tokens` x blended rate / 1,000,000, where the blended
  rate = `assumed_input_share` x input rate + (1 - `assumed_input_share`) x output
  rate for the span's `model`, all from `cost` in `<project folder>/config.json`
  (for a model with no row of its own, see "Never refuse to record an observed id").
- This is a hypothetical API cost for comparison between features. It is not a
  bill: the factory runs on a subscription, and the figure ignores prompt-cache
  discounts, so it reads high. The orchestrator's own tokens are not captured.

## Outside spend (credits, paid or metered calls)

Some steps spend a metered outside resource, such as scrape credits or API
calls. Each span records only what that span itself spent, in
`metadata.spend`: an object of non-negative numbers keyed by resource.

```json
{"spend": {"firecrawl_credits": 12, "monid_calls": 2}}
```

- **Spans hold their own spend only.** Never write a task, opportunity or batch
  total into a span, and never copy an earlier attempt's spend into a new one.
  A span that spent nothing on a resource leaves the key out.
- **Totals come from the view.** `factory_external_spend` sums `spend` per
  task (`level = 'task'`), per opportunity (`level = 'opportunity'`) and for
  spans with no task (`level = 'no_task'`), by resource. Spans from before this rule that
  have a top-level `firecrawl_credits` are counted too, unless they also have
  `spend`. Query the view whenever you report "spent so far" or check a cap.
- **Caps on outside spend** are set by the task's spec or the owner, never by
  you. Before each spending step, read the view and stop at the cap. A resumed
  attempt may spend only the cap minus what the view shows as spent.
- **Write `spend` by merging** (`metadata = metadata || jsonb_build_object('spend', ...)`),
  never by replacing `metadata`.
- **Legacy totals may hold copies.** Before trusting a task's legacy total,
  look for spans that repeat another span's `firecrawl_credits`:
  `select task_id, array_agg(id), array_agg(metadata->>'firecrawl_credits') from factory_runs where metadata ? 'firecrawl_credits' and not metadata ? 'spend' group by task_id having count(*) > 1`.
  Give a copy `metadata.spend = {}` so it counts as nothing.
- Pass each subagent that may spend its span id and the cap that is left, and
  have it report what it spent so you can write `spend`.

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
