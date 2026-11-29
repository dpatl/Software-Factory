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
