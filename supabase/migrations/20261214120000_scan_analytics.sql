-- Scan analytics — computed IN SUPABASE from the field's pushed scan
-- logs (Sir Kiddow, 2026-12-14: analytics live here, not the device DB).

create or replace view public.daily_scan_analytics as
select
  date_trunc('day', created_at at time zone 'UTC') as day,
  registration,
  count(*) filter (where event = 'commit_response') as commits,
  count(*) filter (where event = 'commit_exception') as connection_failures,
  count(*) filter (where detail ->> 'verdict' = 'ScanCommitDuplicate')
    as duplicates
from public.scan_logs
where event in ('commit_response', 'commit_exception')
group by 1, 2;

create or replace function public.get_scan_analytics(p_days int default 7)
returns table (
  day date,
  registration text,
  commits bigint,
  connection_failures bigint,
  duplicates bigint
)
language sql
stable
as $$
  select day::date, registration, commits, connection_failures, duplicates
  from public.daily_scan_analytics
  where day >= (current_date - p_days)
  order by day desc, commits desc;
$$;
