-- Monthly inventory: database side. Safe to run more than once.
-- Paste into Supabase > SQL Editor > Run.

create table if not exists public.inventory_counts (
  id bigint generated always as identity primary key,
  counted_at timestamptz not null default now(),
  session_id uuid not null,
  location text not null,              -- RR, FK, LK, NORTH, SOUTH or CLOSET
  call_number text,
  item_name text not null,
  qty integer not null check (qty >= 0),
  earliest_expiration date,
  expired_count integer not null default 0,
  soon_count integer not null default 0
);

create index if not exists inventory_counts_loc_time on public.inventory_counts (location, counted_at desc);

alter table public.inventory_counts enable row level security;

-- The dashboard reads counts with the public key; nothing can write directly.
drop policy if exists "read counts" on public.inventory_counts;
create policy "read counts" on public.inventory_counts for select using (true);

-- The scan page saves a finished count through this function only.
create or replace function public.save_inventory(p_location text, p_call text, p_rows jsonb)
returns integer
language plpgsql
security definer
set search_path = public
as $$
declare
  sid uuid := gen_random_uuid();
  n integer;
begin
  if p_location is null or p_location = '' then raise exception 'location required'; end if;
  insert into public.inventory_counts
    (session_id, location, call_number, item_name, qty, earliest_expiration, expired_count, soon_count)
  select sid, p_location, p_call,
         r->>'item_name',
         greatest(0, coalesce((r->>'qty')::int, 0)),
         nullif(r->>'earliest_expiration', '')::date,
         coalesce((r->>'expired_count')::int, 0),
         coalesce((r->>'soon_count')::int, 0)
  from jsonb_array_elements(p_rows) r
  where coalesce(r->>'item_name', '') <> '';
  get diagnostics n = row_count;
  return n;
end;
$$;

grant execute on function public.save_inventory(text, text, jsonb) to anon, authenticated;

-- Delete-a-scan support: each scan carries a client_id so a mistaken scan can be voided
-- (own call number only, within 24 hours).
alter table public.checkout_log add column if not exists client_id text;
create index if not exists checkout_log_client_id on public.checkout_log (client_id);
create or replace function public.void_checkout(p_client_id text, p_call text)
returns integer language plpgsql security definer set search_path = public as $$
declare n integer;
begin
  delete from public.checkout_log
  where client_id = p_client_id and call_number = p_call and scanned_at > now() - interval '24 hours';
  get diagnostics n = row_count;
  return n;
end $$;
grant execute on function public.void_checkout(text, text) to anon, authenticated;

-- Take-off reasons: used / expired_swap / damaged / returned, changeable after the scan.
alter table public.checkout_log drop constraint if exists checkout_log_action_check;
alter table public.checkout_log add constraint checkout_log_action_check check (action = any (array['checkout','used','expired_swap','damaged','returned','missing']));
create or replace function public.set_checkout_action(p_client_id text, p_call text, p_action text)
returns integer language plpgsql security definer set search_path = public as $$
declare n integer;
begin
  if p_action not in ('used','expired_swap','damaged','returned','missing') then return 0; end if;
  update public.checkout_log set action = p_action
  where client_id = p_client_id and call_number = p_call and action <> 'checkout' and scanned_at > now() - interval '24 hours';
  get diagnostics n = row_count;
  return n;
end $$;
grant execute on function public.set_checkout_action(text, text, text) to anon, authenticated;

-- Running closet stock: last CLOSET count, less put-ons since, plus returns since.
create or replace function public.closet_stock()
returns table(item_name text, on_hand integer, counted_at timestamptz)
language sql security definer set search_path = public as $$
  with last as (
    select session_id, max(counted_at) as t0 from public.inventory_counts
    where upper(location) = 'CLOSET'
    group by session_id order by max(counted_at) desc limit 1
  ), base as (
    select c.item_name, sum(c.qty)::int as qty, l.t0 from public.inventory_counts c join last l on l.session_id = c.session_id group by c.item_name, l.t0
  )
  select b.item_name,
         greatest(0, b.qty
           - coalesce((select count(*) from public.checkout_log x where x.item_name = b.item_name and x.action = 'checkout' and x.scanned_at > b.t0), 0)::int
           + coalesce((select count(*) from public.checkout_log x where x.item_name = b.item_name and x.action = 'returned' and x.scanned_at > b.t0), 0)::int) as on_hand,
         b.t0
  from base b;
$$;
grant execute on function public.closet_stock() to anon, authenticated;

-- Items aboard one aircraft/base now: its last count, plus put-ons, minus take-offs since.
create or replace function public.aircraft_stock(p_loc text)
returns table(item_name text, on_hand integer)
language plpgsql security definer set search_path = public as $$
declare sid uuid; t0 timestamptz := '-infinity';
begin
  select session_id, max(counted_at) into sid, t0 from public.inventory_counts
    where upper(location) = upper(p_loc) group by session_id order by max(counted_at) desc limit 1;
  if t0 is null then t0 := '-infinity'; end if;
  return query
  select n.nm, greatest(0, n.base + n.put - n.off)::int from (
    select i.name as nm,
      coalesce((select sum(c.qty) from public.inventory_counts c where c.session_id = sid and c.item_name = i.name), 0)::int as base,
      (select count(*) from public.checkout_log x where x.item_name = i.name and upper(x.aircraft) = upper(p_loc) and x.action = 'checkout' and x.scanned_at > t0)::int as put,
      (select count(*) from public.checkout_log x where x.item_name = i.name and upper(x.aircraft) = upper(p_loc) and x.action <> 'checkout' and x.scanned_at > t0)::int as off
    from public.items i
  ) n where n.base + n.put + n.off > 0;
end $$;
grant execute on function public.aircraft_stock(text) to anon, authenticated;

-- Kits (bags, balloon pump straps, equipment sets): one barcode each, moved between locations, never deleted.
-- Tables kits and kit_transfers; functions register_kit(name, call, loc), get_kit(barcode), transfer_kit(barcode, to, call).
-- RLS: read-only for the app; writes only through the functions. See the project's Supabase migration history for full SQL.
