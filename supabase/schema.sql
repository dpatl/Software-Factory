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
    check (stage in ('map','evaluate','plan','test','implement','checks','review','ux','merge')),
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
