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

-- INSERT is for the app only (same pattern as scan_logs). Reads happen
-- via the Supabase dashboard / SQL editor (service-role) — the dev team
-- queries this table there; no SELECT policy is granted to app users.
create policy "error_logs_insert_authenticated"
  on public.error_logs
  for insert
  to authenticated
  with check (true);
