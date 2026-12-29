-- Kali Agent cloud gateway. Isolated from PACA identity and PACA application tables.
create table if not exists public.kali_api_keys (
  id uuid primary key default gen_random_uuid(),
  key_hash text not null unique,
  role text not null check (role in ('chatgpt','device')),
  label text not null,
  active boolean not null default true,
  created_at timestamptz not null default now(),
  last_used_at timestamptz
);
create table if not exists public.kali_tasks (
  id uuid primary key default gen_random_uuid(),
  trace_id uuid not null default gen_random_uuid(),
  command text not null,
  status text not null default 'queued' check (status in ('queued','claimed','running','completed','failed','cancelled','interrupted')),
  requested_by text not null default 'chatgpt',
  device_id text,
  result jsonb,
  error text,
  created_at timestamptz not null default now(),
  claimed_at timestamptz,
  started_at timestamptz,
  finished_at timestamptz,
  updated_at timestamptz not null default now()
);
create index if not exists kali_tasks_queue_idx on public.kali_tasks(status, created_at);
create index if not exists kali_tasks_trace_idx on public.kali_tasks(trace_id);
create table if not exists public.kali_events (
  id bigint generated always as identity primary key,
  task_id uuid not null references public.kali_tasks(id) on delete cascade,
  trace_id uuid not null,
  event_type text not null,
  component text not null,
  status text not null,
  payload jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now()
);
create index if not exists kali_events_task_idx on public.kali_events(task_id, id);
create index if not exists kali_events_trace_idx on public.kali_events(trace_id);
alter table public.kali_api_keys enable row level security;
alter table public.kali_tasks enable row level security;
alter table public.kali_events enable row level security;
revoke all on public.kali_api_keys, public.kali_tasks, public.kali_events from anon, authenticated;
grant all on public.kali_api_keys, public.kali_tasks, public.kali_events to service_role;
insert into public.kali_api_keys(key_hash, role, label) values
('7eae5b798198d5bd320c67f8f425c20f9ee65e78b3da54a62b70a6c5fd01f25d','chatgpt','ChatGPT gateway key'),
('e81df4d1b6abdc0c65dee18b670c0649fdf1f17650feb0ede8a748f601de0b01','device','Termux runtime device key')
on conflict (key_hash) do nothing;
