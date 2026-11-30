-- Error pipeline for the Dispatch Diary Flutter app — detailed, useful
-- error messages captured on-device and shipped here for the dev team
-- (Sir Kiddow, 2026-11-30). Local table: `diagnostics` (SQLite v10).

create table if not exists public.error_logs (
  id bigint generated always as identity primary key,
  created_at timestamptz not null default now(),
  severity text not null,
  source text,
  message text not null,
  stack text,
  context text
);

alter table public.error_logs enable row level security;

create policy "error_logs_insert_authenticated"
  on public.error_logs
  for insert
  to authenticated
  with check (true);
