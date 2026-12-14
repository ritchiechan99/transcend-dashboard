-- =====================================================================================
-- Transcend live telemetry: Supabase setup (run once; safe to run again)
-- =====================================================================================
--
-- HOW TO RUN
--   1. Open your Supabase project > SQL Editor > New query.
--   2. Paste this whole file and press Run. Supabase may ask you to confirm, because the file drops
--      and rebuilds views and the two summary tables: confirm. It should end with
--      "Success. No rows returned".
--   3. Running it again later is fine: it keeps every event, removes rows that were stored twice,
--      and rebuilds the views and the summary tables from the events.
--
-- WHAT IT MAKES
--   public.events         one row per game event, sent live by the app (TelemetryCloud.cs)
--   public.round_stats    one row per hunt: running counts, kept up to date by a trigger
--   public.session_stats  one row per player name and app launch: running counts (same trigger)
--   public.hunt_rounds    a view over round_stats: one row per hunt (raw counts, no scores)
--   public.players        a view: one row per player name
--   transcend_private     the trigger functions (a schema the REST API does not expose)
--
--   Why summary tables: the dashboard asks for the players and the hunts every 5 seconds per open
--   tab. Counting them from the whole events table on every request gets slower as the table grows,
--   and on the free tier it would end in statement timeouts. The trigger adds each upload batch to
--   the summaries instead (a few rows of work per batch), so a dashboard request stays small.
--
-- WHO CAN DO WHAT
--   The app and the dashboard both use the PUBLISHABLE key (sb_publishable_...), which acts as
--   the database role "anon". Row level security lets anon INSERT rows and READ rows, nothing
--   else: no update, no delete. That means anyone who has the key (it is in the app and on the
--   public dashboard page) can read every row and add rows. Do not put anything secret in here.
--   Never paste the SECRET key (sb_secret_... or the old service_role key) into the app or page.
--   created_at is always set by the server (a client cannot pick it), so "last seen" and the LIVE
--   marks use the server's clock.
--
-- Each row the app sends looks like:
--   { "player": "<name typed in the app>", "player_id": "p_...", "session": "...", "round": "...",
--     "event": "hull_hit", "stage": "boss_pyre", "mode": "hunt", "client_utc": "2026-...Z",
--     "data": { ...the full raw event, including "seq" and "detail": "key=value;key=value" ... } }
-- =====================================================================================


-- -------------------------------------------------------------------------------------
-- 1. The events table
-- -------------------------------------------------------------------------------------
create table if not exists public.events (
  id          bigint generated always as identity primary key,
  created_at  timestamptz not null default now(),   -- when the server received the row (set by the server)
  player      text,                                  -- player name (typed in the app)
  player_id   text,                                  -- pseudonymous device id (p_...)
  session     text,                                  -- one app launch
  round       text,                                  -- one hunt (null outside a hunt)
  event       text,                                  -- event type, e.g. hunt_start, hull_hit
  stage       text,                                  -- hunt id, e.g. boss_pyre
  mode        text,                                  -- "hunt" for hunts
  client_utc  timestamptz,                           -- when the event happened on the device
  data        jsonb,                                 -- the full raw event
  seq         bigint                                 -- data.seq, copied by the server (section 3)
);

comment on table public.events is 'Transcend raw telemetry: one row per game event, inserted live by the app.';

-- A table made by an earlier version of this file has no seq column yet.
alter table public.events add column if not exists seq bigint;

-- The triggers are made again in section 8. Take them off while this file changes rows.
drop trigger if exists events_before_insert on public.events;
drop trigger if exists events_after_insert  on public.events;
drop trigger if exists events_changed       on public.events;

-- Size guards. These are CHECK constraints (not policy checks) on purpose: a row that breaks one
-- is answered with HTTP 400, which the app treats as "drop this row", instead of a 401/403 that
-- it would keep retrying.
alter table public.events drop constraint if exists events_size_guard;
alter table public.events add constraint events_size_guard check (
      coalesce(length(player), 0)    <= 40
  and coalesce(length(event), 0)     <= 40
  and coalesce(length(player_id), 0) <= 64
  and coalesce(length(session), 0)   <= 64
  and coalesce(length(round), 0)     <= 64
  and coalesce(length(stage), 0)     <= 64
  and coalesce(length(mode), 0)      <= 32
  and (data is null or octet_length(data::text) <= 32768)
);


-- -------------------------------------------------------------------------------------
-- 2. Row level security: anon may insert and read, nothing else
-- -------------------------------------------------------------------------------------
alter table public.events enable row level security;

drop policy if exists "anon can insert events" on public.events;
create policy "anon can insert events"
  on public.events for insert
  to anon
  with check (true);           -- the size guards above already limit what goes in

drop policy if exists "anon can read events" on public.events;
create policy "anon can read events"
  on public.events for select
  to anon
  using (true);

-- No UPDATE or DELETE policy: with RLS on, those are refused for anon.
-- Belt and braces: take away every table right first, then give back only select + insert.
grant usage on schema public to anon;
revoke all on table public.events from anon, authenticated;
grant select, insert on table public.events to anon;


-- -------------------------------------------------------------------------------------
-- 3. One copy of each event
--    The app can send a row twice: a POST that reached the server but timed out on the phone is
--    sent again, and rows saved for later when the app went to the background are sent again on
--    the next launch if Android killed the app after they went up. Every event carries its
--    session and a sequence number (data.seq), so (session, seq) names one event. The insert
--    trigger (section 7) skips a row that is already stored, without an error, so the app's
--    batch still goes through.
-- -------------------------------------------------------------------------------------
update public.events
   set seq = (data ->> 'seq')::bigint
 where seq is null
   and (data ->> 'seq') ~ '^[0-9]{1,18}$';

-- Rows stored twice before this check existed: keep the first copy. (Runs only until the unique
-- index below exists; after that no row can be stored twice.)
do $$
begin
  if to_regclass('public.events_session_seq_key') is null then
    delete from public.events a
     using public.events b
     where a.session = b.session
       and a.seq = b.seq
       and a.id > b.id;
  end if;
end
$$;

create unique index if not exists events_session_seq_key on public.events (session, seq);


-- -------------------------------------------------------------------------------------
-- 4. Indexes for the dashboard's queries
-- -------------------------------------------------------------------------------------
create index if not exists events_player_id_idx on public.events (player, id desc);   -- live feed, one player
create index if not exists events_round_idx     on public.events (round);              -- one hunt's rows (SQL editor)
-- Used only by the first version of the views, which counted from the events table directly.
drop index if exists public.events_player_created_idx;
drop index if exists public.events_event_created_idx;


-- -------------------------------------------------------------------------------------
-- 5. Helpers: read one value out of a "key=value;key=value" detail string
--    detail_value('won=true;reason=HUNT COMPLETE', 'reason')  ->  'HUNT COMPLETE'
--    detail_num('durationMs=81234;stars=2', 'durationMs')     ->  81234
--    (keys are plain words; a missing key or a non-number gives null, never an error)
--    They run once per upload batch row of a few kinds and once per hunt in the views, never over
--    the whole events table on a dashboard request.
-- -------------------------------------------------------------------------------------
create or replace function public.detail_value(detail text, k text)
returns text
language sql
immutable
parallel safe
set search_path = ''
as $$
  select substring(';' || coalesce(detail, '') from ';' || k || '=([^;]*)');
$$;

create or replace function public.detail_num(detail text, k text)
returns numeric
language sql
immutable
parallel safe
set search_path = ''
as $$
  select case
           when v ~ '^\s*-?[0-9]+([.,][0-9]+)?\s*$' then replace(trim(v), ',', '.')::numeric
         end
  from (select public.detail_value(detail, k) as v) s;
$$;

grant execute on function public.detail_value(text, text) to anon;
grant execute on function public.detail_num(text, text)   to anon;


-- -------------------------------------------------------------------------------------
-- 6. Summary tables (derived from the events: dropped and rebuilt on every run)
-- -------------------------------------------------------------------------------------
drop view if exists public.players;
drop view if exists public.hunt_rounds;
drop table if exists public.round_stats;
drop table if exists public.session_stats;

-- One row per hunt round (mode = hunt). player is '' when no name was set.
create table public.round_stats (
  player            text not null,
  round             text not null,
  session           text,
  player_id         text,
  stage             text,
  mission           text,
  difficulty        int,
  start_detail      text,                 -- the hunt_start detail
  end_detail        text,                 -- the hunt_end detail
  started           timestamptz,          -- first row of the round (device clock)
  ended             timestamptz,          -- round_end (device clock)
  last_event_at     timestamptz,          -- last row of the round (device clock)
  last_received     timestamptz,          -- last row of the round (server clock)
  events            bigint not null default 0,
  monsters_spawned  bigint not null default 0,
  monsters_downed   bigint not null default 0,
  part_breaks       bigint not null default 0,
  hull_hits         bigint not null default 0,
  dodges            bigint not null default 0,
  close_calls       bigint not null default 0,
  knockouts         bigint not null default 0,
  respawns          bigint not null default 0,
  bolts_faced       bigint not null default 0,
  evades            bigint not null default 0,
  boosts            bigint not null default 0,
  loot_events       bigint not null default 0,
  loot_items        numeric not null default 0,
  edge_hits         bigint not null default 0,
  settlement_hits   bigint not null default 0,
  primary key (player, round)
);
create index round_stats_started_idx on public.round_stats (started desc);

-- One row per player name and session (app launch). session is '' for rows without one.
create table public.session_stats (
  player      text not null,
  session     text not null,
  player_id   text,
  first_seen  timestamptz,                -- server clock
  last_seen   timestamptz,                -- server clock
  events      bigint not null default 0,
  primary key (player, session)
);

alter table public.round_stats   enable row level security;
alter table public.session_stats enable row level security;
create policy "anon can read round stats"   on public.round_stats   for select to anon using (true);
create policy "anon can read session stats" on public.session_stats for select to anon using (true);
revoke all on table public.round_stats, public.session_stats from anon, authenticated;
grant select on table public.round_stats, public.session_stats to anon;


-- -------------------------------------------------------------------------------------
-- 7. Trigger functions, in a schema the REST API does not expose. SECURITY DEFINER: they run as
--    the owner (who may write the summary tables); nobody else may call them.
-- -------------------------------------------------------------------------------------
create schema if not exists transcend_private;
revoke all on schema transcend_private from public, anon, authenticated;

-- Adds the events with id between lo and hi (and, when only_ids is given, only those ids) to the
-- summary tables. Every summary column is a count, a sum, a min or a max, so adding a batch to what
-- is already there gives the same result as counting everything again.
create or replace function transcend_private.rollup(lo bigint, hi bigint, only_ids bigint[])
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  insert into public.round_stats as s (
    player, round, session, player_id, stage, mission, difficulty, start_detail, end_detail,
    started, ended, last_event_at, last_received, events,
    monsters_spawned, monsters_downed, part_breaks, hull_hits, dodges, close_calls, knockouts,
    respawns, bolts_faced, evades, boosts, loot_events, loot_items, edge_hits, settlement_hits)
  select
    coalesce(e.player, ''),
    e.round,
    max(e.session),
    max(e.player_id),
    max(e.stage),
    max(e.data ->> 'mission')  filter (where e.event = 'round_start'),
    max(case when e.data ->> 'difficulty' ~ '^-?[0-9]{1,9}$'
             then (e.data ->> 'difficulty')::int end)
                               filter (where e.event = 'round_start'),
    max(e.data ->> 'detail')   filter (where e.event = 'hunt_start'),
    max(e.data ->> 'detail')   filter (where e.event = 'hunt_end'),
    min(coalesce(e.client_utc, e.created_at)),
    max(coalesce(e.client_utc, e.created_at)) filter (where e.event = 'round_end'),
    max(coalesce(e.client_utc, e.created_at)),
    max(e.created_at),
    count(*),
    count(*) filter (where e.event = 'monster_spawn'),
    count(*) filter (where e.event = 'monster_down'),
    count(*) filter (where e.event = 'part_break'),
    count(*) filter (where e.event = 'hull_hit'),
    count(*) filter (where e.event = 'dodge'),
    count(*) filter (where e.event = 'close_call'),
    count(*) filter (where e.event = 'knockout'),
    count(*) filter (where e.event = 'respawn'),
    count(*) filter (where e.event = 'stimulus_onset' and e.data ->> 'stimulusType' = 'bolt'),
    count(*) filter (where e.event = 'player_input'
                       and public.detail_value(e.data ->> 'detail', 'kind') = 'evade'),
    count(*) filter (where e.event = 'player_input'
                       and public.detail_value(e.data ->> 'detail', 'kind') = 'boost'),
    count(*) filter (where e.event = 'loot'),
    coalesce(sum(public.detail_num(e.data ->> 'detail', 'count')) filter (where e.event = 'loot'), 0),
    count(*) filter (where e.event = 'edge_hit'),
    count(*) filter (where e.event = 'settlement_hit')
  from public.events e
  where e.id between lo and hi
    and (only_ids is null or e.id = any (only_ids))
    and e.mode = 'hunt'
    and e.round is not null
    and e.round <> ''
  group by coalesce(e.player, ''), e.round
  on conflict (player, round) do update set
    session          = greatest(s.session, excluded.session),
    player_id        = greatest(s.player_id, excluded.player_id),
    stage            = greatest(s.stage, excluded.stage),
    mission          = greatest(s.mission, excluded.mission),
    difficulty       = greatest(s.difficulty, excluded.difficulty),
    start_detail     = greatest(s.start_detail, excluded.start_detail),
    end_detail       = greatest(s.end_detail, excluded.end_detail),
    started          = least(s.started, excluded.started),
    ended            = greatest(s.ended, excluded.ended),
    last_event_at    = greatest(s.last_event_at, excluded.last_event_at),
    last_received    = greatest(s.last_received, excluded.last_received),
    events           = s.events           + excluded.events,
    monsters_spawned = s.monsters_spawned + excluded.monsters_spawned,
    monsters_downed  = s.monsters_downed  + excluded.monsters_downed,
    part_breaks      = s.part_breaks      + excluded.part_breaks,
    hull_hits        = s.hull_hits        + excluded.hull_hits,
    dodges           = s.dodges           + excluded.dodges,
    close_calls      = s.close_calls      + excluded.close_calls,
    knockouts        = s.knockouts        + excluded.knockouts,
    respawns         = s.respawns         + excluded.respawns,
    bolts_faced      = s.bolts_faced      + excluded.bolts_faced,
    evades           = s.evades           + excluded.evades,
    boosts           = s.boosts           + excluded.boosts,
    loot_events      = s.loot_events      + excluded.loot_events,
    loot_items       = s.loot_items       + excluded.loot_items,
    edge_hits        = s.edge_hits        + excluded.edge_hits,
    settlement_hits  = s.settlement_hits  + excluded.settlement_hits;

  insert into public.session_stats as s (player, session, player_id, first_seen, last_seen, events)
  select
    coalesce(e.player, ''),
    coalesce(e.session, ''),
    max(e.player_id),
    min(e.created_at),
    max(e.created_at),
    count(*)
  from public.events e
  where e.id between lo and hi
    and (only_ids is null or e.id = any (only_ids))
  group by coalesce(e.player, ''), coalesce(e.session, '')
  on conflict (player, session) do update set
    player_id  = greatest(s.player_id, excluded.player_id),
    first_seen = least(s.first_seen, excluded.first_seen),
    last_seen  = greatest(s.last_seen, excluded.last_seen),
    events     = s.events + excluded.events;
end;
$$;

-- Empties the summary tables and counts every event again (one pass over the table).
create or replace function transcend_private.rebuild_stats()
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  lo bigint;
  hi bigint;
begin
  delete from public.round_stats where true;
  delete from public.session_stats where true;
  select min(e.id), max(e.id) into lo, hi from public.events e;
  if lo is not null then
    perform transcend_private.rollup(lo, hi, null);
  end if;
end;
$$;

-- Before each new row: the server's own time, the sequence number, and skip a row already stored.
create or replace function transcend_private.events_before_insert()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  new.created_at := now();
  new.seq := case when (new.data ->> 'seq') ~ '^[0-9]{1,18}$' then (new.data ->> 'seq')::bigint end;
  if new.session is not null and new.seq is not null and exists (
       select 1 from public.events e where e.session = new.session and e.seq = new.seq) then
    return null;               -- already stored (a re-sent batch): leave it out, no error
  end if;
  return new;
end;
$$;

-- After each insert statement (one upload batch): add the rows that went in to the summaries.
create or replace function transcend_private.events_after_insert()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  lo bigint;
  hi bigint;
  ids bigint[];
begin
  select min(n.id), max(n.id), array_agg(n.id) into lo, hi, ids from new_rows n;
  if lo is not null then
    perform transcend_private.rollup(lo, hi, ids);
  end if;
  return null;
end;
$$;

-- After rows are changed or deleted in the SQL editor (anon can do neither): count everything again.
create or replace function transcend_private.events_changed()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  perform transcend_private.rebuild_stats();
  return null;
end;
$$;

revoke all on all functions in schema transcend_private from public, anon, authenticated;


-- -------------------------------------------------------------------------------------
-- 8. Triggers
-- -------------------------------------------------------------------------------------
create trigger events_before_insert
  before insert on public.events
  for each row execute function transcend_private.events_before_insert();

create trigger events_after_insert
  after insert on public.events
  referencing new table as new_rows
  for each statement execute function transcend_private.events_after_insert();

create trigger events_changed
  after update or delete or truncate on public.events
  for each statement execute function transcend_private.events_changed();


-- -------------------------------------------------------------------------------------
-- 9. Views (rebuilt every run). security_invoker = true means the view reads the tables as
--    the caller (anon), so the row level security above still applies.
-- -------------------------------------------------------------------------------------

-- One row per hunt. Raw counts only; the backend does any scoring.
create view public.hunt_rounds
with (security_invoker = true)
as
select
  r.player,
  r.round,
  r.session,
  r.player_id,
  r.stage,
  public.detail_value(r.start_detail, 'title')                          as title,
  public.detail_value(r.start_detail, 'kind')                           as kind,
  r.mission,
  coalesce(public.detail_num(r.start_detail, 'threat'), r.difficulty)   as threat,
  r.started,
  r.ended,
  r.last_received,
  -- won = false because the app was closed (quit), the hunt scene went away (scene_left) or no
  -- result came back (unknown) is not a loss: won stays empty, so the hunt reads as unfinished
  -- and the reason column says why.
  case
    when lower(public.detail_value(r.end_detail, 'won')) in ('true', '1') then true
    when lower(public.detail_value(r.end_detail, 'won')) in ('false', '0')
     and coalesce(public.detail_value(r.end_detail, 'reason'), '') not in ('quit', 'scene_left', 'unknown')
      then false
  end                                                                   as won,
  public.detail_value(r.end_detail, 'reason')                           as reason,
  coalesce(
    case when public.detail_num(r.end_detail, 'durationMs') between -1e15 and 1e15
         then round(public.detail_num(r.end_detail, 'durationMs'))::bigint end,
    (extract(epoch from (coalesce(r.ended, r.last_event_at) - r.started)) * 1000)::bigint
  )                                                                     as duration_ms,
  r.end_detail is not null                                              as has_hunt_end,
  r.ended is not null                                                   as has_round_end,
  r.monsters_spawned,
  r.monsters_downed,
  r.part_breaks,
  r.hull_hits,
  r.dodges,
  r.close_calls,
  r.knockouts,
  r.respawns,
  r.bolts_faced,
  r.evades,
  r.boosts,
  r.loot_events,
  r.loot_items,
  r.edge_hits,
  r.settlement_hits,
  public.detail_num(r.end_detail, 'stars')                              as stars,
  public.detail_num(r.end_detail, 'shards')                             as shards,
  public.detail_num(r.end_detail, 'xp')                                 as xp,
  public.detail_num(r.end_detail, 'settlementHp01')                     as settlement_hp01,
  r.events
from public.round_stats r;

comment on view public.hunt_rounds is 'One row per hunt round (mode = hunt): raw counts, no scores.';

-- One row per player name. (A rename in the app starts a new name here; player_id stays.)
create view public.players
with (security_invoker = true)
as
select
  s.player,
  min(s.first_seen)                                                         as first_seen,
  max(s.last_seen)                                                          as last_seen,
  count(*) filter (where s.session <> '')                                   as sessions,
  count(distinct s.player_id)                                               as devices,
  coalesce(max(h.hunts), 0)                                                 as hunts,
  coalesce(max(h.wins), 0)                                                  as wins,
  sum(s.events)                                                             as events
from public.session_stats s
left join (
  select r.player, count(*) as hunts, count(*) filter (where r.won) as wins
  from public.hunt_rounds r
  group by r.player
) h on h.player = s.player
group by s.player;

comment on view public.players is 'One row per player name: first/last seen, sessions, hunts, wins (raw counts).';

revoke all on public.hunt_rounds, public.players from anon, authenticated;
grant select on public.hunt_rounds to anon;
grant select on public.players     to anon;


-- -------------------------------------------------------------------------------------
-- 10. Count the events already stored into the summary tables, then ask the REST API to pick up
--     the new tables and views straight away.
-- -------------------------------------------------------------------------------------
do $$
begin
  perform transcend_private.rebuild_stats();
end
$$;

notify pgrst, 'reload schema';


-- -------------------------------------------------------------------------------------
-- Handy queries. These are comments, so they do NOT run with the script. To use one, copy
-- it into a new query WITHOUT the leading "--" and run it on its own.
--
--   Newest 50 rows:            select * from public.events order by id desc limit 50;
--   Rows per player:           select * from public.players order by last_seen desc;
--   Size of the events table:  select pg_size_pretty(pg_total_relation_size('public.events'));
--   Count everything again:    select transcend_private.rebuild_stats();
--
--   A delete below recounts the summary tables by itself (a few seconds on a big table).
--   Delete flight samples older than 7 days (the largest share of rows; the dashboard shows them
--   only in the live feed, and the app keeps them in its file on the device):
--                              delete from public.events where event = 'flight_sample' and created_at < now() - interval '7 days';
--   Delete rows older than 30 days (owner only; cannot be undone):
--                              delete from public.events where created_at < now() - interval '30 days';
--   Delete one player's rows (cannot be undone):
--                              delete from public.events where player = 'SomeName';
--
--   Optional nightly clean-up: enable pg_cron (Database > Extensions), then run once:
--     select cron.schedule('transcend-trim-samples', '17 3 * * *',
--       $$delete from public.events where event = 'flight_sample' and created_at < now() - interval '7 days'$$);
--   To stop it: select cron.unschedule('transcend-trim-samples');
-- -------------------------------------------------------------------------------------
