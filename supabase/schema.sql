-- AI Factory state tables. Shared by every project; rows are separated by `project`.
create table if not exists public.factory_opportunities (
  id bigint generated always as identity primary key,
  project text not null,
  seq integer,
  title text not null,
  description text,
  status text not null default 'proposed'
    check (status in ('proposed','accepted','rejected','planned','in_progress','done')),
  source text not null default 'user' check (source in ('user','factory')),
  roi_score smallint check (roi_score between 1 and 5),
  cost_score smallint check (cost_score between 1 and 5),
  risk_score smallint check (risk_score between 1 and 5),
  eval_notes text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists public.factory_tasks (
  id bigint generated always as identity primary key,
  opportunity_id bigint not null references public.factory_opportunities(id) on delete cascade,
  project text not null,
  title text not null,
  spec text,
  acceptance_criteria text,
  status text not null default 'draft'
    check (status in ('draft','approved','in_progress','in_review','blocked','done','failed')),
  priority integer not null default 100,
  created_by text not null default 'planner' check (created_by in ('planner','validator','human')),
  branch text,
  pr_url text,
  blocked_reason text,
  attempts integer not null default 0,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  started_at timestamptz,
  finished_at timestamptz
);
create index if not exists factory_tasks_opportunity_id_idx on public.factory_tasks(opportunity_id);
create index if not exists factory_tasks_status_idx on public.factory_tasks(project, status);

create table if not exists public.factory_task_deps (
  task_id bigint not null references public.factory_tasks(id) on delete cascade,
  depends_on_task_id bigint not null references public.factory_tasks(id) on delete cascade,
  primary key (task_id, depends_on_task_id),
  check (task_id <> depends_on_task_id)
);
create index if not exists factory_task_deps_depends_on_idx on public.factory_task_deps(depends_on_task_id);

create table if not exists public.factory_runs (
  id bigint generated always as identity primary key,
  project text not null,
  opportunity_id bigint references public.factory_opportunities(id) on delete set null,
  task_id bigint references public.factory_tasks(id) on delete set null,
  stage text not null
    check (stage in ('map','evaluate','plan','test','implement','checks','review','ux','merge','run','report')),
  agent text,
  status text not null check (status in ('started','passed','failed','blocked')),
  summary text,
  started_at timestamptz not null default now(),
  finished_at timestamptz
);
create index if not exists factory_runs_task_id_idx on public.factory_runs(task_id);
create index if not exists factory_runs_opportunity_id_idx on public.factory_runs(opportunity_id);
create index if not exists factory_runs_started_at_idx on public.factory_runs(project, started_at desc);

alter table public.factory_opportunities enable row level security;
alter table public.factory_tasks enable row level security;
alter table public.factory_task_deps enable row level security;
alter table public.factory_runs enable row level security;

-- Tracing, hypothetical cost and tags
alter table public.factory_opportunities add column if not exists tags text[] not null default '{}';
alter table public.factory_tasks add column if not exists tags text[] not null default '{}';
create index if not exists factory_opportunities_tags_idx on public.factory_opportunities using gin (tags);
create index if not exists factory_tasks_tags_idx on public.factory_tasks using gin (tags);

alter table public.factory_runs
  add column if not exists trace_id uuid,
  add column if not exists parent_run_id bigint references public.factory_runs(id) on delete set null,
  add column if not exists kind text not null default 'stage' check (kind in ('command','stage')),
  add column if not exists attempt integer,
  add column if not exists model text,
  add column if not exists total_tokens bigint,
  add column if not exists tool_calls integer,
  add column if not exists est_cost_usd numeric(12,4),
  add column if not exists metadata jsonb not null default '{}'::jsonb,
  add column if not exists duration_seconds numeric generated always as (extract(epoch from (finished_at - started_at))) stored;
create index if not exists factory_runs_trace_id_idx on public.factory_runs(trace_id);
create index if not exists factory_runs_parent_run_id_idx on public.factory_runs(parent_run_id);

create table if not exists public.factory_events (
  id bigint generated always as identity primary key,
  project text not null,
  trace_id uuid,
  run_id bigint references public.factory_runs(id) on delete cascade,
  at timestamptz not null default now(),
  level text not null default 'info' check (level in ('info','warn','error')),
  message text not null,
  data jsonb not null default '{}'::jsonb
);
create index if not exists factory_events_run_id_idx on public.factory_events(run_id);
create index if not exists factory_events_at_idx on public.factory_events(project, at desc);
alter table public.factory_events enable row level security;

create or replace view public.factory_run_facts with (security_invoker = true) as
select r.id as run_id, r.project, r.trace_id, r.parent_run_id, r.kind, r.stage, r.agent, r.status,
       r.attempt, r.model, r.started_at, r.finished_at, r.duration_seconds, r.total_tokens,
       r.tool_calls, r.est_cost_usd, r.summary,
       r.task_id, coalesce(t.opportunity_id, r.opportunity_id) as opportunity_id,
       t.title as task_title, o.title as opportunity_title,
       case when t.id is not null and cardinality(t.tags) > 0 then t.tags else coalesce(o.tags, '{}') end as tags
from public.factory_runs r
left join public.factory_tasks t on t.id = r.task_id
left join public.factory_opportunities o on o.id = coalesce(t.opportunity_id, r.opportunity_id);

create or replace view public.factory_tag_metrics with (security_invoker = true) as
select f.project, tag,
       count(*) as runs,
       count(*) filter (where f.status = 'failed') as failed_runs,
       count(distinct f.task_id) as tasks,
       count(distinct f.opportunity_id) as opportunities,
       coalesce(sum(f.duration_seconds), 0) as total_seconds,
       coalesce(sum(f.total_tokens), 0) as total_tokens,
       coalesce(sum(f.est_cost_usd), 0) as est_cost_usd
from public.factory_run_facts f
cross join lateral unnest(f.tags) as tag
where f.kind = 'stage'
group by f.project, tag;

-- Upgrade for existing installs: allow the 'run' (root span of /factory-run)
-- and 'report' (reporter agent, /factory-report) stages.
alter table public.factory_runs drop constraint if exists factory_runs_stage_check;
alter table public.factory_runs add constraint factory_runs_stage_check
  check (stage in ('map','evaluate','plan','test','implement','checks','review','ux','merge','run','report'));

-- Upgrade: steering and stopping rules. A finish line, a rank and caps per
-- opportunity, the origin of every follow-up task, and the views the commands read.
alter table public.factory_opportunities
  add column if not exists rank integer,
  add column if not exists done_criteria text,
  add column if not exists max_tasks integer check (max_tasks > 0),
  add column if not exists budget_usd numeric(12,2) check (budget_usd > 0);
comment on column public.factory_opportunities.rank is
  'Build order among open opportunities, 1 = next. Set by /factory-evaluate; /factory-plan takes the lowest.';
comment on column public.factory_opportunities.done_criteria is
  'The finish line: a short numbered list of observable checks. When all hold, the opportunity is done.';
comment on column public.factory_opportunities.max_tasks is
  'Cap on tasks worked for this opportunity. Null = opportunity_caps.max_tasks in config.json.';
comment on column public.factory_opportunities.budget_usd is
  'Cap on hypothetical spend for this opportunity. Null = opportunity_caps.budget_usd in config.json.';

-- Long-horizon opportunities (volume work such as gathering data): caps are
-- checkpoints, not stops.
alter table public.factory_opportunities
  add column if not exists long_horizon boolean not null default false;
comment on column public.factory_opportunities.long_horizon is
  'True for volume work such as gathering data, measured in quantities. Its caps do not stop it: they are checkpoints where progress is measured, and it is parked only when a checkpoint shows no progress.';

alter table public.factory_tasks
  add column if not exists origin_task_id bigint references public.factory_tasks(id) on delete set null;
comment on column public.factory_tasks.origin_task_id is
  'For a follow-up: the task whose review, UX check or implementation raised it.';
create index if not exists factory_tasks_origin_task_id_idx on public.factory_tasks(origin_task_id);

-- One row per opportunity: how much work and spend it has taken, against its caps.
create or replace view public.factory_opportunity_progress with (security_invoker = true) as
select o.id as opportunity_id, o.project, o.seq, o.rank, o.title, o.status,
       o.done_criteria, o.max_tasks, o.budget_usd,
       coalesce(t.tasks, 0) as tasks,
       coalesce(t.tasks_done, 0) as tasks_done,
       coalesce(t.tasks_open, 0) as tasks_open,
       coalesce(t.tasks_draft, 0) as tasks_draft,
       coalesce(t.tasks_worked, 0) as tasks_worked,
       coalesce(t.followup_tasks, 0) as followup_tasks,
       coalesce(r.spent_usd, 0) as spent_usd,
       coalesce(r.total_tokens, 0) as total_tokens,
       coalesce(r.total_seconds, 0) as total_seconds,
       coalesce(r.review_runs, 0) as review_runs,
       coalesce(r.review_failed, 0) as review_failed,
       o.long_horizon
from public.factory_opportunities o
left join (
  select opportunity_id,
         count(*) as tasks,
         count(*) filter (where status = 'done') as tasks_done,
         count(*) filter (where status in ('approved','in_progress','in_review','blocked')) as tasks_open,
         count(*) filter (where status = 'draft') as tasks_draft,
         count(*) filter (where status in ('in_progress','in_review','blocked','done','failed')) as tasks_worked,
         count(*) filter (where created_by = 'validator') as followup_tasks
  from public.factory_tasks group by opportunity_id
) t on t.opportunity_id = o.id
left join (
  select opportunity_id,
         sum(est_cost_usd) as spent_usd,
         sum(total_tokens) as total_tokens,
         sum(duration_seconds) as total_seconds,
         count(*) filter (where stage = 'review' and status in ('passed','failed')) as review_runs,
         count(*) filter (where stage = 'review' and status = 'failed') as review_failed
  from public.factory_run_facts where kind = 'stage' group by opportunity_id
) r on r.opportunity_id = o.id;

-- Spans that break the tracing rules. Every command checks this is empty for its
-- own trace before it finishes. (Superseded by the definition further down,
-- which adds left_claims; kept so the file still runs top to bottom.)
create or replace view public.factory_trace_gaps with (security_invoker = true) as
select r.id as run_id, r.project, r.trace_id, r.kind, r.stage, r.agent, r.started_at, g.gap
from public.factory_runs r
cross join lateral (values
  ('stale_started', r.status = 'started' and r.started_at < now() - interval '1 hour'),
  ('no_trace', r.trace_id is null),
  ('no_root_span', r.kind = 'stage' and not exists (
      select 1 from public.factory_runs c where c.trace_id = r.trace_id and c.kind = 'command')),
  ('no_model', r.kind = 'stage' and r.model is null),
  ('no_usage', r.kind = 'stage' and r.agent is distinct from 'orchestrator' and r.status <> 'started'
      and r.total_tokens is null and not (r.metadata ? 'usage')),
  ('root_has_usage', r.kind = 'command' and (r.total_tokens is not null or r.est_cost_usd is not null))
) as g(gap, hit)
where g.hit;

-- Upgrade: task claims. The command run (its root span) that owns a task while
-- it is being worked, so a parallel or resumed session can tell whether it may
-- still touch the task. Set by the claim in /factory-run, moved only by an
-- explicit takeover, cleared when /factory-loop releases an abandoned run.
alter table public.factory_tasks
  add column if not exists claimed_by_run_id bigint references public.factory_runs(id) on delete set null,
  add column if not exists claimed_at timestamptz;
comment on column public.factory_tasks.claimed_by_run_id is
  'Root span (kind = command) of the run that owns this task. Only that run may launch agents for the task or change its row while it is in_progress or in_review.';
create index if not exists factory_tasks_claimed_by_run_id_idx on public.factory_tasks(claimed_by_run_id);

-- Last sign of life of a trace: its newest span start, span finish or event.
-- /factory-loop treats a run as abandoned only when this is old, so a long but
-- live run is never taken over.
create or replace view public.factory_trace_activity with (security_invoker = true) as
select r.trace_id, r.project, r.id as root_run_id, r.status as root_status, r.started_at as root_started_at,
       greatest(
         r.started_at, max(c.started_at), max(c.finished_at),
         (select max(e.at) from public.factory_events e
          where e.trace_id = r.trace_id
             or e.run_id = r.id
             or e.run_id in (select c2.id from public.factory_runs c2 where c2.trace_id = r.trace_id))
       ) as last_activity_at
from public.factory_runs r
left join public.factory_runs c on c.trace_id = r.trace_id
where r.kind = 'command'
group by r.trace_id, r.project, r.id, r.status, r.started_at;

-- Trace gaps, now also catching a run that ended while it still held claims.
create or replace view public.factory_trace_gaps with (security_invoker = true) as
select r.id as run_id, r.project, r.trace_id, r.kind, r.stage, r.agent, r.started_at, g.gap
from public.factory_runs r
cross join lateral (values
  ('stale_started', r.status = 'started' and r.started_at < now() - interval '1 hour'),
  ('no_trace', r.trace_id is null),
  ('no_root_span', r.kind = 'stage' and not exists (
      select 1 from public.factory_runs c where c.trace_id = r.trace_id and c.kind = 'command')),
  ('no_model', r.kind = 'stage' and r.model is null),
  ('no_usage', r.kind = 'stage' and r.agent is distinct from 'orchestrator' and r.status <> 'started'
      and r.total_tokens is null and not (r.metadata ? 'usage')),
  ('root_has_usage', r.kind = 'command' and (r.total_tokens is not null or r.est_cost_usd is not null)),
  ('left_claims', r.kind = 'command' and r.status <> 'started' and exists (
      select 1 from public.factory_tasks t
      where t.claimed_by_run_id = r.id and t.status in ('in_progress','in_review')))
) as g(gap, hit)
where g.hit;

-- Upgrade: outside spend. Each span records only its own spend of metered
-- outside resources in metadata.spend ({"firecrawl_credits": 12}); totals are
-- always summed here, never written into spans. Legacy spans with a top-level
-- firecrawl_credits and no spend object are counted as firecrawl_credits.
create or replace view public.factory_external_spend with (security_invoker = true) as
with lines as (
  select r.project, coalesce(t.opportunity_id, r.opportunity_id) as opportunity_id, r.task_id,
         r.id as run_id, s.key as resource, s.value::text::numeric as amount
  from public.factory_runs r
  left join public.factory_tasks t on t.id = r.task_id
  cross join lateral jsonb_each(case when jsonb_typeof(r.metadata->'spend') = 'object'
                                     then r.metadata->'spend' else '{}'::jsonb end) s
  where case when jsonb_typeof(s.value) = 'number' then s.value::text::numeric >= 0 else false end
  union all
  select r.project, coalesce(t.opportunity_id, r.opportunity_id), r.task_id, r.id, 'firecrawl_credits',
         (r.metadata->>'firecrawl_credits')::numeric
  from public.factory_runs r
  left join public.factory_tasks t on t.id = r.task_id
  where jsonb_typeof(r.metadata) = 'object' and not (r.metadata ? 'spend')
    and r.metadata->>'firecrawl_credits' ~ '^[0-9]+(\.[0-9]+)?$'
)
select case when grouping(task_id) = 1 then 'opportunity'
            when task_id is null then 'no_task' else 'task' end as level,
       project, opportunity_id, task_id, resource, sum(amount) as amount, count(distinct run_id) as spans
from lines
group by grouping sets ((project, opportunity_id, task_id, resource), (project, opportunity_id, resource));
comment on view public.factory_external_spend is
  'Outside spend per task (level = task), per opportunity (level = opportunity) and for spans with no task (level = no_task), summed from each span''s own metadata.spend.';

-- Trace gaps, now also catching malformed spend.
create or replace view public.factory_trace_gaps with (security_invoker = true) as
select r.id as run_id, r.project, r.trace_id, r.kind, r.stage, r.agent, r.started_at, g.gap
from public.factory_runs r
cross join lateral (values
  ('stale_started', r.status = 'started' and r.started_at < now() - interval '1 hour'),
  ('no_trace', r.trace_id is null),
  ('no_root_span', r.kind = 'stage' and not exists (
      select 1 from public.factory_runs c where c.trace_id = r.trace_id and c.kind = 'command')),
  ('no_model', r.kind = 'stage' and r.model is null),
  ('no_usage', r.kind = 'stage' and r.agent is distinct from 'orchestrator' and r.status <> 'started'
      and r.total_tokens is null and not (r.metadata ? 'usage')),
  ('root_has_usage', r.kind = 'command' and (r.total_tokens is not null or r.est_cost_usd is not null)),
  ('left_claims', r.kind = 'command' and r.status <> 'started' and exists (
      select 1 from public.factory_tasks t
      where t.claimed_by_run_id = r.id and t.status in ('in_progress','in_review'))),
  ('bad_spend', jsonb_typeof(r.metadata) = 'object' and r.metadata ? 'spend' and (
      jsonb_typeof(r.metadata->'spend') <> 'object'
      or exists (select 1 from jsonb_each(case when jsonb_typeof(r.metadata->'spend') = 'object'
                                               then r.metadata->'spend' else '{}'::jsonb end) s
                 where case when jsonb_typeof(s.value) = 'number' then s.value::text::numeric < 0 else true end)))
) as g(gap, hit)
where g.hit;

-- Upgrade: written plan reports. One row each time the factory writes up a
-- plan (an opportunity) for the owner: when its plan is approved (kind =
-- 'plan'), at the end of each run that touched it ('progress') and when it is
-- closed ('final'). Rows are only ever added, so the history of a plan stays
-- readable; factory_plan_report_latest gives the current one.
create table if not exists public.factory_plan_reports (
  id bigint generated always as identity primary key,
  project text not null,
  opportunity_id bigint not null references public.factory_opportunities(id) on delete cascade,
  run_id bigint references public.factory_runs(id) on delete set null,
  kind text not null check (kind in ('plan','progress','final')),
  headline text not null check (char_length(headline) between 1 and 200),
  what_changed text,
  how_tested text,
  finish_line jsonb not null default '[]'::jsonb check (jsonb_typeof(finish_line) = 'array'),
  needs_owner text,
  known_gaps text,
  up_next text,
  created_at timestamptz not null default now()
);
create index if not exists factory_plan_reports_opportunity_idx
  on public.factory_plan_reports(opportunity_id, created_at desc);
create index if not exists factory_plan_reports_project_idx
  on public.factory_plan_reports(project, created_at desc);
create index if not exists factory_plan_reports_run_id_idx on public.factory_plan_reports(run_id);
alter table public.factory_plan_reports enable row level security;
comment on table public.factory_plan_reports is
  'The factory''s written report on each plan (opportunity), in plain language for the owner. Append-only: a new row each time, never an update.';
comment on column public.factory_plan_reports.run_id is
  'The span that wrote it (the reporter''s span); null for a plan report written by /factory-approve.';
comment on column public.factory_plan_reports.kind is
  'plan = written when the plan was approved; progress = after a run that touched it; final = when the opportunity was closed as done.';
comment on column public.factory_plan_reports.headline is
  'One plain sentence, 200 characters at most: where this plan stands.';
comment on column public.factory_plan_reports.finish_line is
  'One object per done_criteria item: {"criterion": text, "met": true | false | null, "evidence": text}. met = null means not checked yet.';

-- The current report of each plan.
create or replace view public.factory_plan_report_latest with (security_invoker = true) as
select distinct on (opportunity_id) *
from public.factory_plan_reports
order by opportunity_id, created_at desc, id desc;
comment on view public.factory_plan_report_latest is
  'The newest written report of each opportunity.';

-- One row per opportunity that has a plan: its newest report against its last
-- activity. needs_report is what /factory-report fills in.
create or replace view public.factory_plan_report_status with (security_invoker = true) as
select o.id as opportunity_id, o.project, o.seq, o.title, o.status,
       l.id as report_id, l.kind as report_kind, l.created_at as report_at,
       a.last_activity_at,
       (l.id is null
        or l.created_at < a.last_activity_at
        or (o.status = 'done' and l.kind <> 'final')) as needs_report
from public.factory_opportunities o
left join public.factory_plan_report_latest l on l.opportunity_id = o.id
cross join lateral (
  select greatest(
    o.updated_at,
    (select max(t.updated_at) from public.factory_tasks t where t.opportunity_id = o.id),
    (select max(coalesce(r.finished_at, r.started_at))
     from public.factory_runs r
     left join public.factory_tasks t on t.id = r.task_id
     where r.kind = 'stage' and coalesce(t.opportunity_id, r.opportunity_id) = o.id)
  ) as last_activity_at
) a
where o.status in ('planned','in_progress','done');
comment on view public.factory_plan_report_status is
  'Per planned, in-progress or done opportunity: its newest written report, its last activity (opportunity or task change, or a stage span), and needs_report = no report yet, activity since the report, or done without a final report.';
